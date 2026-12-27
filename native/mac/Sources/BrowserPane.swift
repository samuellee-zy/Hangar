#if !CEF_COMPARISON
  // A service owns its WebKit delegates, named data store, child windows and isolated playback world.
  import AppKit
  import SwiftUI
  import WebKit
  import UniformTypeIdentifiers

  typealias BrowserRules = WKContentRuleList

  @MainActor
  final class BrowserPane: NSObject, ObservableObject, WKUIDelegate, WKNavigationDelegate,
    WKDownloadDelegate, WKScriptMessageHandler, NSWindowDelegate
  {
    private(set) var connection: BrowserConnection
    let store: WKWebsiteDataStore
    private(set) var page: WKWebView?
    private var children: [NSWindow: WKWebView] = [:]
    private var frames: [WKWebView: [WKFrameInfo]] = [:]
    private let playbackWorld = WKContentWorld.world(name: "Hangar Playback")
    private let playback: String
    private var rules: WKContentRuleList?
    // An IdP approved during this sign-in can navigate this pane. It receives no device permissions.
    private var signInHosts: Set<String> = []
    private var askingForHost = false
    private(set) var lastRefusedHost: String?
    private(set) var mainFrameActions = 0
    private var pointerInside = 0
    private var pointerDelivered = 0
    private var eventMonitor: Any?
    private var committedOrigins: [WKWebView: URL] = [:]
    // These counters discriminate a covered view from a provider refusing a navigation.
    // No coordinates, form contents, request URLs or keystrokes are retained.
    var hitSummary: [String: Any] {
      [
        "pointerInPage": pointerInside, "pointerHitWebView": pointerDelivered,
        "mainFrameActions": mainFrameActions,
        "host": location, "refusedHost": lastRefusedHost as Any? ?? NSNull(),
      ]
    }
    private var resumeURL: URL?
    private var statusObservation: NSKeyValueObservation?
    private var historyObservation: NSKeyValueObservation?
    @Published private(set) var canGoBack = false
    @Published private(set) var playing = false
    @Published private(set) var sleeping = true
    @Published private(set) var errorText: String?
    @Published private(set) var busy = false
    @Published private(set) var location = ""

    init(connection: BrowserConnection, rules: WKContentRuleList, playback: String) throws {
      guard let uuid = UUID(uuidString: connection.storeId) else {
        throw LabError("Invalid website data store.")
      }
      self.connection = connection
      self.store = WKWebsiteDataStore(forIdentifier: uuid)
      self.rules = rules
      self.playback = playback
    }

    private func installMuteScript(_ controller: WKUserContentController) {
      let initial = connection.muted ? "true" : "false"
      controller.removeAllUserScripts()
      controller.addUserScript(
        WKUserScript(
          source: playback + "\nsetHangarMute(" + initial + ")", injectionTime: .atDocumentStart,
          forMainFrameOnly: false, in: playbackWorld))
    }
    func wake() {
      guard page == nil else { return }
      let config = WKWebViewConfiguration()
      config.websiteDataStore = store
      let controller = config.userContentController
      controller.add(PlaybackMessages(self), contentWorld: playbackWorld, name: "hangarPlayback")
      installMuteScript(controller)
      if connection.blockAds, let rules { controller.add(rules) }
      let view = makeView(config)
      page = view
      eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) {
        [weak self, weak view] event in
        guard let self, let view, let window = view.window, event.window === window,
          let content = window.contentView,
          view.bounds.contains(view.convert(event.locationInWindow, from: nil))
        else { return event }
        self.pointerInside += 1
        let point =
          content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        if let hit = content.hitTest(point), hit === view || hit.isDescendant(of: view) {
          self.pointerDelivered += 1
        }
        return event
      }
      sleeping = false
      historyObservation = view.observe(\.canGoBack, options: [.initial, .new]) { [weak self] view, _ in
        Task { @MainActor in
          guard let self, self.page === view else { return }
          self.canGoBack = view.canGoBack
        }
      }
      statusObservation = view.observe(\.url, options: [.new]) { [weak self] view, _ in
        Task { @MainActor in self?.location = view.url?.host ?? "" }
      }
      let requested = resumeURL?.absoluteString ?? connection.startUrl
      guard let url = URL(string: googleSignInEntry(connection: connection, destination: requested) ?? requested),
        routeNavigation(
          connection: connection, destination: url.absoluteString, subframe: false, userLink: false)
          == .inPane
      else {
        errorText = "This connection needs a valid start page."
        return
      }
      view.load(URLRequest(url: url))
    }

    private func makeView(_ configuration: WKWebViewConfiguration) -> WKWebView {
      let view = WKWebView(frame: .zero, configuration: configuration)
      view.navigationDelegate = self
      view.uiDelegate = self
      view.allowsBackForwardNavigationGestures = true
      view.pageZoom = connection.zoom
      view.isInspectable = true
      view.setAccessibilityLabel(connection.name + ", " + connection.accountLabel)
      return view
    }

    static func compileRules(_ text: String) async throws -> WKContentRuleList {
      let name = "hangar-" + digest(Data(text.utf8))
      guard
        let rules = try await WKContentRuleListStore.default().compileContentRuleList(
          forIdentifier: name, encodedContentRuleList: text)
      else { throw LabError("WebKit could not compile the content blocking rules.") }
      return rules
    }
    func findText(_ text: String) { page?.find(text) { _ in } }
    func retry() {
      if page?.url == nil {
        dispose()
        wake()
      } else {
        page?.reload()
      }
    }

    func replaceRules(_ next: WKContentRuleList) {
      for controller in Set(allPages.map { $0.configuration.userContentController }) {
        if let rules { controller.remove(rules) }
        if connection.blockAds { controller.add(next) }
      }
      rules = next

    }

    func update(_ next: BrowserConnection) {
      let previous = connection
      connection = next
      if previous.zoom != next.zoom { for view in allPages { view.pageZoom = next.zoom } }
      if previous.blockAds != next.blockAds, let rules {
        for controller in Set(allPages.map { $0.configuration.userContentController }) {
          if next.blockAds { controller.add(rules) } else { controller.remove(rules) }
        }

      }
      if previous.muted != next.muted {
        for controller in Set(allPages.map { $0.configuration.userContentController }) {
          installMuteScript(controller)
        }
        for (view, known) in frames {
          for frame in known { mute(view, frame: frame) }
        }
      }
      objectWillChange.send()
    }
    private var allPages: [WKWebView] { [page].compactMap { $0 } + children.values }
    private func mute(_ view: WKWebView, frame: WKFrameInfo) {
      view.callAsyncJavaScript(
        "globalThis.setHangarMute?.(value)", arguments: ["value": connection.muted],
        in: frame, in: playbackWorld, completionHandler: nil)
    }
    func userContentController(
      _ controller: WKUserContentController, didReceive message: WKScriptMessage
    ) {
      guard let view = message.webView, message.body as? String == "ready", allPages.contains(view)
      else { return }
      if message.frameInfo.isMainFrame { frames[view] = [] }
      frames[view, default: []].append(message.frameInfo)
      mute(view, frame: message.frameInfo)
    }
    func refreshPlayback() async {
      var active = false
      for view in allPages {
        if await view.requestMediaPlaybackState() == .playing { active = true }
      }
      if active != playing { playing = active }
    }
    static func checkUnload(_ panes: [BrowserPane]) async throws {
      for pane in panes where !pane.sleeping { try await pane.inspectPage() }
    }
    private func inspectPage() async throws {
      await refreshPlayback()
      guard let view = page, !view.isLoading,
        try await view.evaluateJavaScript("""
        document.readyState === 'complete' && !document.querySelector('frame,iframe') &&
          !Array.from(document.querySelectorAll('textarea,input,[contenteditable]')).some(el =>
            el.isContentEditable ? !!el.textContent.trim() : el.type !== 'hidden' &&
              (el.value !== el.defaultValue || el.checked !== el.defaultChecked))
        """, in: nil, contentWorld: playbackWorld) as? Bool == true, page === view, !view.isLoading
      else { throw LabError("A draft or an incomplete inspection requires this page to stay awake.") }
      let capture = allPages.contains {
        $0.cameraCaptureState != .none || $0.microphoneCaptureState != .none
      }
      guard canUnload(playing: playing, capturing: capture, childWindowOpen: !children.isEmpty)
      else {
        throw LabError(
          "End playback or capture and close this connection’s child windows before sleeping it.")
      }
    }
    func sleep(ifStillEligible: () -> Bool = { true }) async throws {
      try await inspectPage()
      guard ifStillEligible() else { throw LabError("This connection is in use again.") }
      if let url = page?.url, url.scheme == "https" || url.scheme == "http" { resumeURL = url }
      dispose()
    }
    func dispose() {
      let windows = Array(children.keys)
      for window in windows { window.close() }
      page?.stopLoading()
      page?.removeFromSuperview()
      frames.removeAll()
      committedOrigins.removeAll()
      if let eventMonitor {
        NSEvent.removeMonitor(eventMonitor)
        self.eventMonitor = nil
      }
      statusObservation = nil
      historyObservation = nil
      canGoBack = false
      page = nil
      sleeping = true
      playing = false
      busy = false
      errorText = nil
    }

    func webView(
      _ view: WKWebView, decidePolicyFor action: WKNavigationAction,
      decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
      guard let url = action.request.url else {
        decisionHandler(.cancel)
        return
      }
      if action.targetFrame?.isMainFrame == true { mainFrameActions += 1 }
      let userLink = action.navigationType == .linkActivated
      let localGrant =
        url.scheme == "https" && url.user == nil && url.password == nil
        && signInHosts.contains(url.host ?? "")
      let route: NavigationRoute =
        localGrant
        ? .inPane
        : routeNavigation(
          connection: connection, destination: url.absoluteString,
          subframe: action.targetFrame?.isMainFrame == false, userLink: userLink)
      switch route {
      case .inPane: decisionHandler(action.shouldPerformDownload ? .download : .allow)
      case .external:
        decisionHandler(.cancel)
        NSWorkspace.shared.open(url)
      case .refuse:
        if shouldAskAboutSignIn(view, action: action, url: url), let window = view.window,
          let host = url.host, !askingForHost
        {
          askingForHost = true
          let alert = NSAlert()
          alert.messageText = "Continue sign-in at " + host + "?"
          alert.informativeText =
            connection.name + " · " + connection.accountLabel
            + " requested this destination. Continue if you recognise it as your sign-in provider."
          alert.addButton(withTitle: "Stay here")
          alert.addButton(withTitle: "Continue sign-in")
          alert.beginSheetModal(for: window) { [weak self] answer in
            self?.askingForHost = false
            if let self, answer == .alertSecondButtonReturn {
              self.signInHosts.insert(host)
              self.lastRefusedHost = nil
              decisionHandler(.allow)
            } else {
              decisionHandler(.cancel)
            }
          }
          return
        }
        decisionHandler(.cancel)
        if action.targetFrame?.isMainFrame != false {
          lastRefusedHost = url.host
          errorText =
            "Navigation to " + (url.host ?? "this address") + " was blocked for this connection."
        }
      }
    }
    private func shouldAskAboutSignIn(_ view: WKWebView, action: WKNavigationAction, url: URL)
      -> Bool
    {
      guard action.targetFrame?.isMainFrame == true, url.scheme == "https", url.host != nil,
        url.user == nil, url.password == nil, let source = committedOrigins[view] ?? view.url,
        source.scheme == "https",
        routeNavigation(
          connection: connection, destination: source.absoluteString, subframe: false,
          userLink: false) == .inPane
          || signInHosts.contains(source.host ?? "")
      else { return false }
      let params = Set(
        (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map(\.name))
      return params.contains("SAMLRequest")
        || params.contains("client_id")
          && !params.isDisjoint(with: ["redirect_uri", "response_type"])
        || ["accounts.google.com", "login.microsoftonline.com", "login.live.com"].contains(
          source.host ?? "")
        || signInHosts.contains(source.host ?? "")
    }

    func webView(
      _ view: WKWebView, decidePolicyFor response: WKNavigationResponse,
      decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
    ) {
      if response.isForMainFrame, let url = response.response.url,
        !(url.scheme == "https" && url.user == nil && url.password == nil
          && signInHosts.contains(url.host ?? "")),
        routeNavigation(
          connection: connection, destination: url.absoluteString, subframe: false, userLink: false)
          != .inPane
      {
        lastRefusedHost = url.host
        errorText = "The redirect to " + (url.host ?? "this address") + " was refused."
        decisionHandler(.cancel)
      } else {
        decisionHandler(response.canShowMIMEType ? .allow : .download)
      }
    }
    func webView(_ view: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
      if view === page {
        busy = true
        errorText = nil
        lastRefusedHost = nil
      }
    }
    func webView(_ view: WKWebView, didCommit navigation: WKNavigation!) {
      // Keep only the committed origin. A redirect can already have changed the provisional URL.
      if let url = view.url, let scheme = url.scheme, let host = url.host {
        committedOrigins[view] = URL(string: scheme + "://" + host)
      }
    }
    func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) {
      if view === page { busy = false }
    }
    func webView(
      _ view: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
      withError error: Error
    ) { failed(view, error) }
    func webView(_ view: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
      failed(view, error)
    }
    private func failed(_ view: WKWebView, _ error: Error) {
      guard view === page else { return }
      busy = false
      let failure = error as NSError
      if let host = lastRefusedHost,
        failure.domain == WKError.errorDomain || failure.domain == "WebKitErrorDomain"
      {
        errorText = "The sign-in or page redirect to " + host + " was refused."
      } else if failure.code != NSURLErrorCancelled {
        errorText = error.localizedDescription
      }
    }
    func webViewWebContentProcessDidTerminate(_ view: WKWebView) {
      if view === page {
        busy = false
        errorText = "The web content process stopped. Reload to reconnect."
      }
    }

    func webView(
      _ view: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
      initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void
    ) {
      let origin = frame.securityOrigin
      let reminder = isCalendarStartReminder(scheme: origin.protocol, host: origin.host,
        port: origin.port == 0 ? nil : origin.port, message: message)
      guard !reminder, let window = view.window else {
        completionHandler()
        return
      }
      let alert = pageDialog(frame, message)
      alert.addButton(withTitle: "OK")
      alert.beginSheetModal(for: window) { _ in completionHandler() }
    }
    func webView(
      _ view: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
      initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void
    ) {
      guard let window = view.window else {
        completionHandler(false)
        return
      }
      let alert = pageDialog(frame, message)
      alert.addButton(withTitle: "OK")
      alert.addButton(withTitle: "Cancel")
      alert.beginSheetModal(for: window) { completionHandler($0 == .alertFirstButtonReturn) }
    }
    private func pageDialog(_ frame: WKFrameInfo, _ message: String) -> NSAlert {
      let alert = NSAlert()
      alert.messageText = frame.securityOrigin.host
      alert.informativeText = String(message.prefix(1500))
      return alert
    }

    func webView(
      _ view: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
      initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
      decisionHandler: @escaping (WKPermissionDecision) -> Void
    ) {
      let permitted = mayRequestMedia(
        connection: connection, origin: origin.protocol + "://" + origin.host)
      decisionHandler(permitted ? .prompt : .deny)
    }
    func webView(
      _ view: WKWebView, createWebViewWith config: WKWebViewConfiguration,
      for action: WKNavigationAction, windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
      let source = action.sourceFrame.securityOrigin
      let origin = source.protocol + "://" + source.host
      guard action.targetFrame == nil, config.websiteDataStore.identifier == store.identifier,
        routeNavigation(
          connection: connection, destination: origin, subframe: false, userLink: false) == .inPane
          || (source.protocol == "https" && signInHosts.contains(source.host)),
        (action.request.url?.scheme ?? "about") != "about" || connection.blankPopups,
        routeNavigation(
          connection: connection, destination: action.request.url?.absoluteString ?? "about:blank",
          subframe: false, userLink: false) == .inPane
      else { return nil }
      return child(config, pinControl: false)
    }
    func popOut() {
      guard let page, let url = page.url else { return }
      child(page.configuration, pinControl: true).load(URLRequest(url: url))
    }
    private func child(_ config: WKWebViewConfiguration, pinControl: Bool) -> WKWebView {
      let view = makeView(config)
      let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 820, height: 660),
        styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered,
        defer: false)
      window.title = connection.name + " · " + connection.accountLabel
      window.contentView = view
      if pinControl {
        _ = PopoutToolbar(window: window)
      }
      window.delegate = self
      window.isReleasedWhenClosed = false
      children[window] = view
      window.center()
      window.makeKeyAndOrderFront(nil)
      return view
    }
    func webViewDidClose(_ view: WKWebView) { children.first { $0.value === view }?.key.close() }
    func windowWillClose(_ notification: Notification) {
      guard let window = notification.object as? NSWindow,
        let view = children.removeValue(forKey: window)
      else { return }
      committedOrigins.removeValue(forKey: view)
      frames.removeValue(forKey: view)
      view.stopLoading()
      view.uiDelegate = nil
      view.navigationDelegate = nil
    }

    func webView(
      _ view: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload
    ) { download.delegate = self }
    func webView(
      _ view: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload
    ) { download.delegate = self }
    func download(
      _ download: WKDownload, decideDestinationUsing response: URLResponse,
      suggestedFilename: String, completionHandler: @escaping (URL?) -> Void
    ) {
      let panel = NSSavePanel()
      panel.nameFieldStringValue = (suggestedFilename as NSString).lastPathComponent
      panel.begin { result in completionHandler(result == .OK ? panel.url : nil) }
    }
    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
      errorText = error.localizedDescription
    }
  }

  @MainActor
  private final class PlaybackMessages: NSObject, WKScriptMessageHandler {
    weak var owner: BrowserPane?
    init(_ owner: BrowserPane) { self.owner = owner }
    func userContentController(
      _ controller: WKUserContentController, didReceive message: WKScriptMessage
    ) {
      owner?.userContentController(controller, didReceive: message)
    }
  }

  struct WebSurface: NSViewRepresentable {
    let page: WKWebView
    func makeNSView(context: Context) -> WKWebView { page }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
  }

#endif
