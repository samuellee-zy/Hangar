import AppKit

@MainActor
final class WorkspaceLifecycle: NSObject {
  static let defaultLimit = 6
  static let defaultMinutes = 30
  weak var lab: Lab?
  private var lastVisible: [String: Date] = [:]
  private var retrySleepAfter: [String: ContinuousClock.Instant] = [:]
  private var warmup = Set<String>()
  private var item: NSStatusItem?
  private var wakeObserver: NSObjectProtocol?
  private var hiddenHost: NSWindow?
  private var background: NSView? { hiddenHost?.contentView }
  #if CEF_COMPARISON
    func wakeInBackground(_ pane: BrowserPane) {
      pane.wake()
      if let view = pane.page, view.window == nil { background?.addSubview(view) }
    }
  #endif
  func start(_ owner: Lab) {
    lab = owner
    #if CEF_COMPARISON
      // CEF creates a native browser only after its view has an owning window.
      let host = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: .borderless,
        backing: .buffered, defer: false)
      host.isReleasedWhenClosed = false
      host.isExcludedFromWindowsMenu = true
      host.contentView = NSView(frame: host.contentLayoutRect)
      hiddenHost = host
    #endif
    wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
    ) { [weak self] _ in
      Task { @MainActor in
        guard let self, let lab = self.lab else { return }
        self.warmup.removeAll()
        self.retrySleepAfter.removeAll()
        do { try lab.profile.expireQuiet() } catch { lab.problem = error.localizedDescription }
        #if CEF_COMPARISON
          lab.webPush.wake()
        #endif
        // Chromium resumes its own network work. Never reload a live page for
        // a permission error, a failed handoff or an unrelated connector error.
      }
    }
  }
  func forget(_ id: String) {
    warmup.remove(id)
    lastVisible.removeValue(forKey: id)
    retrySleepAfter.removeValue(forKey: id)
  }
  func sweep() async {
    guard let lab else { return }
    let state = lab.profile.state
    let now = Date()
    let visible = Set(
      state.panes.filter { !state.maximised || $0.id == state.focused }.map(\.serviceId))
    let ids = Set(state.connections.map(\.id))
    warmup.formIntersection(ids)
    lastVisible = lastVisible.filter { ids.contains($0.key) && lab.sessions[$0.key]?.sleeping == false }
    for (id, pane) in lab.sessions where !pane.sleeping && (visible.contains(id) || lastVisible[id] == nil) {
      lastVisible[id] = now
    }
    let all = lab.profile.preference("behaviour", "keepAllRunning", fallback: false)
    let keep = state.connections.filter { all || $0.keepRunning }
    #if CEF_COMPARISON
      if let c = keep.first(where: { !visible.contains($0.id) && !warmup.contains($0.id) })
      {
        warmup.insert(c.id)
        do {
          let pane = try lab.session(for: c)
          wakeInBackground(pane)
        } catch { lab.problem = error.localizedDescription }
      }
    #endif
    let limit = lab.profile.preference("behaviour", "maxCachedServices", fallback: Self.defaultLimit)
    let minutes = lab.profile.preference("behaviour", "hibernateAfterMinutes", fallback: Self.defaultMinutes)
    let exempt = Set(keep.map(\.id)).union(visible)
    let instant = ContinuousClock.now
    retrySleepAfter = retrySleepAfter.filter { id, until in
      until > instant && !exempt.contains(id) && ids.contains(id) && lab.sessions[id]?.sleeping == false
    }
    let cached = lab.sessions.values.filter { !$0.sleeping && !exempt.contains($0.connection.id) }
      .sorted {
        lastVisible[$0.connection.id, default: .distantPast]
          < lastVisible[$1.connection.id, default: .distantPast]
      }
    var over = limit <= 0 ? 0 : max(0, cached.count - limit)
    let original = lab.profile.core
    for pane in cached where pane.connection.hibernate && retrySleepAfter[pane.connection.id] == nil {
      guard original === lab.profile.core else { break }
      let age = now.timeIntervalSince(lastVisible[pane.connection.id] ?? now)
      guard over > 0 || minutes > 0 && age >= Double(minutes) * 60 else { continue }
      do {
        try await pane.sleep { original === lab.profile.core && lab.sessions[pane.connection.id] === pane }
        over = max(0, over - 1)
      } catch {
        // An unreadable frame or an open editor may persist for hours.
        // Avoid a full DOM scan on every tick. Manual Sleep stays immediate.
        if original === lab.profile.core && lab.sessions[pane.connection.id] === pane && !Task.isCancelled {
          retrySleepAfter[pane.connection.id] = .now + .seconds(30)
        }
      }
    }
    if lab.profile.preference("appearance", "showTrayIcon", fallback: false)
      || lab.profile.preference("behaviour", "closeToTray", fallback: false)
    {
      if item == nil {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
      }
      let count = lab.connector.counts.values.reduce(0, +)
      item?.button?.image = NSImage(
        systemSymbolName: "rectangle.split.2x1", accessibilityDescription: "Hangar")
      item?.button?.title = count > 0 ? String(count) : ""
      item?.menu = actionsMenu()
    } else if let item {
      NSStatusBar.system.removeStatusItem(item)
      self.item = nil
    }
  }
  func actionsMenu() -> NSMenu? {
    guard let lab else { return nil }
    let menu = NSMenu()
    func add(_ label: String, _ action: Selector, _ id: String? = nil) {
      let row = menu.addItem(withTitle: label, action: action, keyEquivalent: "")
      row.target = self
      row.representedObject = id
    }
    add("Show Hangar", #selector(show))
    for c in lab.profile.state.connections where lab.connector.counts[c.id, default: 0] > 0 {
      add(c.name + " · " + c.accountLabel, #selector(open(_:)), c.id)
    }
    add(lab.profile.quiet ? "Turn off Do Not Disturb" : "Do Not Disturb", #selector(quiet))
    add("Quit Hangar", #selector(quit))
    return menu
  }
  @objc private func show() { lab?.showWindow() }
  @objc private func open(_ sender: NSMenuItem) {
    if let id = sender.representedObject as? String {
      lab?.openService(id)
      show()
    }
  }
  @objc private func quiet() {
    if let lab { lab.edit(.setQuiet(enabled: !lab.profile.quiet, untilMs: nil)) }
  }
  @objc private func quit() { NSApp.terminate(nil) }
}
