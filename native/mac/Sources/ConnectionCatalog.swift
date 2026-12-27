import Foundation
import Network

struct ConnectionRequest: Identifiable {
  let id = UUID()
  var query = ""
  var login: SavedLogin?
}

/// Settings, the switcher and Add all use the same aliases. Never index a
/// custom URL's path, query or fragment, which can contain private details.
struct ConnectionCatalog {
  let apps: [CatalogChoice]
  private let searchTerms: [String: [String]]

  init(_ json: String) throws {
    apps = try JSONDecoder().decode([CatalogChoice].self, from: Data(json.utf8))
    searchTerms = apps.reduce(into: [:]) { $0[$1.id] = $1.terms }
  }

  func terms(for connection: BrowserConnection) -> [String] {
    if let terms = searchTerms[connection.catalogId] { return terms }
    return [URL(string: connection.startUrl)?.host() ?? ""]
  }

  /// Offer a keyboard shortcut into Add only for an unambiguous product or
  /// a valid URL. A provider name alone must not select one of its products.
  func exactChoice(_ text: String) -> CatalogChoice? {
    let key = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !key.isEmpty else { return nil }
    if CatalogChoice.address(key) != nil {
      let matches = CatalogChoice.results(apps, query: key)
      if matches.isEmpty { return .website }
      return matches.count == 1 ? matches.first : nil
    }
    let matches = apps.filter { item in
      [item.name, item.id].contains { $0.lowercased() == key }
        || item.aliases?.contains { $0.lowercased() == key } == true
    }
    return matches.count == 1 ? matches.first : nil
  }
}

/// Both the chooser and the destructive Forget prompt need the same unambiguous
/// label. A display suffix must never become part of the account's saved name.
struct SavedLoginOption: Identifiable {
  let login: SavedLogin
  let title: String
  var id: String { login.storeId }

  static func options(_ saved: [SavedLogin], alongside active: [WorkspaceAccount]) -> [Self] {
    func key(_ title: String) -> String {
      title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
    var used = Set(active.map { key($0.label) })
    let groups = Dictionary(grouping: saved) { key($0.label) }
    let reserved = Set(groups.keys)
    var ordinals = [String: Int]()
    return saved.map { login in
      let base = key(login.label)
      var title = login.label
      if used.contains(base) || (groups[base]?.count ?? 0) > 1 {
        repeat {
          ordinals[base, default: 0] += 1
          title = login.label + " (" + String(ordinals[base, default: 1]) + ")"
        } while used.contains(key(title)) || reserved.contains(key(title))
      }
      used.insert(key(title))
      return Self(login: login, title: title)
    }
  }
}

// Only the bundled URL determines the provider. A pasted custom site never
// inherits a browser store, sign-in permissions or aliases from a search hit.
struct CatalogChoice: Decodable, Identifiable {
  let id: String
  let name: String
  let provider: String
  let url: String
  let icon: String?
  let aliases: [String]?
  let caveat: String?

  var host: String { URL(string: url)?.host()?.lowercased() ?? "" }
  var terms: [String] { [name, id, provider, host] + (aliases ?? []) }
  var custom: Bool { id == "__custom" }
  static let website = CatalogChoice(id: "__custom", name: "Custom website", provider: "custom",
    url: "", icon: nil, aliases: nil, caveat: nil)

  static func address(_ text: String) -> URL? {
    let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !raw.isEmpty, raw.utf8.count <= 4096, !raw.hasPrefix("/"),
      !raw.contains("\\"), raw.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil
    else { return nil }
    let input = raw.range(of: #"^[a-zA-Z][a-zA-Z0-9+.\-]*://"#, options: .regularExpression) == nil
      ? "https://" + raw : raw
    guard let parts = URLComponents(string: input), let scheme = parts.scheme?.lowercased(),
      ["https", "http"].contains(scheme), parts.user == nil, parts.password == nil,
      let url = parts.url, let ascii = url.host(percentEncoded: true)?.lowercased(),
      !ascii.isEmpty, !ascii.contains("%")
    else { return nil }
    // URLComponents accepts malformed bracketed literals and can report nil
    // both for a missing port and for one too large to fit in an integer.
    let authority = input.dropFirst(scheme.count + 3).prefix { !"/?#".contains($0) }
    let suffix: Substring
    if authority.first == "[" {
      guard let bracket = authority.firstIndex(of: "]"),
        IPv6Address(String(authority[..<bracket].dropFirst())) != nil else { return nil }
      suffix = authority[authority.index(after: bracket)...]
    } else {
      let host = ascii.hasSuffix(".") ? String(ascii.dropLast()) : ascii
      let labels = host.split(separator: ".", omittingEmptySubsequences: false)
      guard host.utf8.count <= 253, host == "localhost" || labels.count > 1,
        labels.allSatisfy({ label in
          (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-"
            && label.utf8.allSatisfy { $0 == 45 || (48...57).contains($0) || (97...122).contains($0) }
        }) else { return nil }
      if labels.last?.allSatisfy(\.isNumber) == true && IPv4Address(host) == nil { return nil }
      suffix = authority.drop { $0 != ":" }
    }
    if !suffix.isEmpty {
      guard suffix.first == ":", let port = UInt16(suffix.dropFirst()), port > 0,
        parts.port == Int(port) else { return nil }
    }
    return url
  }

  static func results(_ catalog: [Self], query: String) -> [Self] {
    let key = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !key.isEmpty else { return catalog }
    if let address = address(key), let host = address.host()?.lowercased() {
      guard address.port == nil, address.query == nil, address.fragment == nil,
        address.scheme?.lowercased() == "https" else { return [] }
      func plain(_ host: String) -> String { host.hasPrefix("www.") ? String(host.dropFirst(4)) : host }
      // Preserve pasted deep links and private parameters only in the custom form.
      return catalog.filter { item in
        (plain(host) == plain(item.host) || (item.id == "x" && plain(host) == "twitter.com")
          || (item.id == "azuredevops" && plain(host) == "dev.azure.com"))
          && (address.path.isEmpty || address.path == "/" || address.path == URL(string: item.url)?.path)
      }
    }
    if key.contains("://") || key.contains("/") || key.contains("@") { return [] }
    let words = key.split(whereSeparator: \.isWhitespace)
    return catalog.compactMap { item -> (Int, Self)? in
      let terms = item.terms.map { $0.lowercased() }
      guard words.allSatisfy({ word in terms.contains { $0.contains(word) } }) else { return nil }
      let rank = terms.contains(key) ? 0 : terms.contains(where: { $0.hasPrefix(key) }) ? 1 : 2
      return (rank, item)
    }.sorted { $0.0 < $1.0 }.map(\.1)
  }
}
