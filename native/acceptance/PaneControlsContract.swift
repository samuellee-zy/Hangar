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
    let target = window.attachedSheet?.attachedSheet ?? window.attachedSheet ?? window
    if let result = local(target) { return result }
    // AppKit may omit a represented search field from the local sheet's AX
    // descendants until the field editor takes focus. Check the native control
    // itself, including its accessibility name and visibility.
    if name == "add-search" || name == "switcher-search" {
      func searchField(_ view: NSView) -> Control? {
        if let field = view as? NSSearchField, !field.isHiddenOrHasHiddenAncestor,
          !field.visibleRect.isEmpty, field.accessibilityIdentifier() == name,
          let title = field.accessibilityLabel(), !title.isEmpty {
          let frame = field.accessibilityFrame()
          return Control(label: title, enabled: field.isEnabled,
            center: CGPoint(x: frame.midX, y: NSScreen.screens[0].frame.maxY - frame.midY),
            press: { field.window?.makeFirstResponder(field) })
        }
        for child in view.subviews {
          if let result = searchField(child) { return result }
        }
        return nil
      }
      if let root = target.contentView, let result = searchField(root) { return result }
    }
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
  // Only the two local alerts for the fictional Previous profile are eligible.
  // Never send a system-wide key event or act on a provider or permission dialog.
  private func loginAlert(_ trial: String) async throws {
    try check(FileManager.default.fileExists(atPath: output.appendingPathComponent(".login-test").path),
      "Expected disposable login fixture")
    let forget = trial == "cancel-forget"
    let message = forget ? "Forget Previous?" : "Open the previous profile in Calendar?"
    let button = trial == "open-previous" ? "Open profile" : "Cancel"
    let timer = Timer(timeInterval: 0.1, repeats: true) { timer in
      MainActor.assumeIsolated {
        guard let root = NSApp.modalWindow?.contentView else { return }
        var views = [root]
        var titleMatches = false
        var target: NSButton?
        while let view = views.popLast() {
          if let field = view as? NSTextField, field.stringValue == message { titleMatches = true }
          if let item = view as? NSButton, item.title == button { target = item }
          views.append(contentsOf: view.subviews)
        }
        guard titleMatches, let target, target.isEnabled else { return }
        timer.invalidate()
        target.performClick(nil)
      }
    }
    RunLoop.main.add(timer, forMode: .modalPanel)
    defer { timer.invalidate() }
    try await press(forget ? "Forget Previous, Google" : "add-to-workspace")
    try check(!timer.isValid, "Expected an explicit choice in " + message)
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
      #if HANGAR_FIXTURE
        if action == "simulate-late-x-result", let pane = lab.active,
          pane.connection.id == "fixture-2", pane.connection.catalogId == "x",
          let result = pane.page?.documentResult {
          // CEF can report the response status when an interrupted frame
          // finishes after an error. No new main document has committed.
          result(200, "https://x.com/home")
          try "delivered".write(to: response, atomically: true, encoding: .utf8)
          continue
        }
        if action == "sign-in-window-state" {
          let ready = window.isKeyWindow && window.isVisible && lab.active?.page?.window === window
            && lab.active?.page?.isHiddenOrHasHiddenAncestor == false
          try (ready ? "ready" : "inactive").write(to: response, atomically: true, encoding: .utf8)
          continue
        }
        if action == "focus-test-sign-in", let parent = window as? SignInTestWindow {
          parent.focusedForTest = true
          try "focused".write(to: response, atomically: true, encoding: .utf8)
          continue
        }
      #endif
      if action == "prepare" {
        window.setContentSize(CGSize(width: 990, height: 650))
        window.makeKeyAndOrderFront(nil)
        result = "Fixture window ready"
      } else if action.hasPrefix("control ") {
        if let hit = try? find(String(action.dropFirst("control ".count))) {
          result = hit.enabled ? "enabled" : "disabled"
        } else { result = "absent" }
      } else if action.hasPrefix("activate ") {
        try await press(String(action.dropFirst("activate ".count)))
        result = "pressed"
      } else if action.hasPrefix("capture ") {
        let name = String(action.dropFirst("capture ".count))
        guard name.allSatisfy({ $0.isLetter || $0 == "-" }) else { throw LabError("Invalid capture name") }
        if ProcessInfo.processInfo.environment["RENDER_FIXTURE_SHEETS"] == "1" {
          // Export only our SwiftUI test sheet. This needs no screen recording
          // access and cannot include a browser surface or another app.
          guard let content = window.attachedSheet?.contentView else { throw LabError("Missing fixture sheet") }
          content.layoutSubtreeIfNeeded()
          guard let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds) else {
            throw LabError("Could not allocate a fixture image")
          }
          content.cacheDisplay(in: content.bounds, to: bitmap)
          guard let data = bitmap.representation(using: .png, properties: [:]) else { throw LabError("Image export failed") }
          try data.write(to: output.appendingPathComponent("workflow-" + name + ".png"))
        } else {
          try await capture(name, window: window.attachedSheet ?? window)
        }
        result = "saved"
      } else if action == "sheet" {
        result = window.attachedSheet != nil ? "open" : "closed"
      } else if action == "settings-connections" {
        lab.settingsSection = "Connections"
        lab.settingsOpen = true
        result = "requested"
      } else if ["cancel-forget", "cancel-previous", "open-previous"].contains(action) {
        try await loginAlert(action)
        result = "chosen"
      } else if action == "simulate-renderer-exit", let callback = lab.active?.page?.rendererStopped {
        callback()
        result = "simulated"
      } else if action.hasPrefix("request-add ") {
        lab.addConnection = ConnectionRequest(query: String(action.dropFirst("request-add ".count)))
        result = "requested"
      } else if action.hasPrefix("switching ") {
        result = try SwitchingInput.perform(String(action.dropFirst("switching ".count)), window: window)
      } else if let prefix = ["page-click-", "command-click-", "middle-click-"].first(where: { action.hasPrefix($0) }),
        let pane = lab.sessions[String(action.dropFirst(prefix.count))],
        let page = pane.page, page.window === window {
        window.makeKeyAndOrderFront(nil)
        // The socket acknowledges selection before SwiftUI has necessarily
        // mounted and laid out a page coming back from the background.
        func hitPage() -> Bool {
          guard let root = window.contentView, !page.isHiddenOrHasHiddenAncestor,
            !page.visibleRect.isEmpty else { return false }
          let point = page.convert(CGPoint(x: page.bounds.midX, y: page.bounds.midY), to: root.superview)
          guard let hit = root.hitTest(point) else { return false }
          return hit === page || hit.isDescendant(of: page)
        }
        for _ in 0..<40 where !hitPage() { try await settle(50) }
        guard hitPage() else {
          throw LabError("Fixture click missed " + action + " " + pane.pageStatus.name
            + " frame " + String(describing: page.frame) + " visible " + String(describing: page.visibleRect))
        }
        try await settle(80)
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
  private func key(_ code: UInt16, _ chars: String, _ flags: NSEvent.ModifierFlags = [], in recipient: NSWindow? = nil)
    async throws
  {
    if recipient == nil { try await activate() }
    let target = recipient ?? window.attachedSheet ?? window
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

  // The list is taller and wider than the viewport. Check actual AppKit
  // geometry at both ends, since an offscreen button can still accept AXPress.
  private func checkConnectionList() async throws {
    func frame(_ anchor: PlacementAnchor) -> CGRect {
      guard let view = lab.placement.anchors.allObjects.first(where: {
        $0.window === window && $0.anchor == anchor && !$0.isHiddenOrHasHiddenAncestor
      }) else { return .null }
      return view.convert(view.bounds, to: nil)
    }
    func visible(_ id: String) -> Bool {
      // SwiftUI clips a list using layers. The underlying NSView can claim
      // full visibility even when it is hundreds of points outside the rail.
      let clipped = window.contentLayoutRect.intersection(frame(.rail)).intersection(frame(.item(id)))
      return clipped.width > 20 && clipped.height > 20
    }
    window.setContentSize(CGSize(width: 760, height: 530))
    try lab.apply(.toggleFolder(folder: "folder"))
    for edge in ["left", "top", "right", "bottom"] {
      try lab.apply(.edit(change: .setPreference(section: "appearance", key: "railPosition", valueJson: "\"\(edge)\"")))
      for compact in [false, true] {
        try lab.apply(.edit(change: .setPreference(section: "appearance", key: "compactRail", valueJson: compact ? "true" : "false")))
        try await settle()
        let selected = lab.profile.selected?.id ?? ""
        try check(visible(selected), "Selection lost after moving to \(edge), compact \(compact). "
          + "Viewport \(frame(.rail)), row \(frame(.item(selected)))")
        var original: CGPoint?
        for id in ["fixture-0", "fixture-28"] {
          try lab.apply(.select(service: id))
          try await settle()
          let context = "\(edge), compact \(compact), \(id)"
          guard let root = window.contentView else { throw LabError("Missing window " + context) }
          try check(visible(id), "Selection offscreen \(context). Viewport \(frame(.rail)), row \(frame(.item(id)))")
          try check(!visible(id == "fixture-0" ? "fixture-28" : "fixture-0"), "List did not overflow " + context)
          let button = try await control("sidebar-add-connection")
          let screenPoint = CGPoint(x: button.center.x, y: NSScreen.screens[0].frame.maxY - button.center.y)
          let local = root.convert(window.convertPoint(fromScreen: screenPoint), from: nil)
          try check(button.enabled && root.visibleRect.contains(local), "Add offscreen " + context)
          if let original {
            try check(hypot(button.center.x - original.x, button.center.y - original.y) <= 1, "Add moved " + context)
          }
          original = button.center
        }
        try await press("sidebar-add-connection")
        _ = try await control("add-search")
        try await press("Cancel")
        try check(window.attachedSheet == nil && lab.profile.selected?.id == "fixture-28",
          "Closing Add changed the selection on \(edge)")
        try lab.apply(.toggleFolder(folder: "folder"))
        try await settle()
        try check(visible("folder") && !visible("fixture-28"), "Collapsed selection missing on \(edge)")
        try lab.apply(.toggleFolder(folder: "folder"))
        try await settle()
        try check(visible("fixture-28"), "Opening the folder lost the selected connection on \(edge)")
      }
    }
    try check(lab.action(forChord: "meta+n")?.id == "add-connection"
      && lab.action(forChord: "meta+k")?.id == "palette", "Missing default connection shortcuts")
    try lab.apply(.edit(change: .rebind(action: "add-connection", chord: "meta+k", previous: "palette")))
    try check(lab.action(forChord: "meta+k")?.id == "add-connection"
      && lab.action(forChord: "meta+n") == nil, "Reassigned shortcut opened the wrong command")
    try lab.apply(.edit(change: .rebind(action: "add-connection", chord: "", previous: nil)))
    try check(lab.action(forChord: "meta+k") == nil && lab.action(forChord: "meta+n") == nil,
      "Clearing a custom binding restored a disabled shortcut")
  }

  func run() async throws {
    if mode == "sidebar" { try await checkConnectionList(); return }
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
    guard let first = state.connections.first(where: { $0.id == firstPane.serviceId }),
      let second = state.connections.first(where: { $0.id == "fixture-1" })
    else { throw LabError("Missing split connections") }
    let openLabel = try await control("confirm-split").label
    try check(openLabel == "Open \(second.paneLabel), right of \(first.paneLabel)",
      "Split must name both accounts and placement: " + openLabel)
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
    let moveLabel = try await control("confirm-split").label
    try check(moveLabel.hasPrefix("Move "), "Four panes should offer to move a pane: " + moveLabel)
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
    // Test both native paths. A menu command uses the key window, while
    // a keyboard event carries an explicit target window to the shortcut monitor.
    let windowKeys = ProcessInfo.processInfo.environment["PANE_CONTROLS_WINDOW_KEYS"] == "1"
    // CEF applies zoom asynchronously. Wait for the document itself to report
    // its computed style to the local page server before resetting or closing.
    func waitForScale(_ value: String) async throws {
      let file = output.appendingPathComponent(mode + "-popout-scale")
      for _ in 0..<60 {
        if (try? String(contentsOf: file, encoding: .utf8)) == value { return }
        try await settle(100)
      }
      throw LabError("Pop-out did not report zoom " + value)
    }
    try await waitForScale("1")
    if windowKeys {
      try await key(24, "=", .command, in: child)
    } else {
      for _ in 0..<20 where NSApp.keyWindow !== child { try await settle(100) }
      try check(NSApp.keyWindow === child, "Pop-out needs desktop focus for menu commands")
      lab.performAction("zoom-in")
    }
    try await waitForScale("1.1")
    try check(page.pageZoom > 1 && work.pageZoom == zoom, "Zoom escaped the pop-out")
    if windowKeys { try await key(29, "0", .command, in: child) }
    else { lab.performAction("zoom-reset") }
    try await waitForScale("1")
    try check(page.pageZoom == 1 && work.pageZoom == zoom, "Reset Zoom escaped the pop-out")
    if windowKeys { try await key(13, "w", .command, in: child) }
    else { lab.performAction("close-pane") }
    try await settle()
    try check(!child.isVisible && state == original, "Closing pop-out changed the workspace")
  }
}
