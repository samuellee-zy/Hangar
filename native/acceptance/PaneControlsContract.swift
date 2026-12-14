import AppKit
import ScreenCaptureKit

/// Exercise the controls exposed to VoiceOver and the keyboard in the disposable fixture window.
@MainActor struct PaneControlsContract {
  let lab: Lab
  let window: NSWindow
  let output: URL
  let mode: String
  private var state: WorkspaceSnapshot { lab.profile.state }

  private func check(_ value: Bool, _ detail: String) throws {
    if !value { throw LabError("Pane controls: " + detail) }
  }
  private func settle(_ ms: Int = 420) async throws { try await Task.sleep(for: .milliseconds(ms)) }

  // Self-targeted AX actions call AppKit synchronously and must run on its main thread.
  private struct Control {
    let label: String
    let enabled: Bool
    let center: CGPoint
    let press: () -> Void
  }
  private func find(_ name: String) throws -> Control {
    func attribute(_ node: AXUIElement, _ key: String) -> CFTypeRef? {
      var value: CFTypeRef?
      AXUIElementCopyAttributeValue(node, key as CFString, &value)
      return value
    }
    var labels = [String]()
    func walk(_ node: AXUIElement, depth: Int) throws -> Control? {
      guard depth < 22 else { return nil }
      let id = attribute(node, kAXIdentifierAttribute) as? String
      let label =
        attribute(node, kAXDescriptionAttribute) as? String
        ?? attribute(node, kAXTitleAttribute) as? String ?? ""
      if let hint = id ?? (label.isEmpty ? nil : label) { labels.append(hint) }
      if id == name || label == name {
        var point = CGPoint.zero
        var size = CGSize.zero
        if let pos = attribute(node, kAXPositionAttribute), CFGetTypeID(pos) == AXValueGetTypeID(),
          let dim = attribute(node, kAXSizeAttribute), CFGetTypeID(dim) == AXValueGetTypeID()
        {
          AXValueGetValue(pos as! AXValue, .cgPoint, &point)
          AXValueGetValue(dim as! AXValue, .cgSize, &size)
        }
        return Control(
          label: label, enabled: attribute(node, kAXEnabledAttribute) as? Bool == true,
          center: CGPoint(x: point.x + size.width / 2, y: point.y + size.height / 2)
        ) {
          _ = AXUIElementPerformAction(node, kAXPressAction as CFString)
        }
      }
      if attribute(node, kAXRoleAttribute) as? String == "AXWebArea" { return nil }
      for child in attribute(node, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
        if let result = try walk(child, depth: depth + 1) { return result }
      }
      return nil
    }
    let app = AXUIElementCreateApplication(getpid())
    for window in attribute(app, kAXWindowsAttribute) as? [AXUIElement] ?? [] {
      if let result = try walk(window, depth: 0) { return result }
    }
    // A sheet can be attached before WindowServer includes it in AXWindows.
    // Read that specific window's local AX descendants during the transition.
    var seen = Set<ObjectIdentifier>()
    func local(_ node: NSObject) -> Control? {
      guard seen.insert(ObjectIdentifier(node)).inserted else { return nil }
      let ax = node as AnyObject
      let id = ax.accessibilityIdentifier?()
      let label = ax.accessibilityLabel?() ?? ""
      if let id { labels.append(id) }
      if id == name || label == name, let rect = ax.accessibilityFrame?() {
        return Control(
          label: label, enabled: ax.isAccessibilityEnabled?() ?? false,
          center: CGPoint(x: rect.midX, y: NSScreen.screens[0].frame.maxY - rect.midY)
        ) {
          _ = ax.accessibilityPerformPress?()
        }
      }
      for child in ax.accessibilityChildren?() ?? [] {
        if let child = child as? NSObject, let result = local(child) { return result }
      }
      return nil
    }
    let target = window.attachedSheet ?? window
    if let result = local(target) { return result }
    throw LabError(
      "Missing accessible control " + name + ", window " + String(target.windowNumber)
        + ", key " + String(target.isKeyWindow) + ", visible " + String(target.isVisible)
        + " sheet " + String(window.attachedSheet != nil) + ", app active " + String(NSApp.isActive)
        + " among " + labels.joined(separator: ", "))
  }
  private func control(_ id: String) async throws -> Control {
    // SwiftUI publishes attached sheets and their AX descendants on separate run-loop turns.
    for _ in 0..<12 {
      if let match = try? find(id) { return match }
      try await settle(60)
    }
    return try find(id)
  }
  private func checkMusePosition() async throws {
    let muse = try await control("toggle-muse")
    let right = window.frame.maxX - muse.center.x
    let top = muse.center.y - (NSScreen.screens[0].frame.maxY - window.frame.maxY)
    try check(muse.enabled && (0...70).contains(right) && (0...44).contains(top),
      "Muse is not at the top right at width \(window.frame.width). Insets \(right), \(top)")
  }
  private func activate() async throws {
    if !NSApp.isActive {
      NSApp.activate(ignoringOtherApps: true)
      (window.attachedSheet ?? window).makeKeyAndOrderFront(nil)
      try await settle(150)
    }
  }
  private func press(_ id: String) async throws {
    try await activate()
    // A successful action can remove its own AX element before AppKit returns.
    // Dispatch once and check the resulting window or layout in the caller.
    let button = try await control(id)
    button.press()
    try await settle()
  }
  private func click(_ id: String) async throws {
    try await activate()
    let center = try await control(id).center
    let rect = CGRect(
      x: center.x, y: NSScreen.screens[0].frame.maxY - center.y, width: 0, height: 0)
    let targetWindow = window.attachedSheet ?? window
    let point = targetWindow.convertPoint(fromScreen: CGPoint(x: rect.midX, y: rect.midY))
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      let event = NSEvent.mouseEvent(
        with: type, location: point, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: targetWindow.windowNumber,
        context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!
      NSApp.postEvent(event, atStart: false)
      try await settle(30)
    }
    try await settle()
  }
  private func choosePageAction(_ title: String, for pane: Pane) async throws {
    // AppKit tracks a popup menu in a nested event loop. Select its actual command
    // while that loop is running, preserving the clicked header's recipient.
    let observer = NotificationCenter.default.addObserver(
      forName: NSMenu.didBeginTrackingNotification,
      object: nil, queue: .main
    ) { note in
      MainActor.assumeIsolated {
        guard let menu = note.object as? NSMenu else { return }
        let index = menu.indexOfItem(withTitle: title)
        guard index >= 0 else { return }
        RunLoop.main.perform(inModes: [.eventTracking, .default]) {
          menu.cancelTracking()
          menu.performActionForItem(at: index)
        }
      }
    }
    defer { NotificationCenter.default.removeObserver(observer) }
    try await press("more-" + pane.serviceId)
  }
  // Drive the same fixture through AppKit when WindowServer cannot deliver external keyboard events.
  func driveWorkflows() async throws {
    let input = output.appendingPathComponent("action"), response = output.appendingPathComponent("response")
    func sendClick(to page: NSView, modified: Bool, middle: Bool) {
      let point = page.convert(CGPoint(x: page.bounds.midX, y: page.bounds.midY), to: nil)
      let types: [NSEvent.EventType] = middle ? [.otherMouseDown, .otherMouseUp] : [.leftMouseDown, .leftMouseUp]
      for type in types {
        if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: modified ? [.command] : [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
          context: nil, eventNumber: 1, clickCount: 1, pressure: 1) {
          if middle, let cg = event.cgEvent {
            cg.setIntegerValueField(.mouseEventButtonNumber, value: 2)
            if let middleClick = NSEvent(cgEvent: cg) { NSApp.sendEvent(middleClick) }
          } else { NSApp.sendEvent(event) }
        }
      }
    }
    while true {
      guard let action = try? String(contentsOf: input, encoding: .utf8) else { try await settle(30); continue }
      try FileManager.default.removeItem(at: input)
      let result: String
      if action == "prepare" {
        window.setContentSize(CGSize(width: 990, height: 650))
        window.makeKeyAndOrderFront(nil)
        result = "Fixture window ready"
      } else if action.hasPrefix("switching ") {
        result = try SwitchingInput.perform(String(action.dropFirst("switching ".count)), window: window)
      } else if let prefix = ["page-click-", "command-click-", "middle-click-"].first(where: { action.hasPrefix($0) }),
        let pane = lab.sessions[String(action.dropFirst(prefix.count))],
        let page = pane.page, page.window === window {
        window.makeKeyAndOrderFront(nil)
        sendClick(to: page, modified: prefix == "command-click-", middle: prefix == "middle-click-")
        result = "clicked"
      } else if action.hasPrefix("back-state-") {
        let id = String(action.dropFirst("back-state-".count))
        if let button = try? find("back-" + id) { result = button.enabled ? "enabled" : "disabled" }
        else { result = "absent" }
      } else if action.hasPrefix("back-press-") {
        try await press("back-" + String(action.dropFirst("back-press-".count)))
        result = "pressed"
      } else if ["sync-unchanged", "sync-remove", "import-remove"].contains(action) {
        guard let pane = lab.sessions["fixture-2"], let original = pane.page else { throw LabError("Missing Slack") }
        let config = try lab.profile.core.exportConfig(portable: true)
        if action != "sync-unchanged" {
          let candidate = try lab.profile.core.applying(command: .edit(change: .removeService(service: "fixture-2")))
          do {
            if action == "sync-remove" {
              try await lab.applySynced(candidate.exportConfig(portable: true))
            } else {
              let imported = try lab.profile.core.importConfig(configJson: candidate.exportConfig(portable: false))
              try await lab.replaceWorkspace(imported, imported: [:])
            }
            throw LabError("Replaced a live editor")
          } catch let error as LabError where error.message.contains("draft") {}
        } else {
          try await lab.applySynced(config)
        }
        guard lab.sessions["fixture-2"]?.page === original else { throw LabError("Rebuilt Slack") }
        result = "preserved"
      } else if action == "forms" {
        result = String(NSApp.windows.filter { $0.isVisible && $0.title.hasPrefix("Google Forms · ") }.count)
      } else if ["close-form", "close-call", "close-teams"].contains(action) {
        let title = ["close-form":"Google Forms · ", "close-call":"Fixture Huddle", "close-teams":"Fixture Teams Call"][action]!
        func childWindow() -> NSWindow? { NSApp.windows.first { $0.isVisible && $0.title.contains(title) } }
        for _ in 0..<35 where childWindow() == nil { try await settle(80) }
        guard let child = childWindow() else {
          throw LabError("Missing fixture window " + title + " among " + NSApp.windows.filter(\.isVisible).map(\.title).joined(separator: ", "))
        }
        child.performClose(nil)
        result = "closed"
      } else if action == "enter" || action == "escape", let sheet = window.attachedSheet {
        if action == "enter" {
          func choose(_ view: NSView) {
            if let picker = view as? NSPopUpButton { picker.selectItem(at: 1) }
            for child in view.subviews { choose(child) }
          }
          if let content = sheet.contentView { choose(content) }
        }
        sheet.endEditing(for: nil)
        sheet.sheetParent?.endSheet(sheet, returnCode: action == "enter" ? .alertFirstButtonReturn : .alertSecondButtonReturn)
        result = "answered"
      } else if action == "summary" { result = "Fixture windows " + NSApp.windows.filter(\.isVisible).map(\.title).joined(separator: ", ") }
      else { throw LabError("Unexpected fixture action " + action) }
      try result.write(to: response, atomically: true, encoding: .utf8)
    }
  }
  private func checkBack(_ pane: BrowserPane, menu: Pane? = nil) async throws {
    let id = pane.connection.id
    try check(!pane.canGoBack, "Fresh history for " + id)
    pane.navigate(pane.connection.startUrl + "#history")
    for _ in 0..<30 where !pane.canGoBack { try await settle(60) }
    try check(pane.canGoBack, "Fragment navigation for " + id)
    if let menu {
      try await choosePageAction("Back", for: menu)
    } else {
      let button = try await control("back-" + id)
      try check(button.label.contains(pane.connection.accountLabel), "Back VoiceOver label")
      try await press("back-" + id)
    }
    for _ in 0..<30 where pane.canGoBack { try await settle(60) }
    try check(!pane.canGoBack, "Previous page for " + id)
  }
  private func key(_ code: UInt16, _ chars: String, _ flags: NSEvent.ModifierFlags = [])
    async throws
  {
    try await activate()
    let target = window.attachedSheet ?? window
    let event = NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: flags,
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: target.windowNumber,
      context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false,
      keyCode: code)!
    NSApp.postEvent(event, atStart: false)
    try await settle()
  }
  private func capture(_ label: String, window target: NSWindow) async throws {
    try await settle(300)
    if ProcessInfo.processInfo.environment["PANE_CONTROLS_NO_CAPTURE"] == "1" { return }
    print("Capturing " + mode + " " + label)
    fflush(stdout)
    var frame: CGImage?
    // WindowServer can briefly reject a capture while attaching a sheet.
    for attempt in 0..<4 {
      do {
        frame = try await captureWindow(target, label: label)
        break
      } catch {
        if attempt == 3 {
          // A sheet is a separate AppKit window. WindowServer can refuse a composite
          // of its parent while the sheet is active. Render just that sheet in that case.
          guard let sheet = target.attachedSheet, let view = sheet.contentView?.superview,
            !view.bounds.isEmpty, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)
          else { throw error }
          view.cacheDisplay(in: view.bounds, to: bitmap)
          frame = bitmap.cgImage
          break
        }
        try await settle(250)
      }
    }
    guard let image = frame else { throw LabError("Missing capture for " + label) }
    let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    guard let png else { throw LabError("Empty capture for " + label) }
    try png.write(to: output.appendingPathComponent(mode + "-" + label + ".png"))
  }

  private func captureWindow(_ target: NSWindow, label: String) async throws -> CGImage {
    let content = try await SCShareableContent.currentProcess
    guard
      let own = content.windows.first(where: {
        $0.windowID == target.windowNumber && $0.owningApplication?.processID == getpid()
      })
    else { throw LabError("Missing fixture window for " + label) }
    let filter = SCContentFilter(desktopIndependentWindow: own)
    let config = SCStreamConfiguration()
    config.ignoreShadowsSingleWindow = true
    config.includeChildWindows = true
    config.width = Int(own.frame.width)
    config.height = Int(own.frame.height)
    return try await SCScreenshotManager.captureImage(
      contentFilter: filter, configuration: config)
  }

  func run() async throws {
    let activity = ProcessInfo.processInfo.beginActivity(
      options: [.userInitiated, .idleDisplaySleepDisabled],
      reason: "Verify the disposable Hangar window")
    defer { ProcessInfo.processInfo.endActivity(activity) }
    let dark = mode == "dark"
    NSApp.appearance = NSAppearance(named: mode == "contrast" ? .accessibilityHighContrastAqua : dark ? .darkAqua : .aqua)
    lab.edit(
      .setPreference(
        section: "appearance", key: "theme", valueJson: mode == "contrast" ? "\"system\"" : dark ? "\"dark\"" : "\"light\""))
    lab.edit(.setPreference(section: "appearance", key: "paneHeaders", valueJson: "false"))
    try await settle()
    try await capture("single-pane", window: window)
    try await checkMusePosition()
    if mode == "light" {
      let twins = state.connections.filter { $0.catalogId == "gmail" }
      try check(twins.count == 2 && twins[0].accountName == twins[1].accountName &&
        twins[0].accountLabel != twins[1].accountLabel &&
        state.railIdentities[twins[0].id]?.mark != state.railIdentities[twins[1].id]?.mark,
        "Ambiguous compact or spoken account names")
      lab.edit(.setQuiet(enabled: true, untilMs: epochMs - 1))
      try check(!lab.profile.quiet && state.dndUntil == nil, "Timed Do Not Disturb expired")
      lab.connector.localEvent(service: "fixture-0")
      lab.connector.localEvent(service: "fixture-1")
      lab.connector.forget("fixture-0")
      try check(lab.connector.counts["fixture-1"] == 1, "Other account retained notification state")
      lab.connector.forget("fixture-1")
      let before = state.connections[0]
      var stale = before.notificationTarget
      stale["store"] = UUID().uuidString
      lab.followNotification(stale)
      try check(lab.profile.selected?.id == before.id, "Stale notification switched account")
      lab.followNotification(state.connections[1].notificationTarget)
      try check(lab.profile.selected?.id == state.connections[1].id, "Notification target")
      lab.followNotification(before.notificationTarget)
      try await settle()
    }
    let initial = state.panes
    guard let firstPane = initial.first else { throw LabError("Missing initial pane") }
    if let pane = lab.active { try await checkBack(pane) }
    try await choosePageAction("Open in Split View…", for: firstPane)
    try check(lab.splitTarget?.id == firstPane.id, "First split target")
    try await capture("picker", window: window)
    try await key(53, "\u{1b}")
    try check(lab.splitTarget == nil && state.panes == initial, "Escape changed layout")

    for count in 2...4 {
      if count == 2 {
        try await choosePageAction("Open in Split View…", for: firstPane)
      } else if count == 3 {
        try await press("split-fixture-0")
      } else {
        try await key(42, "\\", [.command])
      }
      try check(lab.splitTarget != nil, "Split picker for pane \(count)")
      if count == 3 {
        try await click("Below")
        try await capture("split-below", window: window)
      }
      try await key(36, "\r")
      try check(state.panes.count == count && lab.splitTarget == nil, "Confirm split \(count)")
      if count == 3 { try check(state.splitTreeJson?.contains("vertical") == true, "Split below") }
    }
    try await key(42, "\\", [.command])
    try check(lab.splitTarget != nil, "Four-pane move picker")
    try await capture("capacity-picker", window: window)
    try await press("confirm-split")
    try check(state.panes.count == 4, "Move at capacity")
    let root = state.splitTreeJson
    lab.arrange(.resizeSplit(path: "", ratio: 0.57))
    try check(root != state.splitTreeJson, "Resize root divider")
    try await settle()
    try await capture("workspace", window: window)
    let focus = state.focused
    let inactive = state.panes.first { $0.id != focus }!
    if let pane = lab.sessions[inactive.serviceId], let active = lab.active {
      active.navigate(active.connection.startUrl + "#other")
      try await checkBack(pane)
      try check(active.canGoBack && state.focused == focus, "Back changed the other pane")
      active.page?.goBack()
      try await settle()
    }
    let closeID = "close-" + inactive.serviceId
    let closeLabel = try await control(closeID).label
    let c = state.connections.first { $0.id == inactive.serviceId }!
    try check(
      closeLabel.contains(c.name) && closeLabel.contains(c.accountLabel), "Close VoiceOver label")
    try await click(closeID)
    try check(
      state.panes.count == 3 && state.focused == focus && !state.panes.contains(inactive)
        && lab.placement.item == nil,
      "Close inactive pane " + inactive.serviceId + " with focus " + (focus ?? "-") + ", now "
        + (state.focused ?? "-") + " among " + state.panes.map(\.serviceId).joined(separator: ", ")
        + ", drag " + (lab.placement.item ?? "-"))
    try await key(17, "t", [.command, .shift])
    try check(state.panes.count == 4 && state.focused == inactive.id, "Reopen closed pane")
    try await key(13, "w", [.command])
    try check(state.panes.count == 3 && !state.panes.contains(inactive), "Close focused pane")
    try await key(17, "t", [.command, .shift])
    try check(state.panes.count == 4, "Reopen focused pane")

    // The File/View menus expose the same actions to keyboard-only users.
    let saved = state
    try await key(36, "\r", [.command, .shift])
    try check(state.maximised, "Maximise with hidden headers")
    if let pane = lab.active { try await checkBack(pane) }
    try await press("show-all-panes")
    try check(state == saved, "Show all panes with hidden headers")
    window.setContentSize(CGSize(width: 480, height: 540))
    try await settle()
    for p in state.panes { _ = try await control("close-" + p.serviceId) }
    if let p = state.panes.first(where: { (try? find("more-" + $0.serviceId)) != nil }),
      let pane = lab.sessions[p.serviceId] { try await checkBack(pane, menu: p) }
    try await capture("narrow", window: window)
    try await checkMusePosition()
    window.setContentSize(CGSize(width: 940, height: 660))
    try await settle()
    print("Back passed single, inactive split, maximised, and narrow pane checks")
    for keyboard in [false, true] {
      if keyboard {
        try await activate()
        guard let menu = NSApp.mainMenu?.item(withTitle: "View")?.submenu else {
          throw LabError("Missing View menu")
        }
        var selected = false
        let observe = NotificationCenter.default.addObserver(
          forName: NSMenu.didBeginTrackingNotification, object: menu, queue: .main
        ) { note in
          MainActor.assumeIsolated {
            guard let menu = note.object as? NSMenu else { return }
            RunLoop.main.perform(inModes: [.eventTracking, .default]) {
              let index = menu.indexOfItem(withTitle: "Keep Only This Pane")
              let enabled = index >= 0 && menu.item(at: index)?.isEnabled == true
              menu.cancelTracking()
              if enabled { selected = true; menu.performActionForItem(at: index) }
            }
          }
        }
        menu.popUp(positioning: nil, at: CGPoint(x: 30, y: 30), in: window.contentView)
        NotificationCenter.default.removeObserver(observe)
        try check(selected, "Keep Only disabled in View")
        try await settle()
      } else {
        let pane = state.panes.first { $0.id != state.focused }!
        try await choosePageAction("Keep Only This Pane", for: pane)
        try check(state.panes == [pane], "Keep Only from the inactive header")
      }
      try check(
        state.panes.count == 1 && state.canRestoreLayout,
        "Keep Only via " + (keyboard ? "menu bar" : "header") + ", remaining "
          + state.panes.map(\.serviceId).joined(separator: ", "))
      try check(
        (try? await control("close-" + state.panes[0].serviceId)) == nil, "Last pane has Close")
      if keyboard {
        try await key(17, "t", [.command, .shift])
      } else {
        try await capture("keep-only", window: window)
        try await press("restore-layout")
      }
      try check(state == saved, "Exact grouped restore including focus and resized dividers")
    }
    for (label, path) in [
      ("switcher", \Lab.palette), ("chats", \Lab.chatsOpen),
      ("settings", \Lab.settingsOpen), ("activity", \Lab.activityOpen),
    ] {
      lab[keyPath: path] = true
      try await settle()
      try check(window.attachedSheet != nil, "Missing " + label)
      try await capture(label, window: window)
      lab[keyPath: path] = false
      try await settle()
    }
    // Use the fifth connection for the separate pop-out document. The four workspace
    // pages report their instance IDs, drafts and scroll positions to the fixture server.
    let pop = try lab.session(for: state.connections.first { $0.id == "fixture-4" }!)
    pop.popOut()
    try await settle(650)
    guard let child = NSApp.windows.first(where: { pop.popout($0) != nil }),
      let pin = child.toolbar?.items.first(where: { $0.itemIdentifier.rawValue == "pin-popout" })?.view as? NSButton
    else { throw LabError("Missing pop-out toolbar") }
    for on in [true, false] {
      pin.performClick(nil)
      try check(child.level == (on ? .floating : .normal), "Keep on Top toggle")
    }
    try await capture("pop-out", window: child)
    child.makeKeyAndOrderFront(nil)
    try await settle()
    let original = state
    guard let page = pop.popout(child), let work = lab.active?.page else { throw LabError("Missing focused browser") }
    let zoom = work.pageZoom
    lab.performAction("zoom-in")
    try await settle(350)
    try check(page.pageZoom > 1 && work.pageZoom == zoom, "Zoom escaped the pop-out")
    lab.performAction("zoom-reset")
    try await settle(350)
    lab.performAction("close-pane")
    try await settle()
    try check(!child.isVisible && state == original, "Closing pop-out changed the workspace")
  }
}
