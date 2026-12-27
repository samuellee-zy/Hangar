#if NATIVE_RELEASE
import SwiftUI

@MainActor
final class MusePanel: ObservableObject {
  nonisolated static let home = "https://muse.ai/"
  private struct Settings: Codable {
    var width = 390.0
    var chat = MusePanel.home
  }

  @Published private(set) var isOpen = false
  @Published private(set) var error: String?
  private(set) var page: HGChromiumView?
  var wantsFocus = false
  private var file: URL?
  private var settings = Settings()
  var width: Double { settings.width }

  // Only store a chat address. Authentication redirects and one-time parameters
  // can pass through the same browser during sign-in.
  static func chatURL(_ raw: String) -> String? {
    guard raw.utf8.count <= 2048, let url = URLComponents(string: raw),
      url.scheme == "https", url.host?.lowercased() == "muse.ai", url.port == nil || url.port == 443,
      url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else { return nil }
    if url.path.isEmpty || url.path == "/" { return home }
    guard url.percentEncodedPath.range(of: #"^/(chat|chats|c|conversation|conversations)/[A-Za-z0-9_-]+/?$"#,
                                      options: .regularExpression) != nil else { return nil }
    return "https://muse.ai" + url.percentEncodedPath
  }

  func toggle(in directory: URL) {
    isOpen.toggle()
    wantsFocus = isOpen
    guard isOpen else { return }
    if file == nil {
      let location = directory.appendingPathComponent("muse-panel.json")
      file = location
      if let data = try? Data(contentsOf: location), let saved = try? JSONDecoder().decode(Settings.self, from: data) {
        settings.width = min(720, max(300, saved.width))
        settings.chat = Self.chatURL(saved.chat) ?? Self.home
      }
    }
    if page == nil { openPage() }
    focus()
  }

  func focus() {
    guard isOpen, wantsFocus, let page, page.window?.isKeyWindow == true,
      page.window?.attachedSheet == nil else { return }
    page.focusBrowser()
  }

  private func openPage() {
    let view = HGChromiumView(frame: NSRect(x: 0, y: 0, width: width, height: 640))
    view.setAccessibilityLabel("Muse chat")
    view.allowNavigation = { source, raw, method, subframe, newTab, popup, gesture, redirect, activated in
      let request = NavigationRequest(source: source, destination: raw, method: method,
        subframe: subframe, newTab: newTab, popup: popup, gesture: gesture,
        redirect: redirect, activated: activated)
      switch decideNavigation(connection: nil, request: request) {
      case .inPane: return true
      case .external: openLinkInBrowser(raw)
      case .refuse: break
      }
      return false
    }
    view.trustedOrigin = { raw in
      URL(string: raw)?.scheme == "https" &&
        routeMuseNavigation(destination: raw, subframe: false, userLink: false) == .inPane
    }
    view.confirmSignIn = BrowserPane.confirmSignIn(for: "Muse")
    view.canOpenWebLink = { canOpenWebLink(destination: $0) }
    view.openWebLink = { raw in
      if canOpenWebLink(destination: raw) { openLinkInBrowser(raw) }
    }
    view.acceptsPaneFocus = { [weak self, weak view] in
      self?.wantsFocus == true && self?.isOpen == true && view?.window?.attachedSheet == nil
    }
    view.gotFocus = { [weak self] in
      if let self { wantsFocus = isOpen }
    }
    view.addressChanged = { [weak self] raw in
      guard let self, let chat = Self.chatURL(raw), settings.chat != chat else { return }
      settings.chat = chat
      save()
    }
    view.loadFailed = { [weak self] explanation in self?.error = explanation }
    guard view.openMuseURL(settings.chat) else {
      error = "Hangar could not open the Muse browser."
      return
    }
    page = view
  }

  func retry() {
    error = nil
    if let page, page.mainBrowserReady { _ = page.navigate(settings.chat) }
    else { page?.closePage(); openPage() }
  }

  func saveWidth(_ width: Double) {
    guard settings.width != width else { return }
    objectWillChange.send()
    settings.width = width
    save()
  }

  private func save() {
    guard let file else { return }
    do { try JSONEncoder().encode(settings).write(to: file, options: .atomic) }
    catch { NSLog("Could not save Muse panel preferences: %@", error.localizedDescription) }
  }
}

struct MuseWorkspace<Work: View>: View {
  @ObservedObject var muse: MusePanel
  let minimumWorkWidth: CGFloat
  @ViewBuilder let work: () -> Work
  @ViewState private var dragStart: CGFloat?
  @ViewState private var dragWidth: CGFloat?

  var body: some View {
    GeometryReader { area in
      let overlay = area.size.width < minimumWorkWidth + 300
      let limit = max(1, min(720, area.size.width - (overlay ? 32 : minimumWorkWidth)))
      let minimum = min(300, limit)
      let width = min(limit, max(minimum, dragWidth ?? muse.width))
      work()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.trailing, muse.isOpen && !overlay ? width : 0)
        .overlay(alignment: .trailing) {
          if muse.isOpen {
            HStack(spacing: 0) {
              Rectangle().fill(WorkspaceStyle.surface)
                .frame(width: 7)
                .overlay { Divider().allowsHitTesting(false) }
                .contentShape(Rectangle())
                .onHover { inside in
                  if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                }
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
                  .onChanged { drag in
                    let start = dragStart ?? width
                    dragStart = start
                    dragWidth = min(limit, max(minimum, start - drag.translation.width))
                  }
                  .onEnded { drag in
                    muse.saveWidth(min(limit, max(minimum, (dragStart ?? width) - drag.translation.width)))
                    dragStart = nil
                    dragWidth = nil
                  })
                .accessibilityElement(children: .ignore)
                .accessibilityIdentifier("muse-width")
                .accessibilityLabel("Muse panel width")
                .accessibilityValue("\(Int(width)) points")
                .accessibilityAdjustableAction { direction in
                  muse.saveWidth(min(limit, max(minimum, width + (direction == .increment ? 32 : -32))))
                }
              ZStack {
                if let page = muse.page { WebSurface(page: page).id(ObjectIdentifier(page)) }
                if let error = muse.error {
                  VStack(spacing: 8) {
                    Text(error).multilineTextAlignment(.center)
                    Button("Retry", action: muse.retry)
                  }.padding().frame(maxWidth: .infinity, maxHeight: .infinity).background(WorkspaceStyle.surface)
                }
              }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(width: width)
            .background(WorkspaceStyle.surface)
            .task { await Task.yield(); muse.focus() }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
              if let window = note.object as? NSWindow, muse.page?.window === window { muse.focus() }
            }
            .onDisappear { dragStart = nil; dragWidth = nil }
          }
        }
    }
  }
}

struct MuseToolbarButton: View {
  @ObservedObject var muse: MusePanel
  let toggle: () -> Void
  var body: some View {
    Button(action: toggle) {
      Label("Muse", systemImage: muse.isOpen ? "sidebar.right.fill" : "sidebar.right")
        .labelStyle(.titleAndIcon)
    }
    .help(muse.isOpen ? "Hide Muse" : "Open Muse")
    .accessibilityValue(muse.isOpen ? "Expanded" : "Collapsed")
    .accessibilityIdentifier("toggle-muse")
  }
}
#endif
