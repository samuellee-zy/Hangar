import AppKit
// The same session registry backs the workspace window, its rail and local controls.
import SwiftUI
import UniformTypeIdentifiers
import WebKit

// Qualify the property-wrapper type for SDK-only builds without the Xcode SwiftUI macro plugin.
typealias ViewState<Value> = SwiftUI.State<Value>

@MainActor
final class Lab: ObservableObject {
  static weak var running: Lab?
  #if NATIVE_RELEASE
    let muse = MusePanel()
    func toggleMuse() {
      muse.toggle(in: profile.directory)
      if !muse.isOpen { focusPage() }
    }

  #endif
  let integration = MacIntegration()
  let sync = ConfigSync()
  let placement = WorkspacePlacement()
  let paneMotion = WorkspaceMotion()
  let lifecycle = WorkspaceLifecycle()
  let profile: Profile
  let connector = ConnectorProbe()
  private var control: ControlSocket?
  private let playback: String
  private var rules: BrowserRules?
  #if CEF_COMPARISON
    private let sleepingEndpoints = SleepingEndpoints()
    let webPush = WebPushCoordinator()
    private let ruleExtension = "txt"
    private let ruleType = UTType.plainText
  #else
    private let ruleExtension = "json"
    private let ruleType = UTType.json
  #endif
  private(set) var sessions: [String: BrowserPane] = [:]
  @Published private(set) var active: BrowserPane?
  @Published var problem: String?
  private var linkTimes: [Date] = []
  var keyboardMonitor: Any?
  let commands = NativeAction.available
  var reopenWorkspace: (() -> Void)?
  private var backgroundTicks: Task<Void, Never>?
  @Published var settingsSection = "Appearance"
  @Published var addConnection: ConnectionRequest? { willSet { rememberInitiator(newValue != nil) } }
  @Published var settingsOpen = false { willSet { rememberInitiator(newValue) } }
  @Published var chatsOpen = false { willSet { rememberInitiator(newValue) } }
  @Published var activityOpen = false { willSet { rememberInitiator(newValue) } }
  @Published var callServices: [String] = []
  private(set) var recent: [String] = []
  private weak var overlayInitiator: NSView?
  private var overlayService: String?
  private func rememberInitiator(_ opening: Bool) {
    guard opening, let view = NSApp.keyWindow?.firstResponder as? NSView else { return }
    overlayInitiator = view
    overlayService = profile.selected?.id
  }
  func restoreOverlayFocus() {
    defer {
      overlayInitiator = nil
      overlayService = nil
    }
    #if NATIVE_RELEASE
      if muse.wantsFocus { muse.focus(); return }
    #endif
    if overlayService == profile.selected?.id, let view = overlayInitiator,
      let window = view.window, window.isKeyWindow, window.attachedSheet == nil,
      window.makeFirstResponder(view)
    {
      return
    }
    focusPage()
  }
  private var switcherChoice: SwitcherTarget?
  func chooseInSwitcher(_ target: SwitcherTarget) {
    switcherChoice = target
    palette = false
  }

  func finishSwitcher() {
    let target = switcherChoice
    switcherChoice = nil
    let window = overlayInitiator?.window ?? active?.page?.window
    Task { @MainActor in
      await Task.yield()
      if let window, window.attachedSheet != nil {
        for await _ in NotificationCenter.default.notifications(named: NSWindow.didEndSheetNotification, object: window) { break }
      }
      guard let target else { restoreOverlayFocus(); return }
      overlayInitiator = nil
      overlayService = nil
      window?.makeKeyAndOrderFront(nil)
      switch target {
      case .connection(let workspace, let service):
        do {
          try selectService(service, newPane: false, workspace: workspace)
          focusPage()
        } catch { problem = error.localizedDescription }
      case .add(let query):
        addConnection = ConnectionRequest(query: query)
      case .command(let id):
        performAction(id)
        #if NATIVE_RELEASE
          if id == "toggle-muse" {
            await Task.yield()
            if muse.isOpen { muse.focus() } else { focusPage() }
          }
        #endif
      }
    }
  }
  private var started = false
  @Published var studies = false { willSet { rememberInitiator(newValue) } }
  @Published var connectorOpen = false { willSet { rememberInitiator(newValue) } }
  @Published var palette = false { willSet { rememberInitiator(newValue) } }
  @Published var splitTarget: SplitTarget? { willSet { rememberInitiator(newValue != nil) } }
  @Published var find = false
  @Published var ruleName = "Bundled probe rules"

  init() throws {
    profile = try Profile()
    connector.profileDirectory = profile.directory
    connector.isConfigured = { [weak profile] c in
      profile?.state.connections.contains {
        $0.id == c.id && $0.storeId == c.storeId && $0.catalogId == c.catalogId
      } == true
    }
    #if CEF_COMPARISON
      guard HGStartChromium(profile.directory.path) else {
        throw LabError("The Chromium framework could not start.")
      }
    #endif
    playback = try bundledText("playback", "js")
    Self.running = self
  }
  func start() async {
    guard !started else { return }
    started = true
    do {
      let override = profile.directory.appendingPathComponent("blocking." + ruleExtension)
      let customized = FileManager.default.fileExists(atPath: override.path)
      let text =
        try customized
        ? String(contentsOf: override, encoding: .utf8) : bundledText("blocking", ruleExtension)
      if customized { ruleName = "Imported rules" }
      #if CEF_COMPARISON
        let deferBundledRules = !customized && !profile.state.connections.contains(where: \.blockAds)
        rules = try await BrowserPane.compileRules(text, deferred: deferBundledRules)
        if text.prefix(2048).split(whereSeparator: \.isNewline).prefix(15).contains("! Title: EasyList") {
          ruleName = "EasyList"
        }
      #else
        rules = try await BrowserPane.compileRules(text)
      #endif
      if profile.state.panes.isEmpty, let first = profile.selected {
        try profile.apply(.select(service: first.id))
      }
      #if CEF_COMPARISON
        webPush.tick(self)
      #endif
      try activate()
      integration.update(self)
      lifecycle.start(self)
      sync.changed(self)
      installKeyboard()
      for link in linksFromArguments(arguments: Array(CommandLine.arguments.dropFirst())) {
        handleLink(link)
      }
      control = try ControlSocket(
        directory: profile.directory, state: { [weak self] in self?.controlState() ?? [:] },
        command: { [weak self] in try await self?.handleControl($0) })
      backgroundTicks = Task { [weak self] in
        while !Task.isCancelled {
          do { try await Task.sleep(for: .seconds(2)) } catch { return }
          guard let self else { return }
          await self.tick()
        }
      }
    } catch { problem = error.localizedDescription }
  }
  func command(_ command: WorkspaceCommand, forgetWebsite: Bool = false) {
    if case .edit(.removeService(let id)) = command {
      Task {
        do {
          let original = profile.core
          let pane = sessions[id]
          try await BrowserPane.checkUnload([pane].compactMap { $0 })
          guard original === profile.core, sessions[id] === pane else {
            throw LabError("The workspace changed. Try removing the connection again.")
          }
          var next = try original.applying(command: command)
          if forgetWebsite, let removed = profile.state.connections.first(where: { $0.id == id }),
            let store = UUID(uuidString: removed.storeId) {
            guard try !next.snapshot().connections.contains(where: { $0.storeId == removed.storeId }) else {
              throw LabError("Another connection still uses this login.")
            }
            if next.savedLogins().contains(where: { $0.storeId == removed.storeId }) {
              next = try next.applying(command: .forgetLogin(storeId: removed.storeId))
            }
            try profile.scheduleStoreReset([store], onlyIfUnused: true)
          }
          try apply(command, prepared: next)
        } catch { problem = error.localizedDescription }
      }
      return
    }
    do { try apply(command) } catch { problem = error.localizedDescription }
  }
  func apply(_ command: WorkspaceCommand, prepared: Workspace? = nil) throws {
    let before = profile.state
    try profile.apply(command, prepared: prepared)
    try profile.expireQuiet()
    if before.activeId != profile.state.activeId {
      placement.cancel()
      splitTarget = nil
    }
    if case .edit(.removeService(let id)) = command {
      lifecycle.forget(id)
      sessions.removeValue(forKey: id)?.dispose()
      connector.forget(id)
      if let removed = before.connections.first(where: { $0.id == id }),
        !profile.state.connections.contains(where: { connector.key($0) == connector.key(removed) }) {
        connector.releaseStore(removed)
      }
      if active?.connection.id == id { active = nil; connector.cancel(); connectorOpen = false }
      recent.removeAll { $0 == id }
    }
    switch command {
    case .arrange, .select: break
    default:
      integration.update(self)
      sync.changed(self)
    }
    if profile.state.panes.isEmpty, let first = profile.selected {
      try profile.apply(.select(service: first.id))
    }
    #if NATIVE_RELEASE
      if case .select = command, muse.wantsFocus { muse.wantsFocus = false; focusPage() }
    #endif
    for c in profile.state.connections { sessions[c.id]?.update(c) }
    try activate()
    paneMotion.update(from: before, to: profile.state, command: command, gutter: workspaceGutter)
    if before.focused != profile.state.focused
      || before.panes.map(\.serviceId) != profile.state.panes.map(\.serviceId),
      let c = profile.selected, let window = NSApp.keyWindow,
      let index = profile.state.panes.firstIndex(where: { $0.id == profile.state.focused })
    {
      NSAccessibility.post(
        element: window, notification: .announcementRequested,
        userInfo: [
          .announcement: "Pane " + String(index + 1) + " of " + String(profile.state.panes.count)
            + ", " + c.name + ", " + c.accountLabel,
          .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
    }
  }
  func prepareToQuit() {
    connector.stopHelpers()
    #if NATIVE_RELEASE
      muse.page?.closePage()
    #endif
    #if CEF_COMPARISON
      webPush.stop()
    #endif
    backgroundTicks?.cancel()
    backgroundTicks = nil
    control = nil
  }
  private func activate() throws {
    guard let c = profile.selected, rules != nil else {
      active = nil
      return
    }
    if active?.connection.id != c.id {
      connector.cancel()
      connectorOpen = false
      find = false
    }
    let previous = active?.connection.id
    let visible = profile.state.panes.map(\.serviceId)
    for id in visible {
      guard let connection = profile.state.connections.first(where: { $0.id == id }) else {
        continue
      }
      if sessions[id] == nil { try session(for: connection).wake() }
    }
    active = sessions[c.id]
    if previous != c.id {
      #if NATIVE_RELEASE
        muse.wantsFocus = false
      #endif
      active?.wake()
      recent.removeAll { $0 == c.id }
      recent.insert(c.id, at: 0)
      if active?.page?.window?.isKeyWindow == true {
        focusPage()
      } else {
        Task { @MainActor in
          await Task.yield()
          if self.active?.connection.id == c.id { self.focusPage() }
        }
      }
    }
  }
  #if CEF_COMPARISON
    var reservedDownloads = [UInt: URL]()
  #endif
  func session(for connection: BrowserConnection) throws -> BrowserPane {
    let id = connection.id
    if let existing = sessions[id] { return existing }
    guard let rules else { throw LabError("Browser filters are still loading.") }
    let pane = try BrowserPane(connection: connection, rules: rules, playback: playback)
    #if CEF_COMPARISON
      pane.webPush = webPush
      pane.receivedIcon = { [weak self] png in self?.profile.receiveIcon(png, for: connection) }
      pane.downloadDestination = { [weak self] id, name in self?.downloadPath(id, name: name) }
      pane.downloadEnded = { [weak self, weak pane] item in
        self?.finishedDownload(item, connection: pane?.connection ?? connection)
      }
      pane.acceptsPaneFocus = { [weak self] in
        guard let self else { return false }
        #if NATIVE_RELEASE
          if self.muse.wantsFocus { return false }
        #endif
        return self.profile.selected?.id == id && !self.settingsOpen && self.addConnection == nil && !self.chatsOpen
          && !self.palette && !self.activityOpen && !self.connectorOpen && self.splitTarget == nil
      }
      pane.receivedFocus = { [weak self] in
        guard let self, self.profile.state.panes.contains(where: { $0.serviceId == id }) else { return }
        #if NATIVE_RELEASE
          self.muse.wantsFocus = false
        #endif
        guard self.profile.selected?.id != id else { return }
        self.command(.select(service: id))
      }
      pane.routeProduct = { [weak self] product, raw, window in
        guard let self else { return false }
        if product == .teamsCall {
          DispatchQueue.main.async { self.openTeamsInvite(raw, from: connection, in: window) }
          return true
        }
        return false
      }
      pane.routeSibling = { [weak self, weak pane] product, raw, window in
        guard let self, let pane,
          self.profile.preference("behaviour", "routeLinks", fallback: false)
        else { return false }
        let source = pane.connection
        let members = Set(self.profile.state.rail.flatMap(\.services))
        guard members.contains(source.id) else { return false }
        let matches = self.profile.state.connections.filter {
          members.contains($0.id) && $0.catalogId == product && $0.accountProvider == source.accountProvider
            && routeNavigation(connection: $0, destination: raw, subframe: false, userLink: false) == .inPane
        }
        guard !matches.isEmpty else { return false }
        let shared = matches.filter { $0.storeId == source.storeId }
        let choices = shared.isEmpty ? matches : shared
        DispatchQueue.main.async {
          self.chooseLinkAccount(choices, raw: raw, window: window, provider: choices[0].name, action: "Open") { target in
            self.navigateSafely(raw, to: target)
          }
        }
        return true
      }
      pane.routeExternal = { [weak self] url in
        if url.lowercased().hasPrefix("mailto:"), let self,
          !self.profile.preference("behaviour", "mailtoServiceId", fallback: "").isEmpty
        {
          self.handleLink(url)
          return true
        }
        return false
      }
    #endif
    sessions[id] = pane
    return pane
  }
  func edit(_ change: WorkspaceEdit) { command(.edit(change: change)) }
  func arrange(_ action: PaneCommand) { command(.arrange(action: action)) }
  func chooseSplit(_ pane: Pane) {
    splitTarget = SplitTarget(workspace: profile.state.activeId, pane: pane)
  }
  func split() {
    let used = Set(profile.state.panes.map(\.serviceId))
    if used.count < 4,
      let id = profile.state.rail.flatMap(\.services).first(where: { !used.contains($0) })
    {
      arrange(.open(service: id, beside: nil, before: false))
    }
  }
  func moveFocused(_ delta: Int) {
    let panes = profile.state.panes
    guard let i = panes.firstIndex(where: { $0.id == profile.state.focused }) else { return }
    arrange(.move(pane: panes[i].id, toIndex: UInt32((i + delta + panes.count) % panes.count)))
  }
  func previousService() {
    if let id = recent.first(where: { id in
      id != profile.selected?.id && profile.state.workspaces.contains { $0.services.contains(id) }
    }) {
      openService(id)
    }
  }
  func returnToCall(_ id: String) {
    #if CEF_COMPARISON
      if sessions[id]?.returnToCall() == true { return }
    #endif
    openService(id)
  }
  func openService(_ id: String, newPane: Bool = false) {
    do { try selectService(id, newPane: newPane) } catch { problem = error.localizedDescription }
  }
  private func selectService(_ id: String, newPane: Bool, workspace: String? = nil) throws {
    let target = try workspace ?? profile.core.workspaceForService(service: id)
    let command: WorkspaceCommand = newPane
      ? .arrange(action: .open(service: id, beside: nil, before: false)) : .select(service: id)
    if target == profile.state.activeId {
      try apply(command)
    } else {
      let workspace = try profile.core.applying(command: .switch(workspace: target))
      try apply(command, prepared: workspace.applying(command: command))
    }
  }

  private func controlState() -> [String: Any] {
    let snapshot = profile.state
    let services = snapshot.connections.map { c -> [String: Any] in
      var value: [String: Any] = [
        "id": c.id, "name": c.name, "accountLabel": c.accountLabel, "catalogId": c.catalogId, "icon": c.icon,
        "color": c.color, "initials": c.initials,
        "sleeping": sessions[c.id]?.sleeping ?? true, "playbackMuted": c.muted,
        "playing": sessions[c.id]?.playing ?? false,
        "unread": connector.counts[c.id] ?? 0,
        "muted": c.notificationLevel == "muted"
          && (c.mutedUntil.map { Double($0) > Date().timeIntervalSince1970 * 1000 } ?? true),
        "mutedUntil": c.mutedUntil as Any? ?? NSNull(),
      ]
      #if CEF_COMPARISON
        if let pane = sessions[c.id] {
          value["pageState"] = pane.pageStatus.name
          value["responseCode"] = pane.responseCode
          #if HANGAR_FIXTURE
            value["host"] = pane.location
            value["refusedHost"] = pane.lastRefusedHost
            value["commits"] = pane.documentStarts
            value["replies"] = pane.documentReplies
            value["sleepAttempts"] = pane.sleepAttempts
            value["loading"] = pane.busy
            value["publicPage"] = pane.anonymousPageIndicator
            value["verification"] = pane.verificationEvents
            value["oktaSignIn"] = pane.verifyingWithOkta
            value["fastPassBlocked"] = pane.fastPassBlocked
          #endif
          if let meeting = pane.meeting { value["meeting"] = meeting }
          if !pane.conversations.isEmpty { value["conversations"] = pane.conversations }
        }
      #endif
      #if !NATIVE_RELEASE
        value["navigation"] = sessions[c.id]?.hitSummary ?? [:]
      #endif
      return value
    }
    return [
      "dnd": profile.quiet,
      "dndUntil": (profile.quiet ? snapshot.dndUntil : nil) as Any? ?? NSNull(),
      "unreadTotal": connector.counts.values.reduce(0, +),
      "window": NSApp.windows.contains(where: { $0.isVisible }),
      "activeWorkspaceId": snapshot.activeId,
      "workspaces": snapshot.workspaces.map { ["id": $0.id, "name": $0.name] },
      "focusedServiceId": profile.selected?.id as Any? ?? NSNull(), "services": services,
    ]
  }
  func handleLink(_ raw: String) {
    #if CEF_COMPARISON
      if raw.lowercased().hasPrefix("mailto:"), raw.utf8.count < 32768 {
        let mail = profile.preference("behaviour", "mailtoServiceId", fallback: "")
        let supported = ["gmail", "outlook", "yahoomail"]
        let options = profile.state.connections.filter { supported.contains($0.catalogId) }
        guard !options.isEmpty else { problem = "Add a mail connection in Settings to compose a message."; return }
        let preferred = options.filter { $0.id == mail }
        showWindow()
        chooseLinkAccount(preferred.isEmpty ? options : preferred, raw: raw, window: active?.page?.window ?? NSApp.keyWindow,
          provider: "mail", action: "Compose") { [self] c in
        var parts = URLComponents(
          string: c.catalogId == "gmail"
            ? "https://mail.google.com/mail/"
            : c.catalogId == "outlook"
              ? "https://outlook.office.com/mail/deeplink/compose"
              : "https://compose.mail.yahoo.com/")!
        if c.catalogId == "gmail" {
          parts.queryItems = [
            .init(name: "extsrc", value: "mailto"), .init(name: "url", value: raw),
          ]
        } else if let source = URLComponents(string: raw) {
          parts.queryItems =
            [.init(name: "to", value: source.path)]
            + (source.queryItems ?? []).filter {
              ["cc", "bcc", "subject", "body"].contains($0.name.lowercased())
            }
        }
        if let url = parts.url { navigateSafely(url.absoluteString, to: c) }
        }
        showWindow()
        return
      }
    #endif
    linkTimes.removeAll { Date().timeIntervalSince($0) > 10 }
    guard linkTimes.count < 10 else { return }
    linkTimes.append(Date())
    let cal = Calendar.current
    let day = cal.startOfDay(for: Date())
    guard let next = cal.date(byAdding: .day, value: 1, to: day),
      let morning = cal.date(bySettingHour: 9, minute: 0, second: 0, of: next)
    else { return }
    let action: LinkIntent
    do {
      action = try profile.core.resolveLink(
        link: raw, now: epochMs, tomorrow: Int64(morning.timeIntervalSince1970 * 1000))
    } catch {
      problem = "Couldn’t open that Hangar link. Choose a connection with ⌘K or use its unique ID."
      return
    }
    switch action {
    case .show: showWindow()
    case .open(let id, let new):
      openService(id, newPane: new)
      showWindow()
    case .switch(let id):
      command(.switch(workspace: id))
      showWindow()
    case .quiet(let enabled, let until): edit(.setQuiet(enabled: enabled, untilMs: until))
    case .mute(let id, let until):
      edit(.setNotifications(service: id, level: "muted", untilMs: until))
    case .unmute(let id):
      if let c = profile.state.connections.first(where: { $0.id == id }),
        c.notificationLevel == "muted"
      {
        edit(.setNotifications(service: id, level: c.mutedFrom, untilMs: nil))
      }
    case .read(let id):
      if let id { connector.markViewed(id) } else { performAction("mark-all-read") }
    }
  }
  func showWindow() {
    #if HANGAR_FIXTURE
      if ProcessInfo.processInfo.environment["HANGAR_BACKGROUND_FIXTURE"] == "1" { return }
    #endif
    NSApp.activate(ignoringOtherApps: true)
    if let window = NSApp.windows.first(where: {
      $0.identifier?.rawValue == "workspace" || $0.title == labName
    }) {
      if !window.isKeyWindow { window.makeKeyAndOrderFront(nil) }
    } else {
      reopenWorkspace?()
    }
  }
  private func handleControl(_ payload: [String: Any]) async throws {
    let id = payload["serviceId"] as? String
    let shows = [
      "set-workspace", "focus-next-unread", "focus-previous-service", "open-palette",
      "open-activity",
    ].contains(payload["type"] as? String ?? "")
    switch payload["type"] as? String {
    case "show-window": showWindow()
    case "set-dnd":
      guard let enabled = payload["on"] as? Bool,
        payload["until"] is NSNull || payload["until"] is Int64
      else { throw LabError("Invalid Do Not Disturb command.") }
      try apply(.edit(change: .setQuiet(enabled: enabled, untilMs: payload["until"] as? Int64)))
    case "mute-service":
      guard let id, profile.state.connections.contains(where: { $0.id == id }),
        payload["until"] is NSNull || payload["until"] is Int64
      else { throw LabError("Invalid mute command.") }
      try apply(
        .edit(
          change: .setNotifications(
            service: id, level: "muted", untilMs: payload["until"] as? Int64)))
    case "sleep-service":
      guard let id, let pane = sessions[id] else { throw LabError("Connection is asleep.") }
      try await pane.sleep()
    case "focus-next-unread": performAction("next-unread")
    case "set-workspace":
      guard let id = payload["workspaceId"] as? String,
        profile.state.workspaces.contains(where: { $0.id == id })
      else { throw LabError("Unknown workspace.") }
      try apply(.switch(workspace: id))
    case "focus-service", "open-in-new-pane":
      guard let id else {
        throw LabError("Unknown connection in this workspace.")
      }
      try selectService(id, newPane: payload["type"] as? String == "open-in-new-pane")
      showWindow()
    case "split": split()
    case "toggle-maximise-pane": try apply(.arrange(action: .maximise))
    case "reopen-pane": try apply(.arrange(action: .reopen))
    case "cycle-pane":
      guard let delta = payload["delta"] as? Int32, [-1, 1].contains(delta) else {
        throw LabError("Invalid pane direction.")
      }
      try apply(.arrange(action: .cycle(delta: delta)))
    case "focus-previous-service": previousService()
    case "open-activity": activityOpen = true
    case "mark-all-read": for id in Array(connector.counts.keys) { connector.markViewed(id) }
    case "mark-read":
      guard let id, profile.state.connections.contains(where: { $0.id == id }) else {
        throw LabError("Unknown connection.")
      }
      connector.markViewed(id)
    case "open-palette": palette = true
    #if CEF_COMPARISON
      case "meeting-control":
        guard let id, let control = payload["control"] as? String,
          ["mute", "video", "share", "hand", "leave"].contains(control),
          payload["want"] is NSNull || payload["want"] is Bool,
          sessions[id]?.meetingControl(control, want: payload["want"] as? Bool) == true
        else { throw LabError("Open the provider’s call controls for this action.") }
      case "open-conversation":
        guard let id, let destination = payload["conversationId"] as? String,
          sessions[id]?.openConversation(destination) == true
        else { throw LabError("Conversation unavailable in this provider pane.") }
        try selectService(id, newPane: false)
        showWindow()
      case "open-call-window":
        guard let active, active.connection.id == id, !active.sleeping,
          active.connection.mediaAllowed
        else {
          throw LabError("Select the connection before opening its call window.")
        }
        active.openCallWindow()
    #endif
    case "reload-service":
      guard let id, let page = sessions[id]?.page else {
        throw LabError("This connection is asleep.")
      }
      page.reload()
    default: throw LabError("Unsupported control command.")
    }
    if shows { showWindow() }
  }

  func applySynced(_ data: String) async throws {
    try await replaceWorkspace(profile.core.mergeSynced(data: data))
  }

  func replaceWorkspace(_ candidate: Workspace, imported: [String: String]? = nil) async throws {
    let original = profile.core
    let next = try candidate.snapshot()
    let byID = Dictionary(uniqueKeysWithValues: next.connections.map { ($0.id, $0) })
    let replaced = profile.state.connections.filter { c in
      guard let new = byID[c.id] else { return true }
      return c.storeId != new.storeId || c.catalogId != new.catalogId
        || c.startUrl != new.startUrl || c.accountProvider != new.accountProvider
    }
    let affected = replaced.compactMap { sessions[$0.id] }
    let awake = affected.filter { !$0.sleeping }
    try await BrowserPane.checkUnload(affected)
    // No suspension between the last check, the atomic file write and disposal.
    guard profile.core === original,
      replaced.compactMap({ sessions[$0.id] }).filter({ !$0.sleeping }) == awake
    else { throw LabError("The workspace changed during inspection. Try again.") }
    try profile.install(candidate, imported: imported)
    try profile.expireQuiet()
    placement.cancel()
    splitTarget = nil
    for c in replaced {
      lifecycle.forget(c.id)
      sessions.removeValue(forKey: c.id)?.dispose()
      connector.forget(c.id)
      recent.removeAll { $0 == c.id }
      if active?.connection.id == c.id { active = nil; connector.cancel(); connectorOpen = false }
      if !next.connections.contains(where: { connector.key($0) == connector.key(c) }) {
        connector.releaseStore(c)
      }
    }
    for c in next.connections { sessions[c.id]?.update(c) }
    if profile.state.panes.isEmpty, let first = profile.selected {
      try profile.apply(.select(service: first.id))
    }
    try activate()
    integration.update(self)
  }

  func importWorkspace() {
    let panel = NSOpenPanel()
    panel.title = "Import a Hangar workspace"
    panel.allowedContentTypes = [.json]
    guard panel.runModal() == .OK, let file = panel.url else { return }
    Task {
      do {
        let original = profile.core
        guard let (next, icons) = try profile.prepareImport(from: file) else { return }
        guard original === profile.core else { throw LabError("Workspace changed. Try the import again.") }
        try await replaceWorkspace(next, imported: icons)
        sync.changed(self)
      } catch { problem = error.localizedDescription }
    }
  }
  func importRules() {
    let panel = NSOpenPanel()
    panel.title =
      ruleExtension == "json"
      ? "Choose WebKit content blocker JSON" : "Choose an Adblock Plus filter list"
    panel.allowedContentTypes = [ruleType]
    guard panel.runModal() == .OK, let file = panel.url else { return }
    Task {
      do {
        let text = try String(contentsOf: file, encoding: .utf8)
        let compiled = try await BrowserPane.compileRules(text)
        try Data(text.utf8).write(
          to: profile.directory.appendingPathComponent("blocking." + ruleExtension),
          options: .atomic)
        rules = compiled
        for session in sessions.values { session.replaceRules(compiled) }
        ruleName = "Imported rules"
      } catch { problem = error.localizedDescription }
    }
  }
  func focusPage() {
    guard addConnection == nil, !chatsOpen, !settingsOpen, !activityOpen, !studies, !palette, !connectorOpen, splitTarget == nil,
      active?.page?.window?.isKeyWindow == true, active?.page?.window?.attachedSheet == nil
    else { return }
    #if NATIVE_RELEASE
      muse.wantsFocus = false
    #endif
    #if CEF_COMPARISON
      active?.page?.focusBrowser()
    #else
      if let page = active?.page { page.window?.makeFirstResponder(page) }
    #endif
  }
  func sleepActive() {
    guard let active else { return }
    Task {
      do { try await active.sleep() } catch { problem = error.localizedDescription }
    }
  }
  func notificationDecision(_ id: String, visible: Bool = false) -> NotificationDecision? {
    let time = Calendar.current.dateComponents([.hour, .minute], from: Date())
    let minute = Int32((time.hour ?? 0) * 60 + (time.minute ?? 0))
    return try? profile.core.notificationPolicy(
      service: id, nowMs: epochMs, localMinute: minute, visible: visible)
  }
  func tick() async {
    do { try profile.expireQuiet() } catch { problem = error.localizedDescription }
    #if CEF_COMPARISON
      webPush.tick(self)
    #endif
    await lifecycle.sweep()
    for session in Array(sessions.values) where !session.sleeping {
      let foreground = profile.state.panes.contains { $0.serviceId == session.connection.id }
      #if CEF_COMPARISON
        // Dormant pages without push, calls or media can skip alternate polls.
        if !foreground && !session.playing && !session.hasCall && !webPush.allowed(session.connection)
          && !session.needsRefresh { continue }
      #endif
      await session.refreshPlayback()
      #if CEF_COMPARISON
        if let count = session.unreadCount {
          let c = session.connection
          let visible =
            profile.state.panes.contains(where: {
              $0.serviceId == c.id && (!profile.state.maximised || $0.id == profile.state.focused)
            }) && session.page?.window?.occlusionState.contains(.visible) == true
          if let policy = notificationDecision(c.id, visible: visible) {
            connector.providerActivity(
              count, connection: c, policy: policy,
              sound: profile.preference("notifications", "sound", fallback: true))
          }
        }
      #endif
    }
    #if CEF_COMPARISON
      sleepingEndpoints.tick(self)
      let calls = sessions.values.filter { $0.hasCall }.map { $0.connection.id }.sorted()
      if callServices != calls { callServices = calls }
    #endif
    NSApp.dockTile.badgeLabel =
      connector.counts.values.reduce(0, +) > 0 ? String(connector.counts.values.reduce(0, +)) : nil
    control?.publish()
    if let active, !active.sleeping, active.page?.window?.occlusionState.contains(.visible) == true
    {
      connector.markViewed(active.connection.id)
    }
    await connector.pollSleeping(sessions: sessions) { [weak self] pane in
      let c = pane.connection
      guard let self, self.sessions[c.id] === pane, self.connector.isConfigured(c) else {
        return nil
      }
      return self.notificationDecision(c.id)
    }
  }
}

struct LabView: View {
  @Environment(\.openWindow) private var openWindow
  @ObservedObject var lab: Lab
  @ObservedObject var profile: Profile
  @ObservedObject var connector: ConnectorProbe
  @ObservedObject private var placement: WorkspacePlacement
  init(lab: Lab, profile: Profile) {
    self.lab = lab
    self.profile = profile
    self.connector = lab.connector
    self.placement = lab.placement
  }
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @ViewState private var study = LayoutStudy.laptop
  private var railEdge: Edge {
    switch profile.state.railPosition {
    case "right": .trailing
    case "top": .top
    case "bottom": .bottom
    default: .leading
    }
  }
  private var horizontal: Bool { railEdge == .top || railEdge == .bottom }
  private var singlePane: Bool { profile.state.panes.count == 1 || profile.state.maximised }

  private var compactDensity: Bool {
    profile.preference("appearance", "density", fallback: "comfortable") == "compact"
  }
  private var showRailLabels: Bool {
    profile.preference("appearance", "showLabels", fallback: false)
  }
  private var railSelection: String? {
    guard let id = profile.selected?.id else { return nil }
    return profile.state.rail.first { $0.collapsed && $0.services.contains(id) }?.id ?? id
  }

  private func folderButton(_ item: RailGroup, name: String, selection: String?, dense: Bool) -> some View {
    Button {
      lab.command(.toggleFolder(folder: item.id))
    } label: {
      let total = item.services.reduce(0) { $0 + (connector.counts[$1] ?? 0) }
      HStack(spacing: 6) {
        Image(systemName: item.collapsed ? "folder" : "folder.fill")
          .railIconAnchor(selected: selection == item.id)
        if !profile.state.compact { Text(name).lineLimit(1) }
      }
      .overlay(alignment: .topTrailing) {
        if total > 0 {
          Text(total > 99 ? "99+" : String(total)).font(.system(size: 8, weight: .bold))
            .padding(.horizontal, 2).background(WorkspaceStyle.panel, in: Capsule())
            .fixedSize().offset(x: 6, y: -5)
        }
      }
      .padding(.horizontal, 6)
      .frame(width: horizontal ? (profile.state.compact ? 36 : 110) : nil,
             height: horizontal ? 34 : (dense ? 34 : 40))
      .frame(maxWidth: horizontal ? nil : .infinity, alignment: profile.state.compact ? .center : .leading)
      .contentShape(Rectangle())
      .accessibilityLabel(name)
      .accessibilityValue((item.collapsed ? "Collapsed" : "Expanded") + (total > 0 ? ", \(total) unread" : ""))
    }.buttonStyle(.plain).help(name)
      .accessibilityAddTraits(selection == item.id ? .isSelected : [])
      .railAnchor(item.id, selected: selection)
      .modifier(
        RailPlacement(lab: lab, placement: placement, id: item.id, horizontal: horizontal) {
          lab.command(.toggleFolder(folder: item.id))
        })
  }

  private enum SidebarRow: Identifiable {
    case folder(RailGroup, String)
    case service(BrowserConnection, RailIdentity?)

    var id: String {
      switch self {
      case .folder(let group, _): group.id
      case .service(let connection, _): connection.id
      }
    }
  }

  // Resolve membership before building the views. A dictionary captured in
  // a nested ForEach can trigger a whole-workspace comparison in each row.
  private var sidebarRows: [SidebarRow] {
    let state = profile.state
    let byID = Dictionary(uniqueKeysWithValues: state.connections.map { ($0.id, $0) })
    let marks = state.railIdentities
    var rows: [SidebarRow] = []
    for group in state.rail {
      if let name = group.name { rows.append(.folder(group, name)) }
      if group.collapsed { continue }
      for id in group.services {
        if let connection = byID[id] { rows.append(.service(connection, marks[id])) }
      }
    }
    return rows
  }

  @ViewBuilder private var railItems: some View {
    let folders = profile.state.rail.filter { $0.name != nil }
    let destinations = profile.state.workspaces.filter { $0.id != profile.state.activeId }
    let selection = railSelection
    let labels = showRailLabels
    let dense = compactDensity
    let compact = profile.state.compact
    ForEach(sidebarRows) { row in
      switch row {
      case .folder(let group, let name):
        folderButton(group, name: name, selection: selection, dense: dense)
      case .service(let c, let mark):
        WorkspaceRailButton(lab: lab, c: c, accountMark: mark, image: profile.icon(for: c),
          count: connector.counts[c.id] ?? 0, playing: lab.sessions[c.id]?.playing == true, selected: selection == c.id,
          compact: compact, horizontal: horizontal, showRailLabels: labels, compactDensity: dense,
          folders: folders, destinations: destinations)
      }
    }
  }

  private var rail: some View {
    let layout = horizontal ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
    return layout {
      WorkspaceRailItems(horizontal: horizontal, edge: railEdge, selected: railSelection, compact: profile.state.compact,
        caption: horizontal && profile.state.compact ? profile.selected?.paneLabel : nil,
        color: WorkspaceStyle.selection) { railItems }
        .background(PlacementSurface(lab: lab, anchor: .rail))
      Divider()
      Button { lab.performAction("add-connection") } label: {
        if profile.state.compact || horizontal {
          Image(systemName: "plus").frame(width: 36, height: 34).contentShape(Rectangle())
        } else {
          Label("Add connection", systemImage: "plus").font(.callout)
            .padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
            .contentShape(Rectangle())
        }
      }.buttonStyle(.plain).foregroundStyle(WorkspaceStyle.detail)
        .help("Add connection").accessibilityLabel("Add connection")
        .accessibilityIdentifier("sidebar-add-connection")
    }
    .background(WorkspaceStyle.surface)
    .onChange(of: profile.state.activeId) { placement.cancel() }
  }

  @ViewBuilder private var browser: some View {
    if lab.active != nil {
      #if NATIVE_RELEASE
        WorkspaceGrid(lab: lab, profile: profile)
      #else
        if let active = lab.active {
          PaneView(lab: lab, pane: active).id(active.connection.id)
        }
      #endif
    } else if profile.selected == nil {
      ContentUnavailableView {
        Label("Add your first connection", systemImage: "square.on.square")
      } description: {
        Text("Find an app or paste a website. Choose a saved login or sign in with a new profile.")
      } actions: {
        Button("Add connection…") { lab.performAction("add-connection") }
          .buttonStyle(.borderedProminent).controlSize(.large)
          .accessibilityIdentifier("first-connection")
      }
    } else {
      ProgressView("Opening connection")
    }
  }

  var body: some View {
    let railSize = max(56, min(120, profile.preference("appearance", "railSize", fallback: 72.0)))
    let workspace = WorkspaceSidebarLayout(
      edge: railEdge, compact: profile.state.compact,
      expandedExtent: horizontal ? max(48, railSize * 0.7) : 118 + railSize,
      reduceMotion: reduceMotion,
      page: { browser }, sidebar: { rail })
    Group {
      #if NATIVE_RELEASE
        let sideWidth = horizontal ? 0 : profile.state.compact ? 52 : 118 + railSize
        MuseWorkspace(muse: lab.muse, minimumWorkWidth: sideWidth + (singlePane ? 400 : 560)) { workspace }
      #else
        workspace
      #endif
    }
    .frame(minWidth: 410, minHeight: 350)
    .background(WorkspaceStyle.surface)
    .tint(WorkspaceStyle.selection)
    .toolbarBackground(WorkspaceStyle.surface, for: .windowToolbar)
    .toolbarBackgroundVisibility(.visible, for: .windowToolbar)
    .preferredColorScheme(profile.workspaceColorScheme)
    .onOpenURL { lab.handleLink($0.absoluteString) }
    .toolbar {
      ToolbarItem(placement: .navigation) {
        let title = profile.state.compact ? "Expand sidebar" : "Minimise sidebar"
        Button {
          lab.edit(
            .setPreference(
              section: "appearance", key: "compactRail",
              valueJson: profile.state.compact ? "false" : "true"))
        } label: {
          Label(
            title,
            systemImage: horizontal
              ? "rectangle.split.1x2"
              : profile.state.railPosition == "right" ? "sidebar.right" : "sidebar.left")
        }.labelStyle(.iconOnly).help(title).accessibilityLabel(title)
          .accessibilityValue(profile.state.compact ? "Minimised" : "Expanded")
          .accessibilityIdentifier("toggle-sidebar")
      }.sharedBackgroundVisibility(.hidden)
      if profile.state.workspaces.count > 1 {
        ToolbarItem(placement: .navigation) {
          Menu {
            Picker("Workspace", selection: Binding(
              get: { profile.state.activeId }, set: { lab.command(.switch(workspace: $0)) })
            ) {
              ForEach(profile.state.workspaces, id: \.id) { Text($0.name).tag($0.id) }
            }.pickerStyle(.inline)
          } label: {
            HStack(spacing: 4) {
              Text(profile.state.workspaces.first { $0.id == profile.state.activeId }?.name ?? "Workspace")
                .lineLimit(1).truncationMode(.tail)
              Image(systemName: "chevron.down").imageScale(.small)
            }.font(.callout).foregroundStyle(.secondary)
          }.menuStyle(.borderlessButton).menuIndicator(.hidden)
            .help("Switch workspace").accessibilityLabel("Switch workspace")
        }.sharedBackgroundVisibility(.hidden)
      }
      ToolbarItemGroup {
        #if NATIVE_RELEASE
          if profile.state.maximised {
            Button("Show All Panes") { lab.arrange(.maximise) }
              .accessibilityIdentifier("show-all-panes")
          }
          if profile.state.canRestoreLayout {
            Button("Restore Previous Layout") { lab.arrange(.reopen) }
              .accessibilityIdentifier("restore-layout")
          }
        #endif
        if singlePane && !profile.state.paneHeaders, let pane = lab.active {
          if profile.state.compact && !horizontal {
            ConnectionTitle(connection: pane.connection).help(pane.connection.paneLabel)
          }
          PageBackButton(pane: pane)
          PageActionsMenu(lab: lab, pane: pane)
        }
      }.sharedBackgroundVisibility(.hidden)
      ToolbarItemGroup {
        Button {
          lab.palette = true
        } label: {
          Label("Switch connection", systemImage: "magnifyingglass")
        }.help("Switch connection")
        #if NATIVE_RELEASE
          Button { lab.chatsOpen = true } label: {
            Label("Chats", systemImage: "bubble.left.and.bubble.right")
          }.help("Chats")
          Button { lab.settingsOpen = true } label: {
            Label("Settings", systemImage: "gearshape")
          }.help("Settings")
        #endif
      }.sharedBackgroundVisibility(.hidden)
      #if NATIVE_RELEASE
        ToolbarItem {
          ForEach(lab.callServices, id: \.self) { id in
            if let c = profile.state.connections.first(where: { $0.id == id }) {
              Button {
                lab.returnToCall(id)
              } label: {
                Label(
                  "Return to call · " + c.name + " · " + c.accountLabel, systemImage: "phone.fill")
              }
              if let pane = lab.sessions[id],
                let controls = pane.meeting?["controls"] as? [String: Any]
              {
                Menu("Call controls") {
                  CallActions(lab: lab, pane: pane, controls: controls)
                  Button("Open provider controls") { lab.returnToCall(id) }
                }
              }
            }
          }
        }.sharedBackgroundVisibility(.hidden)
        ToolbarSpacer(.flexible)
        ToolbarItem {
          MuseToolbarButton(muse: lab.muse, toggle: lab.toggleMuse)
        }.sharedBackgroundVisibility(.hidden)
      #else
        ToolbarItem {
          Menu {
            Button("Import workspace copy…", action: lab.importWorkspace)
            Button("Import blocking rules…", action: lab.importRules)
            Button("Connector sign-in…") { lab.connectorOpen = true }
              .disabled(!["gmail", "slack"].contains(lab.active?.connection.catalogId ?? ""))
            Button("Annotated layouts…") { lab.studies = true }
          } label: {
            Label("Lab tools", systemImage: "wrench.and.screwdriver")
          }
        }.sharedBackgroundVisibility(.hidden)
      #endif
    }
    .sheet(item: $lab.splitTarget, onDismiss: lab.restoreOverlayFocus) { target in
      SplitPicker(lab: lab, profile: profile, target: target)
    }
    .sheet(isPresented: $lab.chatsOpen, onDismiss: lab.restoreOverlayFocus) {
      ChatsView(lab: lab, profile: profile)
    }
    .sheet(item: $lab.addConnection, onDismiss: lab.restoreOverlayFocus) { request in
      AddConnectionForm(lab: lab, profile: profile, request: request)
    }
    .sheet(isPresented: $lab.settingsOpen, onDismiss: lab.restoreOverlayFocus) {
      WorkspaceSettings(lab: lab, profile: profile)
    }
    .sheet(isPresented: $lab.activityOpen, onDismiss: lab.restoreOverlayFocus) {
      ActivityView(lab: lab, connector: lab.connector)
    }
    .sheet(isPresented: $lab.studies, onDismiss: lab.restoreOverlayFocus) {
      VStack {
        HStack {
          Picker("Layout", selection: $study) {
            ForEach(LayoutStudy.allCases) { Text($0.rawValue).tag($0) }
          }
          Button("Done") { lab.studies = false }.keyboardShortcut(.cancelAction)
        }.padding()
        ScrollView([.horizontal, .vertical]) { LayoutStudyView(study: study) }
      }.frame(width: 860, height: 590)
    }
    .sheet(
      isPresented: $lab.connectorOpen,
      onDismiss: {
        lab.connector.cancel()
        lab.focusPage()
      }
    ) {
      if let c = lab.active?.connection { ConnectorView(probe: lab.connector, connection: c) }
    }
    .sheet(isPresented: $lab.palette, onDismiss: lab.finishSwitcher) {
      ConnectionSwitcher(lab: lab, profile: profile)
    }
    .alert(
      labName,
      isPresented: Binding(get: { lab.problem != nil }, set: { if !$0 { lab.problem = nil } })
    ) {
      Button("OK") { lab.problem = nil }
    } message: {
      Text(lab.problem ?? "")
    }
    .task {
      lab.reopenWorkspace = { openWindow(id: "workspace") }
      await lab.start()
    }
  }
}

private struct PageBackButton: View {
  @ObservedObject var pane: BrowserPane
  var body: some View {
    Button { pane.page?.goBack() } label: {
      Image(systemName: "chevron.left").frame(minWidth: 24, minHeight: 26).contentShape(Rectangle())
    }
    .disabled(!pane.canGoBack)
    .help("Back · " + pane.connection.paneLabel)
    .accessibilityLabel("Back, " + pane.connection.paneLabel)
    .accessibilityIdentifier("back-" + pane.connection.id)
  }
}

private struct PageActionsMenu: View {
  @ObservedObject var lab: Lab
  @ObservedObject var pane: BrowserPane
  var compactActions = false
  private var target: Pane? { lab.profile.state.panes.first { $0.serviceId == pane.connection.id } }
  var body: some View {
    Menu {
      Text(pane.connection.name + " · " + pane.connection.accountLabel)
      if !pane.location.isEmpty { Text(pane.location) }
      Divider()
      #if NATIVE_RELEASE
        if let target {
          Button {
            lab.chooseSplit(target)
          } label: {
            Label(NativeAction.splitTitle, systemImage: "rectangle.split.2x1")
          }
          .accessibilityHint("Choose a connection to view alongside " + pane.connection.paneLabel)
          if lab.profile.state.panes.count > 1 {
            if compactActions {
              Button(lab.profile.state.maximised ? "Show All Panes" : "Maximise Pane") {
                lab.arrange(.maximisePane(pane: target.id))
              }.accessibilityLabel((lab.profile.state.maximised ? "Show all panes, " : "Maximise ") + pane.connection.paneLabel)
            }
            Button("Keep Only This Pane") { lab.arrange(.keepOnly(pane: target.id)) }
              .accessibilityLabel("Keep only " + pane.connection.paneLabel)
          }
          Divider()
        }
      #endif
      Button("Back") { pane.page?.goBack() }.disabled(!pane.canGoBack)
      Button("Forward") { pane.page?.goForward() }
      Button("Reload") { pane.page?.reload() }
      #if CEF_COMPARISON
        if pane.verifyingWithOkta {
          Button("Open Okta Verify") { pane.startOktaVerify() }
          Button("Reset FastPass permission") { pane.resetFastPass() }
        }
        Button("Open Website in Browser") { pane.openWebsite() }
          .help("Open the website in your default browser with its own login")
        Button("Print…") { pane.page?.printPage() }
      #endif
      Button("Find on page") {
        lab.command(.select(service: pane.connection.id))
        lab.find.toggle()
      }
      Button("Zoom in") {
        lab.command(
          .setZoom(service: pane.connection.id, zoom: min(5, pane.connection.zoom + 0.1)))
      }
      Button("Zoom out") {
        lab.command(
          .setZoom(service: pane.connection.id, zoom: max(0.25, pane.connection.zoom - 0.1)))
      }
      Divider()
      Button(pane.connection.muted ? "Unmute playback" : "Mute playback") {
        lab.command(.setMute(service: pane.connection.id, muted: !pane.connection.muted))
      }
      Toggle(
        "Block ads for this account",
        isOn: Binding(
          get: { pane.connection.blockAds },
          set: { lab.command(.setBlocking(account: pane.connection.accountId, enabled: $0)) }))
      Text(lab.ruleName)
      Button("Open pop-out") { pane.popOut() }.disabled(pane.sleeping)
      #if CEF_COMPARISON
        if let controls = pane.meeting?["controls"] as? [String: Any] {
          CallActions(lab: lab, pane: pane, controls: controls)
        }
        if pane.connection.mediaAllowed {
          Button("Open call window") { pane.openCallWindow() }.disabled(pane.sleeping)
        }
      #endif
      Button("Put connection to sleep") {
        Task {
          do { try await pane.sleep() } catch { lab.problem = error.localizedDescription }
        }
      }.disabled(pane.sleeping)
    } label: {
      Label("More", systemImage: "ellipsis")
        .frame(minWidth: 24, minHeight: 26)
    }
    .labelStyle(.iconOnly).menuStyle(.borderlessButton).menuIndicator(.hidden)
    .accessibilityIdentifier("more-" + pane.connection.id)
    .fixedSize().help("Page actions · " + pane.connection.name + " · " + pane.connection.accountLabel)
    .accessibilityLabel("Page actions for " + pane.connection.name + ", " + pane.connection.accountLabel)
  }
}

struct PaneView: View {
  @ObservedObject var lab: Lab
  @ObservedObject var pane: BrowserPane
  @ViewState private var search = ""
  private var multiplePanes: Bool {
    lab.profile.state.panes.count > 1 && !lab.profile.state.maximised
  }
  private var hasSiblings: Bool { lab.profile.state.panes.count > 1 }
  private var target: Pane? { lab.profile.state.panes.first { $0.serviceId == pane.connection.id } }
  private func action(_ title: String, _ icon: String, _ identifier: String,
    run: @escaping () -> Void) -> some View {
    Button(action: run) {
      Image(systemName: icon).font(.callout).frame(minWidth: 24, minHeight: 26).contentShape(Rectangle())
    }.buttonStyle(.plain)
      .accessibilityIdentifier(identifier + "-" + pane.connection.id)
      .accessibilityLabel(title + ", " + pane.connection.paneLabel)
      .help(title + " · " + pane.connection.paneLabel)
  }
  @ViewState private var stackedHeader = false

  private func paneIdentity(compact: Bool, stacked: Bool) -> some View {
    let identity = lab.profile.state.railIdentities[pane.connection.id]
    let full = pane.connection.name + " · " + (identity?.label ?? pane.connection.accountLabel)
    return HStack(spacing: 5) {
      VStack(alignment: .leading, spacing: 0) {
        ViewThatFits(in: .horizontal) {
          if !stacked { ConnectionTitle(connection: pane.connection, accountLabel: identity?.label).fixedSize() }
          HStack(spacing: 4) {
            ServiceIcon(slug: pane.connection.icon)
            ViewThatFits(in: .horizontal) {
              Text(identity?.label ?? pane.connection.accountLabel).fixedSize()
              Text(identity?.mark ?? pane.connection.accountMark).fixedSize()
            }
          }.font(.caption.weight(.medium)).lineLimit(1)
        }
        if lab.profile.state.paneHeaders && !stacked && !pane.location.isEmpty {
          Text(pane.location).font(.caption2).foregroundStyle(WorkspaceStyle.detail).lineLimit(1)
        }
      }
      Spacer(minLength: 0)
      if !compact {
        if pane.playing { Image(systemName: "waveform").accessibilityLabel("Playing") }
        if pane.connection.muted { Image(systemName: "speaker.slash").accessibilityLabel("Muted") }
        if pane.busy { ProgressView().controlSize(.small) }
      }
    }
    .selectionTick(lab.active === pane)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading).clipped()
    .overlay {
      PlacementSurface(lab: lab, anchor: .header(pane.connection.id)) {
        if lab.active !== pane { lab.command(.select(service: pane.connection.id)) }
      }
    }.help(full).accessibilityLabel(full)
  }

  private var showHeader: Bool { multiplePanes || lab.profile.state.paneHeaders }
  #if CEF_COMPARISON
    private var failedDocument: Bool {
      pane.needsRecoveryView && pane.notice != nil
    }
    @ViewBuilder private var recoveryActions: some View {
      if pane.pageStatus.message != nil {
        Button("Retry") { pane.retry() }.accessibilityIdentifier("connection-retry")
      }
      if pane.verifyingWithOkta {
        signInAction
      } else {
        Button("Open in Browser") { pane.openWebsite() }.accessibilityIdentifier("connection-browser")
          .help("Browser logins stay separate from Hangar")
      }
      if !failedDocument {
        Button("Dismiss") { pane.hideNotice() }.accessibilityIdentifier("connection-dismiss")
      }
    }
    private var signInLabel: some View {
      let account = "Sign in to " + pane.connection.name + " · " + pane.connection.accountLabel
      return Label {
        if pane.location.isEmpty {
          Text(account)
        } else {
          Text("\(account) · \(Text(pane.location).fontWeight(.semibold))")
        }
      } icon: {
        Image(systemName: "person.crop.circle")
      }.font(.callout).lineLimit(3).truncationMode(.middle)
        .accessibilityIdentifier("sign-in-provider")
    }
    @ViewBuilder private var signInAction: some View {
      if pane.verifyingWithOkta {
        if pane.fastPassBlocked {
          Button("Reset FastPass permission") { pane.resetFastPass() }
            .help("Let this site ask to contact apps on this Mac again. You can then retry FastPass.")
            .accessibilityIdentifier("sign-in-reset-fastpass")
        }
        Button("Open Okta Verify") { pane.startOktaVerify() }
          .help("Start the Mac app, then return here and choose FastPass. No sign-in request is sent by this button.")
          .accessibilityIdentifier("sign-in-okta-verify")
      } else {
        Button("Open in Browser") { pane.openWebsite() }
          .help("Your browser uses a separate login. To finish here, continue on this page.")
          .accessibilityIdentifier("sign-in-browser")
      }
    }
    private var signInDismiss: some View {
      Button("Dismiss", systemImage: "xmark") { pane.hideNotice() }.labelStyle(.iconOnly)
        .buttonStyle(.plain).accessibilityLabel("Dismiss sign-in notice")
    }
  #endif
  var body: some View {
    VStack(spacing: 0) {
      if showHeader {
        GeometryReader { area in
          let compact = area.size.width < 320
          let stacked = hasSiblings && area.size.width < 205
          let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(spacing: 4))
          layout {
            if !stacked { PageBackButton(pane: pane).buttonStyle(.plain) }
            paneIdentity(compact: compact, stacked: stacked)
            HStack(spacing: stacked ? 0 : 4) {
              if stacked && area.size.width >= 96 { PageBackButton(pane: pane).buttonStyle(.plain) }
              #if NATIVE_RELEASE
                if let target, !compact && hasSiblings {
                  action(NativeAction.splitTitle, "rectangle.split.2x1", "split") { lab.chooseSplit(target) }
                  action(lab.profile.state.maximised ? "Show All Panes" : "Maximise Pane",
                    lab.profile.state.maximised ? "arrow.down.left.and.arrow.up.right" : "arrow.up.left.and.arrow.down.right",
                    "maximise") { lab.arrange(.maximisePane(pane: target.id)) }
                }
              #endif
              if area.size.width >= 52 || !hasSiblings {
                PageActionsMenu(lab: lab, pane: pane, compactActions: compact)
              }
              #if NATIVE_RELEASE
                if let target, hasSiblings {
                  action("Close Pane", "xmark", "close") { lab.arrange(.close(pane: target.id)) }
                    .padding(.leading, compact ? 0 : 4)
                }
              #endif
            }.fixedSize().layoutPriority(1)
          }.padding(.horizontal, stacked ? 2 : 7)
            .frame(width: area.size.width, height: area.size.height, alignment: .trailing)
        }.frame(height: stackedHeader ? 52 : lab.profile.state.paneHeaders ? 40 : 34)
          .onGeometryChange(for: Bool.self) { $0.size.width < 205 && hasSiblings } action: { stackedHeader = $0 }
          .background(WorkspaceStyle.panel).workspaceRule()
      }
      if lab.find && lab.active === pane {
        HStack {
          TextField("Find on page", text: $search).workspaceSearchField().onSubmit { pane.findText(search) }
          Button("Next") { pane.findText(search) }
          #if CEF_COMPARISON
            Text(pane.matches).font(.caption)
          #endif
          Button("Done") {
            #if CEF_COMPARISON
              pane.page?.stopFinding()
            #endif
            lab.find = false
            lab.focusPage()
          }
        }.padding(6).background(WorkspaceStyle.panel).workspaceRule()
      }
      #if CEF_COMPARISON
        if let message = pane.notice, !failedDocument {
          VStack(alignment: .leading, spacing: 7) {
            Label(message, systemImage: "exclamationmark.triangle")
              .font(.callout).fixedSize(horizontal: false, vertical: true)
              .accessibilityIdentifier("connection-notice")
            ViewThatFits(in: .horizontal) {
              HStack { recoveryActions }
              VStack(alignment: .leading) { recoveryActions }
            }
          }.frame(maxWidth: .infinity, alignment: .leading).padding(10)
            .background(WorkspaceStyle.panel).workspaceRule()
        } else if pane.pageStatus == .signIn && !pane.hiddenNotice {
          ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
              signInLabel
              Spacer(minLength: 0)
              signInAction
              signInDismiss
            }
            VStack(alignment: .leading, spacing: 6) {
              HStack {
                signInLabel
                Spacer(minLength: 0)
                signInDismiss
              }
              signInAction.controlSize(.small)
            }
          }.padding(.horizontal, 12).padding(.vertical, 7).background(WorkspaceStyle.panel).workspaceRule()
        } else if pane.health == .loading {
          ProgressView("Opening " + pane.connection.name).progressViewStyle(.linear)
            .labelsHidden().accessibilityLabel("Opening " + pane.connection.name)
        }
      #else
        if let message = pane.errorText {
          HStack { Text(message); Button("Retry") { pane.retry() } }.padding(8)
        }
      #endif
      if let page = pane.page {
        #if CEF_COMPARISON
          ZStack {
            WebSurface(page: page).id(ObjectIdentifier(page))
              .opacity(failedDocument ? 0 : 1).allowsHitTesting(!failedDocument)
              .accessibilityHidden(failedDocument)
            if failedDocument, let message = pane.notice {
              VStack(spacing: 14) {
                ServiceIcon(slug: pane.connection.icon, size: 42)
                Text("Couldn’t open " + pane.connection.name).font(WorkspaceStyle.titleFont)
                  .accessibilityAddTraits(.isHeader)
                Text(message).font(.body).foregroundStyle(WorkspaceStyle.detail)
                  .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                  .accessibilityIdentifier("connection-notice")
                ViewThatFits(in: .horizontal) {
                  HStack { recoveryActions }
                  VStack { recoveryActions }
                }.controlSize(.large)
                Text("Your connection is saved. Browser logins stay separate.")
                  .font(.caption).multilineTextAlignment(.center).foregroundStyle(WorkspaceStyle.detail)
              }.frame(maxWidth: 350).padding(18)
            }
          }.frame(maxWidth: .infinity, maxHeight: .infinity)
        #else
          WebSurface(page: page).id(ObjectIdentifier(page))
        #endif
      } else {
        VStack(spacing: 10) {
          Label("Sleeping", systemImage: "moon")
          Button("Wake connection") { pane.wake() }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }.background(WorkspaceStyle.surface)
  }
}

#if CEF_COMPARISON
  private struct CallActions: View {
    let lab: Lab
    let pane: BrowserPane
    let controls: [String: Any]
    var body: some View {
      ForEach(["mute", "video", "share", "hand", "leave"], id: \.self) { id in
        if let value = controls[id] {
          let on = (value as? Bool) == true
          let label = [
            "mute": on ? "Unmute microphone" : "Mute microphone",
            "video": on ? "Turn camera off" : "Turn camera on",
            "share": on ? "Stop sharing" : "Share screen…",
            "hand": on ? "Lower hand" : "Raise hand", "leave": "Leave call",
          ]
          Button(
            id != "leave" && !(value is Bool)
              ? "Open provider " + (id == "share" ? "sharing" : id) + " controls" : label[id] ?? id
          ) {
            if id == "leave" {
              let alert = NSAlert()
              alert.messageText = "Leave this call?"
              alert.addButton(withTitle: "Stay")
              alert.addButton(withTitle: "Leave")
              guard alert.runModal() == .alertSecondButtonReturn else { return }
            }
            if !pane.meetingControl(id, want: id == "leave" ? nil : !on) {
              lab.returnToCall(pane.connection.id)
            }
          }
        }
      }

    }
  }
#endif
