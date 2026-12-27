import AVKit
import Foundation

#if !HANGAR_FIXTURE
@main
#endif
struct XVideoContract {
  #if HANGAR_FIXTURE
  // The anonymous browser test never follows a CDN URL. Confirm the exact
  // selection, then exercise the packaged player in the real Hangar window.
  @MainActor static func verify(post: String?, urls: [URL], window: NSWindow) async -> String {
    guard post == "123" else { return "video-wrong-post" }
    guard !urls.isEmpty else { return "video-no-source" }
    let expected = "https://video.twimg.com/ext_tw_video/456/pu/vid/avc1/160x90/example.mp4?tag=1"
    guard urls.map(\.absoluteString) == [expected] else { return "video-mismatch" }
    do {
      let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
      defer { try? FileManager.default.removeItem(at: url) }
      try await makeSample(at: url)
      try await playbackTest(url, parent: window)
      return "video-played"
    } catch { return "video-player-failed" }
  }
  #else
  static let high = "https://video.twimg.com/ext_tw_video/456/pu/vid/avc1/1280x720/abc-D_1.mp4?tag=12"
  static let low = "https://video.twimg.com/ext_tw_video/456/pu/vid/320x180/smaller.mp4"
  static let other = "https://video.twimg.com/amplify_video/876/vid/avc1/720x1280/other.mp4?tag=1"

  private static func payload() throws -> Data {
    func video(_ sources: [String]) -> [String: Any] {
      ["video_info": ["variants": sources.map { ["content_type": "video/mp4", "url": $0] }]]
    }
    func post(_ id: String, _ media: [[String: Any]]) -> [String: Any] {
      ["legacy": ["id_str": id, "extended_entities": ["media": media]]]
    }
    let quoted = post("99", [video([low, high, low, other + "&token=redacted"])])
    let outer: [String: Any] = ["legacy": ["id_str": "123"], "quoted_status_result": ["result": ["tweet": quoted]]]
    let retweet: [String: Any] = ["rest_id": "200", "legacy": ["retweeted_status_result": ["result": quoted]]]
    let multiple = post("321", [video([high]), video([other])])
    let invalid = post("324", [["video_info": ["variants": [["content_type": "text/html", "url": other]]]]])
    return try JSONSerialization.data(withJSONObject: ["data": ["items": [outer, multiple, invalid, retweet]]])
  }

  @MainActor static func main() async {
    do { try await run() }
    catch {
      print("Media test failed", error)
      exit(1)
    }
  }

  @MainActor static func run() async throws {
    precondition(XVideoIndex.isPrivatePath("/i/chat/123") && XVideoIndex.isPrivatePath("/logout"))
    precondition(!XVideoIndex.isPrivatePath("/loginhelp/status/123"))
    precondition(XVideoIndex.clip(high)?.id == "456")
    precondition(XVideoIndex.clip(other)?.pixels == 720 * 1280)
    precondition(XVideoIndex.clip("https://video.twimg.com/tweet_video/test_1-2.mp4")?.id == "test_1-2")
    let unsafe = [
      high + "#id", high + "&sig=private", high + "junk", low + "?", low + "?s=1",
      low.replacingOccurrences(of: "https", with: "http"),
      low.replacingOccurrences(of: "twimg.com", with: "twimg.com.test"),
      low.replacingOccurrences(of: "video.", with: "user@video."),
      low.replacingOccurrences(of: ".com/", with: ".com:8443/"),
      low.replacingOccurrences(of: "320x180", with: "12345x0"),
      low.replacingOccurrences(of: "456", with: "%34%35%36"),
      low.replacingOccurrences(of: "smaller", with: "../other"),
      low.replacingOccurrences(of: "mp4", with: "m3u8"), "file:///private/tmp/video",
      "data:text/plain,example", String(repeating: "x", count: 1100),
    ]
    for link in unsafe { precondition(XVideoIndex.clip(link) == nil, "Unsafe media source") }
    precondition(!XVideoIndex.numeric("１２") && !XVideoIndex.numeric(String(repeating: "9", count: 23)))
    var index = XVideoIndex()
    let data = try payload()
    index.remember(XVideoIndex.entries(in: data))
    func options(_ post: String, _ media: String = "", _ direct: String = "") -> [String] {
      index.options(media: media, post: post, direct: direct).map(\.absoluteString)
    }
    for post in ["123", "200", "99"] { precondition(options(post) == [high, low]) }
    precondition(options("324").isEmpty && options("321").isEmpty)
    precondition(options("321", "876") == [other] && options("321", "999", high).isEmpty)
    precondition(options("123", "", other) == [other] && options("", "", low) == [low])
    precondition(options("123", "", high) == [high, low])
    precondition(XVideoIndex.entries(in: Data("{video.twimg.com".utf8)).isEmpty)
    precondition(XVideoIndex.entries(in: Data(repeating: 32, count: 4 * 1024 * 1024) + data).isEmpty)
    for id in 1000...1100 { index.remember([.init(post: String(id), clips: [XVideoIndex.clip(other)!])]) }
    precondition(options("1000").isEmpty && options("1001") == [other] && options("123").isEmpty)

    let page = XPageVideos()
    let separate = XPageVideos()
    let request = ["post": "123"]
    page.receive(data)
    page.reset()
    separate.receive(data)
    try await waitUntil { !separate.options(for: request).isEmpty }
    precondition(page.options(for: request).isEmpty)
    precondition(separate.options(for: request).map(\.absoluteString) == [high, low])
    separate.reset()
    precondition(separate.options(for: request).isEmpty)
    print("Passed media validation, quotes, retweets, ambiguous posts, bounded cache, reset and account isolation.")
    if CommandLine.arguments.dropFirst().first == "--local" {
      let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
      defer { try? FileManager.default.removeItem(at: url) }
      try await makeSample(at: url)
      try await playbackTest(url)
    } else if let file = CommandLine.arguments.dropFirst().first {
      let url = XVideoIndex.clip(file)?.url ?? URL(fileURLWithPath: file)
      try await playbackTest(url)
    }
  }

  #endif

  @MainActor static func waitUntil(_ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(10)
    while !condition() {
      guard ContinuousClock.now < deadline else { throw Failure.timeout }
      try await Task.sleep(for: .milliseconds(20))
    }
  }
  enum Failure: Error { case timeout, noFrame, encodeFailed, noPlayback }

  // Generate a tiny silent H.264 sample on the test Mac. CI needs neither
  // an external encoder nor a public media service to test the real decoder.
  static func makeSample(at url: URL) async throws {
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
      AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 160, AVVideoHeightKey: 90,
    ])
    let attributes = CVPixelBufferCreationAttributes(
      pixelFormatType: .init(rawValue: kCVPixelFormatType_32BGRA), size: .init(width: 160, height: 90))
    let receiver = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: attributes)
    try writer.start()
    writer.startSession(atSourceTime: .zero)
    for frame in 0..<72 {
      var pixels = try CVMutablePixelBuffer(attributes)
      pixels.accessUnsafeMutableRawPlaneBytes { planes in
        for plane in planes {
          plane.bytes.initializeMemory(as: UInt32.self, repeating: 0xff004080 + UInt32(frame * 3) * 0x10000)
        }
      }
      try await receiver.append(CVReadOnlyPixelBuffer(pixels), with: CMTime(value: Int64(frame), timescale: 24))
    }
    receiver.finish()
    await writer.finishWriting()
    guard writer.status == .completed else { throw Failure.encodeFailed }
  }

  // Optional muted AVKit test with a local file or explicitly supplied public X sample.
  // Never sign in, activate a window, or change system volume.
  @MainActor static func playbackTest(_ url: URL, parent: NSWindow? = nil) async throws {
    let application = NSApplication.shared
    application.setActivationPolicy(.accessory)
    let none = XVideoPlayback(sources: [], muted: true)
    none.begin()
    precondition(none.state == .unavailable && none.player.currentItem == nil)
    let customProxy = XVideoPlayback(sources: [url], muted: true, useSystemNetwork: false)
    customProxy.begin()
    precondition(customProxy.state == .proxy && customProxy.player.currentItem == nil)
    let absent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
    let failed = XVideoPlayback(sources: [absent], muted: true)
    failed.begin()
    try await waitUntil { failed.state == .failed }
    failed.stop()

    let playback = XVideoPlayback(sources: [absent, url], muted: true)
    precondition(!playback.player.allowsExternalPlayback && playback.player.isMuted)
    let window = parent ?? NSWindow(contentRect: NSRect(x: 0, y: 0, width: 870, height: 650),
                          styleMask: [.titled], backing: .buffered, defer: false)
    var closed = false
    playback.present(in: window, label: "Synthetic X", openPost: nil) { closed = true }
    defer { playback.close() }
    try await waitUntil { playback.state == .playing || playback.state == .failed }
    guard playback.state == .playing, window.attachedSheet != nil else { throw Failure.noPlayback }
    let output = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
    playback.player.currentItem?.add(output)
    try await waitUntil { playback.player.currentTime().seconds > 0.38 }
    let time = playback.player.currentTime()
    guard let pixels = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) else {
      throw Failure.noFrame
    }
    let width = CVPixelBufferGetWidth(pixels), height = CVPixelBufferGetHeight(pixels)
    precondition(width > 0 && height > 0 && playback.player.isMuted)
    playback.player.pause()
    let sought = await playback.player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
    precondition(sought && playback.player.currentTime().seconds < 0.1)
    playback.player.play()
    try await waitUntil { playback.player.currentTime().seconds > 0.18 }
    playback.close()
    try await waitUntil { closed && window.attachedSheet == nil }
    precondition(playback.player.currentItem == nil)
    print("AVKit decoded \(width)×\(height) pixels. Passed missing-source fallback, mute, seek, resume and close.")
  }
}
