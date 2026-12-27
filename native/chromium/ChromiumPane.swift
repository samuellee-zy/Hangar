import AppKit
// This adapter is linked only into the Chromium comparison bundle.
import SwiftUI

typealias BrowserRules = HGFilterRules

@MainActor
final class BrowserPane: NSObject, ObservableObject, NSWindowDelegate {
  private(set) var connection: BrowserConnection
  private(set) var page: HGChromiumView?
  private var popouts: [NSWindow: HGChromiumView] = [:]
  var downloadDestination: ((UInt, String) -> String?)?
  var downloadEnded: ((Download) -> Void)?
  var receivedIcon: ((Data) -> Void)?
  var routeProduct: ((ProductLink, String, NSWindow?) -> Bool)?
  var routeSibling: ((String, String, NSWindow?) -> Bool)?
  var routeExternal: ((String) -> Bool)?
  private let verification = OktaVerification()
  var verifyingWithOkta: Bool { pageStatus == .signIn && page?.oktaSite != nil }
  var fastPassBlocked: Bool { verifyingWithOkta && page?.fastPassBlocked == true }

  func startOktaVerify() {
    guard let page, let site = page.oktaSite, verifyingWithOkta,
      page.window?.isKeyWindow == true, !page.isHiddenOrHasHiddenAncestor else { return }
    hiddenNotice = false
    errorText = nil
    verification.open(browser: -1) { [weak self, weak page] in
      self?.page === page && page?.oktaSite == site && page?.window?.isVisible == true
    }
  }
  func resetFastPass() {
    guard verifyingWithOkta, let page, page.window?.isKeyWindow == true else { return }
    hiddenNotice = false
    errorText = page.resetFastPass()
      ? "FastPass permission reset for this site. Choose FastPass again to let the site ask."
      : "This Mac still blocks FastPass for this site. Choose another method or check with your IT team."
  }
  private var pendingURL: String?
  private var pendingTeamsInvites: [String] = []
  private var resumeURL: String?
  private func serviceOrigin(_ raw: String) -> Bool {
    guard let page = URLComponents(string: raw),
      let home = URLComponents(string: connection.startUrl),
      page.scheme?.lowercased() == "https", home.scheme?.lowercased() == "https",
      let host = page.host?.lowercased(), host == home.host?.lowercased(), page.user == nil,
      page.password == nil
    else { return false }
    return (page.port ?? 443) == (home.port ?? 443)
  }
  private func entryURL(_ requested: String) -> String {
    googleSignInEntry(connection: connection, destination: requested) ?? requested
  }
  func navigate(_ requested: String) {
    let raw = entryURL(requested)
    guard
      routeNavigation(connection: connection, destination: raw, subframe: false, userLink: false)
        == .inPane
    else { return }
    if page?.navigate(raw) != true { pendingURL = raw }
  }
  var acceptsPaneFocus: (() -> Bool)?
  var receivedFocus: (() -> Void)?
  weak var webPush: WebPushCoordinator?
  private static let subscriptionScript = try? bundledText("push-subscription", "js")
  private var processedPush: [UUID] = []
  private func pushOrigin() -> String? {
    guard var origin = URLComponents(string: connection.startUrl), origin.scheme == "https",
      origin.host != nil
    else { return nil }
    origin.path = ""
    origin.query = nil
    origin.fragment = nil
    if origin.port == 443 { origin.port = nil }
    return origin.string?.lowercased()
  }
  private func inspectSubscription(_ view: HGChromiumView, row: [String: Any]) {
    guard let manager = webPush, let origin = pushOrigin(),
      let state = row["state"] as? [String: Any],
      state["origin"] as? String == origin,
      let data = (state["push"] as? String)?.data(using: .utf8),
      data.count <= 512, let job = try? JSONDecoder().decode([String: String].self, from: data),
      let rawID = job["id"], let id = UUID(uuidString: rawID), !processedPush.contains(id),
      let action = job["operation"], ["get", "subscribe", "unsubscribe"].contains(action),
      let browser = row["id"] as? Int32
    else { return }
    processedPush.append(id)
    if processedPush.count > 128 { processedPush.removeFirst() }
    let c = connection
    Task { [weak self, weak view] in
      let result: [String: String]?
      do {
        result = try await manager.subscription(c, operation: action, vapid: job["vapid"] ?? "")
      } catch {
        self?.errorText = error.localizedDescription
        result = nil
      }
      guard let self, self.connection.storeId == c.storeId,
        let originData = try? JSONEncoder().encode(origin),
        let encoded = try? JSONEncoder().encode(result),
        let quoted = try? JSONEncoder().encode(String(decoding: encoded, as: UTF8.self))
      else { return }
      let script =
        "if(location.origin===" + String(decoding: originData, as: UTF8.self)
        + "){const n=document.querySelector('meta[data-hangar-push]'); if(n && JSON.parse(n.dataset.hangarPush).id==='"
        + id.uuidString.lowercased() + "')n.dataset.hangarReply="
        + String(decoding: quoted, as: UTF8.self) + "}"
      _ = view?.performDocumentAction(script, browser: browser)
    }
  }
  private var surfaces: [HGChromiumView] { [page].compactMap { $0 } + Array(popouts.values) }
  static let inspectionLibrary = try? bundledText("page-tools", "js")
  static let inspectionRules: [String: [String: Any]] = {
    guard let raw = try? bundledText("page-rules", "json"),
      let values = try? JSONSerialization.jsonObject(with: Data(raw.utf8))
        as? [String: [String: Any]]
    else { return [:] }
    return values
  }()
  private var documents: [(HGChromiumView, [String: Any])] {
    surfaces.flatMap { view in
      view.documentStates().compactMap { data in
        guard let row = data as? [String: Any] else { return nil }
        return (view, row)
      }
    }
  }
  private var meetingDocument: (HGChromiumView, [String: Any])? {
    documents.first {
      ($0.1["state"] as? [String: Any]).flatMap { $0["meeting"] as? [String: Any] }?["inCall"]
        as? Bool == true
    }
  }
  var meeting: [String: Any]? {
    guard let (_, row) = meetingDocument, let state = row["state"] as? [String: Any],
      var value = state["meeting"] as? [String: Any]
    else { return nil }
    if var controls = value["controls"] as? [String: Any],
      controls["share"] as? Bool == true
        && (row["capturing"] as? Bool != true || state["screenCapture"] as? Bool != true)
    {
      controls["share"] = NSNull()
      value["controls"] = controls
    }
    return value
  }
  var hasCall: Bool {
    meetingDocument != nil || surfaces.contains { $0.hasCallWindow || $0.capturing }
  }
  private var mainDocument: [String: Any]? {
    page?.documentStates().first(where: { $0["main"] as? Bool == true })?["state"] as? [String: Any]
  }
  var unreadCount: Int? { (mainDocument?["count"] as? Int).map { min(999999, max(0, $0)) } }
  var conversations: [[String: Any]] {
    (mainDocument?["conversations"] as? [[String: Any]] ?? []).prefix(30).compactMap { item in
      guard let id = item["id"] as? String, let name = item["name"] as? String,
        let unread = item["unread"] as? Int, let mention = item["mention"] as? Bool,
        let order = item["order"] as? Int
      else { return nil }
      return [
        "id": String(id.prefix(200)), "name": String(name.prefix(200)),
        "unread": min(999999, max(0, unread)), "mention": mention, "order": order,
      ]
    }
  }
  func openConversation(_ id: String) -> Bool {
    guard conversations.contains(where: { $0["id"] as? String == id }),
      let template = Self.inspectionRules[connection.catalogId]?["open"] as? String,
      let encoded = try? JSONEncoder().encode(id), let page,
      let row = page.documentStates().first(where: { $0["main"] as? Bool == true }),
      let browser = row["id"] as? Int32
    else { return false }
    let script = template.replacingOccurrences(
      of: "\"HANGAR_CONVERSATION_ID\"", with: String(decoding: encoded, as: UTF8.self))
    return page.performDocumentAction(script, browser: browser)
  }
  func meetingControl(_ control: String, want: Bool?) -> Bool {
    guard let (view, row) = meetingDocument, let browser = row["id"] as? Int32,
      let controls = meeting?["controls"] as? [String: Any], let observed = controls[control],
      let rules = Self.inspectionRules[connection.catalogId]?["meeting"] as? [String: Any],
      let spec = (rules["controls"] as? [String: [String: Any]])?[control],
      let selector = spec["selector"] as? String, let quoted = try? JSONEncoder().encode(selector)
    else { return false }
    if let want {
      guard let state = observed as? Bool else { return false }
      if state == want { return true }
    }
    return view.performDocumentAction(
      "document.querySelector(" + String(decoding: quoted, as: UTF8.self) + ")?.click()",
      browser: browser)
  }
  func returnToCall() -> Bool {
    if let (view, row) = meetingDocument, let id = row["id"] as? Int32 {
      if view === page && row["main"] as? Bool == true { return false }
      if view.raiseBrowser(id) { return true }
    }
    if surfaces.contains(where: { $0.raiseCallWindow() }) { return true }
    if let view = popouts.values.first(where: { $0.capturing }) {
      view.window?.makeKeyAndOrderFront(nil)
      return true
    }
    return false
  }
  struct Download: Identifiable {
    let id: UInt
    let path: String
    let received: Int64
    let total: Int64
    let state: String
  }
  @Published private(set) var downloads: [Download] = []
  @Published private(set) var matches = ""
  private var rules: BrowserRules
  @Published private(set) var playing = false
  private var videoPlayback: XVideoPlayback?
  @Published private(set) var sleeping = true
  @Published private(set) var errorText: String?
  @Published private(set) var health: ConnectionHealth = .sleeping
  @Published private var xStatus: ConnectionHealth?
  var pageStatus: ConnectionHealth {
    if (health == .loaded || health == .signIn), location == "x.com", let xStatus { return xStatus }
    return health
  }
  @Published private(set) var hiddenNotice = false
  private var slowLoad: Task<Void, Never>?
  private var documentCommitted = false
  // CEF can finish an interrupted frame with its original HTTP status.
  // Only the next main document may clear that interruption.
  private var interruptedDocument = false
  // A network failure after the document started can leave an editor
  // intact. Keep it accessible underneath an inline recovery notice.
  var needsRecoveryView: Bool {
    switch health {
    case .unavailable: true
    case .failed(let code): code < 0 && !documentCommitted
    default: false
    }
  }
  private(set) var responseCode: Int?
  #if HANGAR_FIXTURE
    private(set) var documentStarts = 0
    private(set) var documentReplies = 0
    private(set) var sleepAttempts = 0
    private static let publicCheck = ProcessInfo.processInfo.environment["HANGAR_PUBLIC_CHECK"] == "1"
    private var videoCheck: String?
    private(set) var verificationEvents: [String] = []
    var anonymousPageIndicator: String? {
      guard Self.publicCheck, let page, !sleeping else { return nil }
      page.pollDocuments()
      if let videoCheck { return videoCheck }
      let result = page.documentStates().first { $0["main"] as? Bool == true }
      return (result?["state"] as? [String: Any])?["fixtureIndicator"] as? String
    }
  #endif
  var notice: String? {
    if hiddenNotice { return nil }
    if let errorText { return errorText }
    if health == .refused, let host = lastRefusedHost {
      if refusedHTTP { return "Hangar stopped an unencrypted redirect to " + host + ". Use the secure site to sign in." }
      return "Hangar blocked a redirect to " + host + ". Check the site before allowing it in connection settings."
    }
    return pageStatus.message
  }
  private func beginLoad() {
    slowLoad?.cancel()
    documentCommitted = false
    if xStatus != nil { xStatus = nil }
    responseCode = nil
    hiddenNotice = false
    errorText = nil
    lastRefusedHost = nil
    refusedHTTP = false
    health = .loading
    slowLoad = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(20)) } catch { return }
      guard let self, self.health == .loading else { return }
      self.health = .slow
    }
  }
  func hideNotice() { hiddenNotice = true; errorText = nil }
  func openWebsite() {
    guard let url = ConnectionHealth.browserHome(connection.startUrl) else { return }
    openDefault(url.absoluteString)
  }
  @Published private(set) var busy = false
  @Published private(set) var canGoBack = false
  @Published private(set) var location = ""
  private(set) var lastRefusedHost: String?
  private var refusedHTTP = false
  private var mainFrameActions = 0
  private var externalOpens = 0
  var hitSummary: [String: Any] {
    [
      "engine": page?.diagnostics() ?? [:], "host": location, "externalOpens": externalOpens,
      "refusedHost": lastRefusedHost as Any? ?? NSNull(), "mainFrameActions": mainFrameActions,
    ]
  }

  init(connection: BrowserConnection, rules: BrowserRules, playback: String) throws {
    self.connection = connection
    self.rules = rules
    super.init()
    verification.problem = { [weak self] message in
      self?.hiddenNotice = false
      self?.errorText = message
    }
    #if HANGAR_FIXTURE
      if Self.publicCheck && ProcessInfo.processInfo.environment["HANGAR_WORKSPACE_FIXTURE"] == "1" {
        verification.record = { [weak self] event in
          guard let self, self.verificationEvents.count < 12 else { return }
          self.verificationEvents.append(event)
        }
      }
    #endif
  }
  static func compileRules(_ text: String, deferred: Bool = false) async throws -> BrowserRules {
    try await Task.detached(priority: .userInitiated) {
      try HGFilterRules(list: text, deferred: deferred)
    }.value
  }
  func replaceRules(_ next: BrowserRules) {
    rules = next
    for view in [page].compactMap({ $0 }) + popouts.values {
      view.filterRules = next
      // Apply new filters to subsequent requests without interrupting the current document.
    }
  }
  private func makePage() -> HGChromiumView {
    let view = HGChromiumView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
    let videos = connection.catalogId == "x" && serviceOrigin("https://x.com/") ? XPageVideos() : nil
    if let videos {
      view.xVideoResponse = { videos.receive($0) }
      view.playXVideo = { [weak self, weak view] request in
        #if HANGAR_FIXTURE
          if Self.publicCheck {
            if ProcessInfo.processInfo.environment["HANGAR_X_VIDEO_FIXTURE"] == "1",
              let self, let window = view?.window, self.videoCheck == nil
            {
              self.videoCheck = "video-opening"
              let sources = videos.options(for: request)
              Task { @MainActor [weak self] in
                self?.videoCheck = await XVideoContract.verify(post: request["post"], urls: sources, window: window)
              }
            }
            return
          }
        #endif
        guard let self, let view, let window = view.window,
          self.connection.catalogId == "x", self.videoPlayback == nil,
          self.surfaces.contains(where: { $0 === view }),
          !view.isHiddenOrHasHiddenAncestor, window.isKeyWindow, window.attachedSheet == nil
        else { return }
        let post = request["post"] ?? ""
        var openPost: (() -> Void)?
        if XVideoIndex.numeric(post) {
          openPost = { [weak self] in self?.openDefault("https://x.com/i/status/" + post) }
        }
        let playback = XVideoPlayback(sources: videos.options(for: request), muted: self.connection.muted,
                                      useSystemNetwork: HGUsesSystemProxy())
        self.videoPlayback = playback
        self.playing = true
        playback.present(in: window, label: self.connection.accountLabel, openPost: openPost) {
          [weak self, weak view, weak playback] in
          guard let self, self.videoPlayback === playback else { return }
          self.videoPlayback = nil
          self.playing = self.surfaces.contains { $0.playing }
          if view?.window?.isVisible == true { view?.focusBrowser() }
        }
      }
    }
    view.setAccessibilityLabel(connection.name + ", " + connection.accountLabel)
    view.playbackMuted = connection.muted
    view.blocking = connection.blockAds
    view.filterRules = rules
    view.allowsBlankPopups = connection.blankPopups
    if connection.catalogId == "teams" { view.teamsOrigin = { teamsOrigin(destination: $0) } }
    view.routeTeamsInvite = { [weak self] raw, window in
      guard productLink(destination: raw) == .teamsCall else { return false }
      return self?.routeProduct?(.teamsCall, raw, window) == true
    }
    if connection.catalogId == "slack" {
      view.remembersCapturePermissions = true
      view.huddleKey = { [weak self] raw, conversation in
        guard let self, routeNavigation(connection: self.connection, destination: raw,
          subframe: false, userLink: false) == .inPane else { return nil }
        return slackHuddleKey(destination: raw, conversation: conversation)
      }
    }
    view.suppressAlert = { raw, message in
      guard let origin = URLComponents(string: raw) else { return false }
      return isCalendarStartReminder(
        scheme: origin.scheme, host: origin.host, port: origin.port, message: message)
    }
    view.pageZoom = connection.zoom
    view.acceptsPaneFocus = { [weak self, weak view] in
      guard let self, let view, view.window?.attachedSheet == nil else { return false }
      return self.page === view
        ? self.acceptsPaneFocus?() == true : self.popouts.values.contains(view)
    }
    view.gotFocus = { [weak self, weak view] in
      guard let self, self.page === view, view?.window?.isKeyWindow == true,
        view?.window?.attachedSheet == nil
      else { return }
      self.receivedFocus?()
    }
    view.findResult = { [weak self, weak view] ordinal, count in
      if self?.page === view {
        self?.matches = count == 0 ? "No matches" : "\(ordinal) of \(count)"
      }
    }
    if connection.icon.isEmpty {
      view.receivedIcon = { [weak self] data in self?.receivedIcon?(data) }
    }
    view.downloadDestination = { [weak self] id, name in self?.downloadDestination?(id, name) }
    view.downloadChanged = { [weak self] id, path, received, total, state in
      guard let self else { return }
      let item = Download(id: id, path: path, received: received, total: total, state: state)
      if state != "Downloading", self.downloads.first(where: { $0.id == id })?.state != state {
        self.downloadEnded?(item)
      }
      if let i = self.downloads.firstIndex(where: { $0.id == id }) {
        self.downloads[i] = item
      } else {
        self.downloads.insert(item, at: 0)
      }
      if self.downloads.count > 100,
        let last = self.downloads.lastIndex(where: { $0.state != "Downloading" })
      {
        self.downloads.remove(at: last)
      }
    }
    view.signInForLanding = { [weak self] raw in
      guard let self else { return nil }
      return googleSignInEntry(connection: self.connection, destination: raw)
    }
    view.allowNavigation = { [weak self, weak view] source, raw, method, subframe, newTab, popup, gesture, redirect, activated in
      guard let self else { return false }
      if !subframe { self.mainFrameActions += 1 }
      let request = NavigationRequest(source: source, destination: raw, method: method,
        subframe: subframe, newTab: newTab, popup: popup, gesture: gesture,
        redirect: redirect, activated: activated)
      switch decideNavigation(connection: self.connection, request: request) {
      case .inPane: return true
      case .external:
        if canOpenWebLink(destination: raw) {
          if let product = siblingService(connection: self.connection, request: request),
            self.routeSibling?(product, raw, view?.window) == true { return false }
          self.openDefault(chatFileDestination(destination: raw) ?? raw)
        } else { self.openExternal(raw) }
      case .refuse:
        if !subframe, self.page === view {
          let refused = URL(string: raw)
          self.lastRefusedHost = refused?.host(percentEncoded: true)
          self.refusedHTTP = refused?.scheme?.lowercased() == "http"
          self.hiddenNotice = false
          self.errorText = nil
          self.responseCode = nil
          self.slowLoad?.cancel()
          self.health = .refused
        }
      }
      return false
    }
    view.inspectionLibrary = Self.inspectionLibrary
    view.inspectionScript =
      Self.inspectionRules[connection.catalogId]?["inspect"] as? String
      ?? "HangarPage.inspect({},null,null,unloading)"
    #if HANGAR_FIXTURE
      if Self.publicCheck, let script = view.inspectionScript,
        let indicator = try? bundledText("public-page", "js") {
        view.inspectionScript = "({...(" + script + "), fixtureIndicator: (\n" + indicator + "\n)})"
      }
    #endif
    view.customCSS = connection.customCss
    view.enablesPush = webPush?.allowed(connection) == true
    if let origin = pushOrigin(), let json = try? JSONEncoder().encode(origin),
      let code = Self.subscriptionScript
    {
      view.pushScript =
        "if(location.origin===" + String(decoding: json, as: UTF8.self) + "){" + code + "}"
    }
    view.customJS = connection.customJs
    view.serviceOrigin = { [weak self] in self?.serviceOrigin($0) == true }
    view.workspaceSignIn = { [weak self] source, destination, method in
      guard let self, self.connection.accountProvider == "google" else { return false }
      return workspaceSignIn(connection: self.connection, source: source, destination: destination, method: method)
    }
    if connection.accountProvider == "google" {
      view.oktaOrigin = { [weak self] site in
        guard let self else { return false }
        return workspaceOktaSite(connection: self.connection, site: site)
      }
      view.verifyRequest = { [weak self, weak view] site, link, browser, window, current, reply in
        guard let self, let view, let host = URL(string: site)?.host(percentEncoded: true),
          workspaceOktaSite(connection: self.connection, site: site) else { reply(false); return }
        let store = self.connection.storeId
        self.verification.request(site: host, service: self.connection.name, raw: link,
          browser: browser, window: window, current: { [weak self, weak view] in
            guard let self, let view, self.connection.storeId == store,
              self.page === view || self.popouts.values.contains(view) else { return false }
            #if !HANGAR_FIXTURE
              guard view.window != nil, !view.isHiddenOrHasHiddenAncestor else { return false }
            #endif
            return current()
          }, reply: reply)
      }
      view.dismissVerification = { [weak self] browser in self?.verification.dismiss(browser) }
    }
    view.trustedOrigin = { [weak self] raw in
      guard let self, let url = URLComponents(string: raw),
        let home = URLComponents(string: self.connection.startUrl)
      else { return false }
      let localPage =
        url.scheme == "http" && home.scheme == "http" && url.host == home.host
        && (url.port ?? 80) == (home.port ?? 80)
      guard url.scheme == "https" || localPage else { return false }
      return routeNavigation(
        connection: self.connection, destination: raw, subframe: false, userLink: false) == .inPane
    }
    view.confirmSignIn = Self.confirmSignIn(for: connection.name + " · " + connection.accountLabel)
    view.allowMediaPrompt = { [weak self] origin in
      self.map { mayRequestMedia(connection: $0.connection, origin: origin) } ?? false
    }
    view.canOpenWebLink = { canOpenWebLink(destination: $0) }
    view.openWebLink = { [weak self] raw in
      if canOpenWebLink(destination: raw) { self?.openDefault(raw) }
    }
    view.addressChanged = { [weak self, weak view] raw in
      let url = URL(string: raw)
      let host = url?.host ?? ""
      if let videos, host != "x.com" || XVideoIndex.isPrivatePath(url?.path ?? "") {
        videos.reset()
      }
      guard let self, self.page === view else { return }
      if host != self.location { self.location = host }
      if !host.isEmpty && (self.health == .loaded || self.health == .signIn) {
        let next = ConnectionHealth.page(raw)
        if self.health != next { self.health = next }
      }
      if let view { self.updateHistory(view.canGoBack) }
      if self.serviceOrigin(raw), raw.utf8.count <= 8192 { self.resumeURL = raw }
    }
    // Chromium's busy indicator also covers frames and in-document history.
    // Those do not produce another main-document result.
    view.documentStarted = { [weak self, weak view] in
      videos?.reset()
      guard let self, let view, self.page === view else { return }
      #if HANGAR_FIXTURE
        self.documentStarts += 1
      #endif
      if self.health != .loading { self.beginLoad() }
      self.interruptedDocument = false
      self.documentCommitted = true
    }
    view.loadingChanged = { [weak self, weak view] loading, back in
      if let self, let view, self.page === view {
        if loading != self.busy { self.busy = loading }
        self.updateHistory(back)
        if let url = self.pendingURL, view.navigate(url) { self.pendingURL = nil }
        if !self.pendingTeamsInvites.isEmpty {
          let invites = self.pendingTeamsInvites
          self.pendingTeamsInvites.removeAll()
          for raw in invites { self.openTeamsInvite(raw) }
        }
      }
    }
    view.documentResult = { [weak self, weak view] code, raw in
      guard let self, let view, self.page === view else { return }
      #if HANGAR_FIXTURE
        self.documentReplies += 1
        if Self.publicCheck, self.verification.record != nil,
           let url = URL(string: raw), url.host == "fictional-organization.okta.com" {
          self.verification.cancelLoopback = url.lastPathComponent == "loopback-cancel"
          if url.lastPathComponent == "loopback-reset", view.fastPassBlocked, view.resetFastPass() {
            self.verification.record?("reset")
          }
        }
      #endif
      if code > 0 && self.interruptedDocument { return }
      if code < 0 || code >= 400 {
        self.hiddenNotice = false
        self.errorText = nil
        if code < 0 {
          self.interruptedDocument = true
          // A new navigation can fail before OnLoadStart. The previous
          // page's commit does not belong to that request.
          let receiving = self.health == .loading || self.health == .slow
          self.documentCommitted = self.documentCommitted && receiving
            && !(-299 ... -200).contains(code) && code != -107
        }
        self.health = .failed(code)
      } else if (200..<300).contains(code), let host = URL(string: raw)?.host, !host.isEmpty {
        // Transient redirects and Chromium's own internal error documents are not successes.
        guard self.health != .refused, self.health != .unavailable else { return }
        self.health = ConnectionHealth.page(raw)
      } else { return }
      self.responseCode = code
      self.slowLoad?.cancel()
    }
    view.rendererStopped = { [weak self, weak view] in
      guard let self, let view, self.page === view || self.popouts.values.contains(view) else { return }
      self.hiddenNotice = false
      if self.page === view {
        self.slowLoad?.cancel()
        self.health = .unavailable
        self.responseCode = nil
        self.errorText = "The page stopped responding. Retry to reopen it with the same profile."
      } else {
        self.errorText = "A separate window stopped responding. Close that window and reopen it."
      }
    }
    view.loadFailed = { [weak self, weak view] message in
      guard let self, let view, self.page === view || self.popouts.values.contains(view) else { return }
      self.errorText = message
      self.hiddenNotice = false
      if self.page === view && !view.mainBrowserReady {
        self.health = .unavailable
        self.slowLoad?.cancel()
      }
    }
    return view
  }
  private func updateHistory(_ back: Bool) {
    if canGoBack != back { canGoBack = back }
  }
  func openTeamsInvite(_ raw: String) {
    guard let page, connection.catalogId == "teams", productLink(destination: raw) == .teamsCall else { return }
    if page.mainBrowserReady {
      if !page.openTeamsInvite(raw) { errorText = "The Teams call window could not open. Try the invite again." }
    } else if !pendingTeamsInvites.contains(raw) {
      pendingTeamsInvites.append(raw)
    }
  }
  static func confirmSignIn(for label: String) -> (String, NSWindow, @escaping (Bool) -> Void) -> Void {
    { host, window, reply in
      guard window.attachedSheet == nil else {
        reply(false)
        return
      }
      let alert = NSAlert()
      alert.messageText = "Continue sign-in at " + host + "?"
      alert.informativeText =
        label
        + " requested this sign-in provider."
      alert.addButton(withTitle: "Stay here")
      alert.addButton(withTitle: "Continue sign-in")
      alert.beginSheetModal(for: window) { answer in reply(answer == .alertSecondButtonReturn) }
    }
  }
  private func openExternal(_ raw: String) {
    if routeExternal?(raw) == true { return }
    openDefault(raw)
  }
  private func openDefault(_ raw: String) {
    #if HANGAR_FIXTURE
      // Opt-in anonymous page checks must not open a real browser account.
      if Self.publicCheck { return }
    #endif
    guard openLinkInBrowser(raw) else { return }
    externalOpens += 1
  }
  func openCallWindow() {
    if page?.openCallWindow() != true {
      errorText = "The call window could not open. Wait for the workspace to load and retry."
    }
  }
  func wake() {
    guard page == nil else { return }
    let view = makePage()
    page = view
    sleeping = false
    open(view)
  }
  private func open(_ view: HGChromiumView) {
    if view === page { beginLoad() }
    let address = entryURL(resumeURL.flatMap { serviceOrigin($0) ? $0 : nil } ?? connection.startUrl)
    guard
      routeNavigation(
        connection: connection, destination: address, subframe: false, userLink: false)
        == .inPane,
      view.openURL(address, storeID: connection.storeId)
    else {
      if view === page { health = .unavailable; slowLoad?.cancel() }
      errorText = "Chromium could not open this connection."
      return
    }
  }
  func update(_ next: BrowserConnection) {
    let previous = connection
    guard next != previous else { return }
    connection = next
    if next.muted != previous.muted { videoPlayback?.player.isMuted = next.muted }
    for view in [page].compactMap({ $0 }) + popouts.values {
      if view === page && next.zoom != previous.zoom { view.pageZoom = next.zoom }
      view.customJS = next.customJs
      view.customCSS = next.customCss
      view.playbackMuted = next.muted
      view.blocking = next.blockAds
      view.setAccessibilityLabel(next.name + ", " + next.accountLabel)
      view.confirmSignIn = Self.confirmSignIn(for: next.name + " · " + next.accountLabel)
      if let window = view.window, popouts[window] != nil { window.title = next.name + " · " + next.accountLabel }
    }
    objectWillChange.send()
  }
  private var lastRefresh = ContinuousClock.now - .seconds(4)
  var needsRefresh: Bool { ContinuousClock.now - lastRefresh >= .seconds(3) }
  func refreshPlayback() async {
    lastRefresh = .now
    for view in surfaces {
      view.enablesPush = webPush?.allowed(connection) == true
      view.pollDocuments()
    }
    for (view, row) in documents {
      inspectSubscription(view, row: row)
      if connection.catalogId == "x", view === page, row["main"] as? Bool == true,
        let state = row["state"] as? [String: Any], state["origin"] as? String == "https://x.com" {
        let status: ConnectionHealth? = state["xLogin"] as? Bool == true ? .signIn
          : state["xError"] as? Bool == true ? .siteError : nil
        if xStatus != status { xStatus = status }
      }
    }
    let current = videoPlayback != nil || surfaces.contains { $0.playing }
    if current != playing { playing = current }
  }
  private var canInspect: Bool {
    guard let page else { return false }
    return !busy && !hasCall && videoPlayback == nil && !page.downloading && !page.hasPopup && popouts.isEmpty
      && canUnload(playing: page.playing, capturing: page.capturing, childWindowOpen: false)
  }

  // Inspect all affected pages concurrently. Never close a subset while another
  // page is still being checked. The caller commits synchronously on the main actor.
  static func checkUnload(_ panes: [BrowserPane], forRetry: Bool = false) async throws {
    let blocked = LabError("Save drafts, finish capture, calls and downloads, and close child windows before continuing. Pages that cannot be checked stay awake.")
    var checks: [(BrowserPane, HGChromiumView, UInt)] = []
    for pane in panes {
      guard pane.popouts.isEmpty else { throw blocked }
      if pane.sleeping { continue }
      guard pane.canInspect, let page = pane.page else { throw blocked }
      let ticket = page.beginUnloadInspection()
      guard ticket != 0 else { throw blocked }
      checks.append((pane, page, ticket))
    }
    if checks.isEmpty { return }
    var interrupted = false
    let monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]) { event in
      interrupted = true
      return event
    }
    defer { if let monitor { NSEvent.removeMonitor(monitor) } }
    let deadline = ContinuousClock.now + .seconds(2)
    while !interrupted && ContinuousClock.now < deadline {
      try Task.checkCancellation()
      guard checks.allSatisfy({ $0.0.page === $0.1 && $0.0.canInspect }) else { throw blocked }
      let results = checks.map { pane, view, ticket in
        let interrupted = forRetry && pane.documentCommitted && (pane.responseCode ?? 0) < 0
        return view.unloadInspectionStatus(ticket, interruptedMain: interrupted)
      }
      guard !results.contains(-1) else { throw blocked }
      if results.allSatisfy({ $0 == 1 }) { return }
      try await Task.sleep(for: .milliseconds(12))
    }
    throw blocked
  }
  func sleep(ifStillEligible: () -> Bool = { true }) async throws {
    guard !sleeping else { return }
    #if HANGAR_FIXTURE
      sleepAttempts += 1
    #endif
    try await Self.checkUnload([self])
    guard ifStillEligible() else { throw LabError("This connection is in use again.") }
    dispose()
  }
  func dispose() {
    videoPlayback?.close()
    videoPlayback = nil
    playing = false
    for window in Array(popouts.keys) { window.close() }
    page?.closePage()
    page?.removeFromSuperview()
    page = nil
    sleeping = true
    slowLoad?.cancel()
    slowLoad = nil
    health = .sleeping
    responseCode = nil
    pendingURL = nil
    pendingTeamsInvites.removeAll()
    updateHistory(false)
    busy = false
    errorText = nil
  }
  func popOut() {
    let view = makePage()
    let window = NSWindow(
      contentRect: view.frame, styleMask: [.titled, .closable, .resizable, .miniaturizable],
      backing: .buffered, defer: false)
    window.title = connection.name + " · " + connection.accountLabel
    window.contentView = view
    window.delegate = self
    window.isReleasedWhenClosed = false
    _ = PopoutToolbar(window: window)
    popouts[window] = view
    window.center()
    window.makeKeyAndOrderFront(nil)
    open(view)
  }
  func popout(_ window: NSWindow?) -> HGChromiumView? { window.flatMap { popouts[$0] } }
  func windowShouldClose(_ sender: NSWindow) -> Bool {
    guard let view = popouts[sender],
      view.capturing || view.hasCallWindow || view.downloading || view.playing
    else { return true }
    let alert = NSAlert()
    alert.messageText = "Close this active window?"
    alert.informativeText = "Closing the window ends its call, playback and downloads."
    alert.addButton(withTitle: "Keep open")
    alert.addButton(withTitle: "Close")
    return alert.runModal() == .alertSecondButtonReturn
  }
  func windowWillClose(_ notification: Notification) {
    if let window = notification.object as? NSWindow {
      popouts.removeValue(forKey: window)?.closePage()
    }
  }
  func findText(_ text: String) { page?.findText(text) }
  func retry() {
    let status = pageStatus
    let home = status.message != nil || (errorText != nil && location.isEmpty)
    // A site error, an HTTP error or even an unfinished response can
    // contain an interactive editor. A request awaiting headers cannot.
    let checkDraft: Bool
    switch status {
    case .refused, .siteError: checkDraft = true
    case .failed: checkDraft = !needsRecoveryView
    case .slow: checkDraft = documentCommitted
    default: checkDraft = false
    }
    errorText = nil
    guard let current = page else { wake(); return }
    if health == .unavailable && !current.mainBrowserReady {
      // Retrying a failed main view must never end a call in another window.
      current.closePage()
      current.removeFromSuperview()
      page = nil
      wake()
    } else if checkDraft && (documentCommitted || !location.isEmpty) {
      Task {
        do {
          guard page === current, pageStatus == status else { return }
          if status == .slow && busy {
            // Finalize the current document without navigating away. Keep
            // the same complete-frame inspection that protects normal sleep.
            interruptedDocument = true
            current.stopLoading()
            let deadline = ContinuousClock.now + .seconds(1)
            while page === current && busy && ContinuousClock.now < deadline {
              try await Task.sleep(for: .milliseconds(15))
            }
            guard page === current, pageStatus == status else { return }
          }
          try await Self.checkUnload([self], forRetry: true)
          guard page === current, pageStatus == status else { return }
          beginLoad()
          navigate(connection.startUrl)
        } catch {
          if page === current, pageStatus == status { errorText = error.localizedDescription }
        }
      }
    } else if home {
      beginLoad()
      navigate(connection.startUrl)
    } else { current.reload() }
  }
}
struct WebSurface: NSViewRepresentable {
  let page: HGChromiumView
  func makeNSView(context: Context) -> HGChromiumView { page }
  func updateNSView(_ view: HGChromiumView, context: Context) {}
}
