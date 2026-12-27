import Foundation

/// Each X page keeps a small, in-memory lookup of playable variants. No site
/// headers, login data, text or original timeline response belong in this index.
struct XVideoIndex {
  struct Clip: Hashable, Sendable {
    let id: String
    let url: URL
    let pixels: Int
  }

  struct Entry: Sendable {
    let post: String
    let clips: [Clip]
  }

  private var entries: [Entry] = []
  static func isPrivatePath(_ path: String) -> Bool {
    ["/i/flow", "/messages", "/i/chat", "/login", "/logout", "/settings"].contains {
      path == $0 || path.hasPrefix($0 + "/")
    }
  }

  static func numeric(_ value: String) -> Bool {
    (1...22).contains(value.utf8.count) && value.utf8.allSatisfy { (48...57).contains($0) }
  }

  /// Accept only public progressive MP4 paths on X's dedicated media host.
  /// Never forward a signed link, arbitrary manifest, account cookie or referer.
  static func clip(_ raw: String) -> Clip? {
    guard raw.utf8.count <= 1024, raw.hasPrefix("https://video.twimg.com/"),
      let parts = URLComponents(string: raw), parts.host == "video.twimg.com",
      parts.port == nil, parts.user == nil, parts.password == nil, parts.fragment == nil,
      parts.percentEncodedQuery?.wholeMatch(of: #/tag=[0-9]{1,10}/#) != nil || parts.query == nil,
      let url = parts.url
    else { return nil }
    let path = parts.percentEncodedPath
    if let m = path.wholeMatch(of: #/\/(?:ext_tw_video|amplify_video)\/([0-9]{1,22})\/(?:pu\/)?vid\/(?:avc1\/)?([0-9]{1,5})x([0-9]{1,5})\/[A-Za-z0-9_-]{1,180}\.mp4/#),
       let width = Int(m.2), let height = Int(m.3), (1...8192).contains(width), (1...8192).contains(height) {
      return Clip(id: String(m.1), url: url, pixels: width * height)
    }
    if let m = path.wholeMatch(of: #/\/tweet_video\/([A-Za-z0-9_-]{1,128})\.mp4/#) {
      return Clip(id: String(m.1), url: url, pixels: 0)
    }
    return nil
  }

  private static func variants(_ media: [String: Any]) -> [Clip] {
    guard let info = media["video_info"] as? [String: Any],
      let variants = info["variants"] as? [[String: Any]] else { return [] }
    return variants.prefix(32).compactMap { variant -> Clip? in
      guard variant["content_type"] as? String == "video/mp4", let path = variant["url"] as? String else { return nil }
      return clip(path)
    }.sorted { $0.pixels > $1.pixels }
  }

  static func entries(in data: Data) -> [Entry] {
    guard data.count <= 4 * 1024 * 1024,
      data.range(of: Data("video.twimg.com".utf8)) != nil,
      let root = try? JSONSerialization.jsonObject(with: data)
    else { return [] }
    typealias Object = [String: Any]
    var output = [Entry]()
    var budget = 30_000

    func clips(_ legacy: Object) -> [Clip] {
      guard let entities = (legacy["extended_entities"] ?? legacy["entities"]) as? Object,
        let media = entities["media"] as? [Object] else { return [] }
      return media.prefix(4).flatMap(variants)
    }
    func tweet(_ entry: Object) -> Object? {
      guard let result = entry["result"] as? Object else { return nil }
      return (result["tweet"] as? Object ?? result)["legacy"] as? Object
    }
    func visit(_ node: Any, level: Int) {
      guard level <= 48, budget > 0, output.count < 80 else { return }
      budget -= 1
      if let array = node as? [Any] {
        for child in array where budget > 0 { visit(child, level: level + 1) }
      } else if let object = node as? Object {
        if let legacy = object["legacy"] as? Object,
          let post = (legacy["id_str"] ?? object["rest_id"]) as? String, numeric(post) {
          var options = clips(legacy)
          // A quote card sometimes exposes only the enclosing post link. A
          // single associated clip is safe to choose. Never guess among several.
          for related in [object["quoted_status_result"], legacy["retweeted_status_result"]] {
            if let related = related as? Object, let inner = tweet(related) { options += clips(inner) }
          }
          if !options.isEmpty { output.append(Entry(post: post, clips: options)) }
        }
        for child in object.values where budget > 0 { visit(child, level: level + 1) }
      }
    }
    visit(root, level: 0)
    return output
  }

  mutating func remember(_ batch: [Entry]) {
    for item in batch {
      entries.removeAll { $0.post == item.post }
      entries.append(item)
    }
    if entries.count > 100 { entries.removeFirst(entries.count - 100) }
  }

  func options(media: String, post: String, direct: String) -> [URL] {
    var matches = [Clip]()
    if !media.isEmpty {
      matches = entries.reversed().lazy.map { $0.clips.filter { $0.id == media } }.first { !$0.isEmpty } ?? []
    } else if Self.numeric(post), let found = entries.last(where: { $0.post == post }) {
      if Set(found.clips.map(\.id)).count == 1 { matches = found.clips }
    }
    if let direct = Self.clip(direct), media.isEmpty || media == direct.id {
      if media.isEmpty && matches.first?.id != direct.id { matches = [] }
      matches.append(direct)
    }
    var seen = Set<URL>()
    return matches.sorted { $0.pixels > $1.pixels }.compactMap { seen.insert($0.url).inserted ? $0.url : nil }
  }
}
