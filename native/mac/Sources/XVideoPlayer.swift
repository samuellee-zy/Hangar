#if CEF_COMPARISON
import AVKit
import SwiftUI

/// Owned by the individual browser view. Reload and disposal discard the
/// lookup. Delayed work from an earlier document cannot restore its entries.
@MainActor
final class XPageVideos {
  private var generation = UUID()
  private var index = XVideoIndex()
  private var activeParsers = 0
  func reset() {
    generation = UUID()
    index = XVideoIndex()
  }

  func receive(_ bytes: Data) {
    guard activeParsers < 4 else { return }
    activeParsers += 1
    let document = generation
    Task { [weak self] in
      let entries = await Task.detached(priority: .utility) {
        XVideoIndex.entries(in: bytes)
      }.value
      guard let self else { return }
      activeParsers -= 1
      guard generation == document else { return }
      index.remember(entries)
    }
  }

  func options(for request: [String: String]) -> [URL] {
    index.options(media: request["media"] ?? "", post: request["post"] ?? "", direct: request["direct"] ?? "")
  }
}

@MainActor
final class XVideoPlayback: ObservableObject {
  enum State { case loading, playing, unavailable, failed, proxy }
  let player = AVPlayer()
  @Published private(set) var state: State = .loading
  private let sources: [URL]
  private let useSystemNetwork: Bool
  private var next = 0
  private var observation: NSKeyValueObservation?
  private var failed: NSObjectProtocol?
  private var timeout: Task<Void, Never>?
  private weak var sheet: NSWindow?

  init(sources: [URL], muted: Bool, useSystemNetwork: Bool = true) {
    self.sources = Array(sources.prefix(3))
    self.useSystemNetwork = useSystemNetwork
    player.isMuted = muted
    player.allowsExternalPlayback = false
  }

  func begin() {
    // AVKit follows the Mac's network settings. Never silently skip an
    // explicit proxy choice in the Chromium workspace.
    guard useSystemNetwork else { state = .proxy; return }
    next = 0
    tryNext()
  }

  private func tryNext() {
    stop()
    guard next < sources.count else {
      state = sources.isEmpty ? .unavailable : .failed
      return
    }
    state = .loading
    let asset = AVURLAsset(url: sources[next], options: [AVURLAssetHTTPCookiesKey: [HTTPCookie]()])
    next += 1
    let item = AVPlayerItem(asset: asset)
    player.replaceCurrentItem(with: item)
    observation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
      Task { @MainActor in
        guard let self, self.player.currentItem === item else { return }
        switch item.status {
        case .failed: self.tryNext()
        case .readyToPlay:
          self.state = .playing
        default: break
        }
      }
    }
    failed = NotificationCenter.default.addObserver(
      forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main
    ) { [weak self, weak item] _ in
      Task { @MainActor in
        guard let self, let item, self.player.currentItem === item else { return }
        self.tryNext()
      }
    }
    timeout = Task { [weak self, weak item] in
      do { try await Task.sleep(for: .seconds(12)) } catch { return }
      guard let self, let item, self.player.currentItem === item,
        state == .loading || (player.timeControlStatus == .waitingToPlayAtSpecifiedRate && player.currentTime().seconds == 0)
      else { return }
      tryNext()
    }
    player.play()
  }

  func stop() {
    timeout?.cancel()
    timeout = nil
    observation = nil
    if let failed { NotificationCenter.default.removeObserver(failed) }
    failed = nil
    player.pause()
    player.replaceCurrentItem(with: nil)
  }

  func close() {
    stop()
    if let sheet { sheet.sheetParent?.endSheet(sheet) }
  }

  func present(in parent: NSWindow, label: String, openPost: (() -> Void)?, completion: @escaping () -> Void) {
    let space = parent.contentLayoutRect.size
    let width = min(820, max(300, min(space.width - 36, (space.height - 106) * 16 / 9)))
    let content = XPlayerSheet(playback: self, label: label, openPost: openPost)
      .frame(width: width, height: max(245, width * 9 / 16 + 52))
    let window = NSWindow(contentViewController: NSHostingController(rootView: content))
    window.title = "Video on X"
    window.isReleasedWhenClosed = false
    sheet = window
    parent.beginSheet(window) { [weak self] _ in
      self?.stop()
      completion()
    }
    begin()
  }
}

// Use the AppKit player directly so the executable links AVKit even when
// a system's SwiftUI playback overlay does not load it on its own.
private struct XPlayerView: NSViewRepresentable {
  let player: AVPlayer

  func makeNSView(context: Context) -> AVPlayerView {
    let view = AVPlayerView()
    view.controlsStyle = .floating
    view.showsFullScreenToggleButton = true
    view.allowsPictureInPicturePlayback = false
    view.player = player
    return view
  }

  func updateNSView(_ view: AVPlayerView, context: Context) {
    if view.player !== player { view.player = player }
  }

  static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) {
    view.player = nil
  }
}

private struct XPlayerSheet: View {
  @ObservedObject var playback: XVideoPlayback
  let label: String
  let openPost: (() -> Void)?

  private var issue: (title: String, detail: String) {
    switch playback.state {
    case .proxy:
      ("The player needs system network settings",
       "The Mac player can’t use Hangar’s network override. No video request was sent.")
    case .unavailable:
      ("No playable video found", "X didn’t provide a compatible MP4 for this clip.")
    default:
      ("The video couldn’t load", "Check your connection or try the original post.")
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 12) {
        Text("Video on X").font(.headline).accessibilityAddTraits(.isHeader)
        Text(label).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
        Spacer(minLength: 0)
        Button("Done") { playback.close() }
          .keyboardShortcut(.cancelAction).accessibilityIdentifier("x-video-done")
      }
      .padding(.horizontal, 16).frame(minHeight: 52)
      Divider()
      switch playback.state {
      case .playing, .loading:
        ZStack {
          Color.black
          XPlayerView(player: playback.player)
          if playback.state == .loading {
            ProgressView("Opening video…").colorScheme(.dark)
          }
        }
      case .unavailable, .failed, .proxy:
        VStack(spacing: 12) {
          Text(issue.title).font(.headline).accessibilityAddTraits(.isHeader)
          Text(issue.detail)
            .foregroundStyle(.secondary).multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
          HStack {
            if let openPost {
              Button("Open post in browser") {
                playback.close()
                openPost()
              }
            }
            if playback.state == .failed { Button("Retry") { playback.begin() } }
          }
        }
        .padding(20).frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
  }
}
#endif
