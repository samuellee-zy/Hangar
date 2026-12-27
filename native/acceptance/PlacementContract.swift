import AVFoundation
// This test posts mouse sequences to the real workspace window. No drop delegate is invoked by the test.
import AppKit
import CoreImage
import ScreenCaptureKit
import SwiftUI

private struct Check: Error, CustomStringConvertible {
  let description: String
  init(_ s: String) { description = s }
}
private func require(_ ok: Bool, _ message: String) throws { if !ok { throw Check(message) } }
private func pause(_ ms: Int) async throws { try await Task.sleep(for: .milliseconds(ms)) }

#if HANGAR_FIXTURE
// Host the test window's existing SwiftUI content in an isolated AppKit
// parent. No system focus is needed and the test target cannot open Verify.
@MainActor final class SignInTestWindow: NSWindow {
  var focusedForTest = false
  override var isKeyWindow: Bool { focusedForTest }

  static func hosting(_ original: NSWindow) throws -> SignInTestWindow {
    guard let view = original.contentView else { throw Check("Missing test content") }
    let window = SignInTestWindow(contentRect: view.bounds, styleMask: [.titled, .resizable],
                                  backing: .buffered, defer: false)
    original.orderOut(nil)
    original.contentView = nil
    window.contentView = view
    window.orderFront(nil)
    return window
  }
}
#endif

private final class Recording: NSObject, SCRecordingOutputDelegate, SCStreamOutput {
  private let context = CIContext()
  private var latest: CVPixelBuffer?
  func stream(
    _ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
    of type: SCStreamOutputType
  ) {
    if type == .screen, let image = sampleBuffer.imageBuffer { latest = image }
  }
  func image() throws -> CGImage {
    guard let latest else { throw Check("Missing window recording frame") }
    let ci = CIImage(cvPixelBuffer: latest)
    guard let image = context.createCGImage(ci, from: ci.extent) else {
      throw Check("Cannot read recording frame")
    }
    return image
  }
  var finished = false
  var failure: Error?
  func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) { finished = true }
  func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
    failure = error
  }
}

@MainActor private final class Driver {
  let lab: Lab
  let window: NSWindow
  let reduced: Bool
  var dropCommitMS: [Double] = []
  let output: URL
  init(_ lab: Lab, _ window: NSWindow, _ reduced: Bool, _ output: URL) {
    self.lab = lab
    self.window = window
    self.reduced = reduced
    self.output = output
  }
  var state: WorkspaceSnapshot { lab.profile.state }
  var order: [String] { state.rail.map(\.id) }
  var grid: PlacementView { get throws { try anchor(.grid) } }
  func anchor(_ key: PlacementAnchor) throws -> PlacementView {
    guard
      let view = lab.placement.anchors.allObjects.first(where: {
        $0.anchor == key && $0.window === window && !$0.isHiddenOrHasHiddenAncestor
      })
    else { throw Check("Missing anchor \(key)") }
    return view
  }
  func point(_ key: PlacementAnchor, x: CGFloat = 0.5, y: CGFloat = 0.5) throws -> CGPoint {
    let v = try anchor(key)
    return v.convert(CGPoint(x: v.bounds.width * x, y: v.bounds.height * y), to: nil)
  }
  func send(_ type: NSEvent.EventType, _ point: CGPoint) {
    let event = NSEvent.mouseEvent(
      with: type, location: point, modifierFlags: [],
      timestamp: ProcessInfo.processInfo.systemUptime,
      windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
      pressure: type == .leftMouseUp ? 0 : 1)!
    NSApp.postEvent(event, atStart: false)
  }
  func begin(_ id: String, to target: CGPoint, header: Bool = false) async throws {
    let start = try point(header ? .header(id) : .item(id))
    send(.leftMouseDown, start)
    try await pause(28)
    for i in 1...5 {
      send(
        .leftMouseDragged,
        CGPoint(
          x: start.x + (target.x - start.x) * CGFloat(i) / 5,
          y: start.y + (target.y - start.y) * CGFloat(i) / 5))
      try await pause(19)
    }
    try require(
      lab.placement.item == id, "Window did not begin drag of \(id) at \(start), target \(target)")
  }
  func drop(_ id: String, at target: CGPoint) async throws {
    try await begin(id, to: target)
    try await pause(240)
    // Measure from posting mouse-up until the first persisted workspace change is published.
    // The fixture's hold and settle intervals fall outside this measurement.
    let start = ProcessInfo.processInfo.systemUptime
    let observation = lab.profile.$state.dropFirst().prefix(1).sink { [weak self] _ in
      self?.dropCommitMS.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
    }
    send(.leftMouseUp, target)
    try await pause(260)
    observation.cancel()
  }
  func rails() async throws {
    let original = order
    let a = "fixture-0"
    let b = "fixture-1"
    let folder = "folder"
    let cf = state.connections.filter { $0.name == "Gmail" }
    try require(cf.count == 2 && cf[0].storeId != cf[1].storeId, "Duplicate account fixture")
    for edge in ["top", "right", "bottom", "left"] {
      lab.edit(.setPreference(section: "appearance", key: "railPosition", valueJson: "\"\(edge)\""))
      try await pause(320)
      let h = ["top", "bottom"].contains(edge)
      try await drop(a, at: point(.rail, x: h ? 0.94 : 0.5, y: h ? 0.5 : 0.92))
      try require(order.last == a, "First-to-last at \(edge): \(order)")
      try await drop(a, at: point(.item(b), x: h ? 0.12 : 0.5, y: h ? 0.5 : 0.12))
      try require(order == original, "Last-to-first at \(edge): \(order)")
      let destination = try point(.item(b), x: h ? 0.9 : 0.5, y: h ? 0.5 : 0.9)
      try await begin(a, to: destination)
      try await pause(250)
      // Follow the actual trailing half after the preceding slot has opened.
      let trailing = try point(.item(b), x: h ? 0.92 : 0.5, y: h ? 0.5 : 0.92)
      send(.leftMouseDragged, trailing)
      try await pause(240)
      try require(
        lab.placement.slot == .after(anchor: b),
        "Trailing half at \(edge): \(String(describing:lab.placement.slot))")
      let trailingEdge = try point(.item(b), x: h ? 1 : 0.5, y: h ? 0.5 : 1)
      let gap = CGPoint(x: trailingEdge.x + (h ? 12 : 0), y: trailingEdge.y - (h ? 0 : 12))
      send(.leftMouseDragged, gap)
      try await pause(230)
      send(.leftMouseDragged, gap)
      try await pause(30)
      try require(lab.placement.slot == .after(anchor: b), "Unstable insertion gap at \(edge)")
      send(.leftMouseUp, CGPoint(x: -80, y: -80))
      try await pause(260)
      try require(order == original && lab.placement.item == nil, "Outside release committed")
    }
    try await begin(a, to: point(.item(folder)))
    try await pause(240)
    let middle = try point(.item(folder))
    send(.leftMouseDragged, middle)
    try await pause(100)
    try require(
      lab.placement.slot == .into(folder: folder),
      "No filing preview at the middle of the folder: \(String(describing:lab.placement.slot))")
    send(.leftMouseUp, middle)
    try await pause(260)
    try require(state.rail.last?.services.last == a && !order.contains(a), "Folder filing")
    lab.command(.toggleFolder(folder: folder))
    try await pause(260)
    for edge in ["right", "top", "bottom", "left"] {
      lab.edit(.setPreference(section: "appearance", key: "railPosition", valueJson: "\"\(edge)\""))
      try await pause(280)
      let h = ["top", "bottom"].contains(edge)
      let scroll = try anchor(.item(b)).enclosingScrollView!
      let first = try anchor(.item(b))
      first.scrollToVisible(first.bounds)
      try await pause(100)
      let previous = scroll.contentView.bounds.origin
      let nearEnd = try point(.rail, x: h ? 0.99 : 0.4, y: h ? 0.5 : 0.99)
      try await begin(b, to: nearEnd)
      for _ in 0..<40 {
        if scroll.contentView.bounds.origin != previous { break }
        try await pause(50)
      }
      try require(
        scroll.contentView.bounds.origin != previous,
        "Overflow rail did not autoscroll at \(edge), key=\(window.isKeyWindow), "
          + "drag=\(lab.placement.item ?? "none"), clip=\(scroll.contentView.bounds), "
          + "document=\(scroll.documentView?.bounds ?? .zero)")
      let esc = NSEvent.keyEvent(
        with: .keyDown, location: nearEnd, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
        charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
      NSApp.postEvent(esc, atStart: false)
      try await pause(80)
      send(.leftMouseUp, nearEnd)
      try await pause(80)
      try require(lab.placement.item == nil && order.first == b, "Escape committed")
    }
    // Make the filed service visible, then drag it back across the folder boundary.
    let filed = try anchor(.item(a))
    filed.scrollToVisible(filed.bounds)
    try await pause(100)
    let start = try point(.item(a))
    send(.leftMouseDown, start)
    try await pause(35)
    send(.leftMouseDragged, CGPoint(x: start.x + 7, y: start.y))
    try await pause(80)
    let top = try anchor(.item(b))
    top.scrollToVisible(top.bounds)
    try await pause(120)
    let after = try point(.item(b), x: 0.5, y: 0.85)
    send(.leftMouseDragged, after)
    try await pause(240)
    send(.leftMouseUp, after)
    try await pause(260)
    try require(order == [b, a] + Array(original.dropFirst(2)), "Folder extraction: \(order)")
    lab.command(.toggleFolder(folder: folder))
    lab.edit(.setPreference(section: "appearance", key: "railPosition", valueJson: "\"top\""))
    try await pause(300)
    let edge = try point(.item(folder), x: 0.90)
    try await begin(b, to: edge)
    try await pause(250)
    send(.leftMouseDragged, try point(.item(folder), x: 0.55))
    try await pause(230)
    send(.leftMouseDragged, try point(.item(folder), x: 0.90))
    try await pause(50)
    try require(
      lab.placement.slot == .after(anchor: folder),
      "Folder edge did not select placement: \(String(describing:lab.placement.slot))")
    lab.command(.switch(workspace: "other"))
    try await pause(60)
    send(.leftMouseUp, edge)
    try await pause(60)
    lab.command(.switch(workspace: "test"))
    try await pause(280)
    try require(
      order == [b, a] + Array(original.dropFirst(2)), "Workspace switch committed a drag")
    print("Rail checks passed")
    fflush(stdout)
  }

  func panes() async throws {
    // Warm the five fixture documents and set drafts before recording their live transitions.
    for i in [1, 2, 3, 4, 0] {
      lab.command(.select(service: "fixture-\(i)"))
      try await pause(430)
    }
    print("Recording fixture panes")
    fflush(stdout)
    let frame = window.frame
    let streamContent = try await SCShareableContent.currentProcess
    guard
      let own = streamContent.windows.first(where: {
        $0.windowID == window.windowNumber && $0.owningApplication?.processID == getpid()
      })
    else { throw Check("Cannot record fixture window") }
    let filter = SCContentFilter(desktopIndependentWindow: own)
    let config = SCStreamConfiguration()
    config.width = Int(own.frame.width)
    config.height = Int(own.frame.height)
    config.ignoreShadowsSingleWindow = true
    config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
    config.showsCursor = false
    let stream = SCStream(filter: filter, configuration: config, delegate: nil)
    let recorder = Recording()
    let settings = SCRecordingOutputConfiguration()
    settings.outputURL = output.appendingPathComponent(reduced ? "reduced.mp4" : "standard.mp4")
    let recording = SCRecordingOutput(configuration: settings, delegate: recorder)
    try stream.addStreamOutput(recorder, type: .screen, sampleHandlerQueue: .main)
    try stream.addRecordingOutput(recording)
    try await stream.startCapture()
    try await pause(250)
    print("Recording started")
    fflush(stdout)
    let base = "fixture-0"
    func arrange(
      _ service: String, _ target: String, _ fx: CGFloat, _ fy: CGFloat, _ label: String?,
      header: Bool = false
    ) async throws {
      let g = try grid
      let layout = PaneGeometry(state, size: g.bounds.size, gutter: lab.workspaceGutter)
      let targetPane = state.panes.first(where: { $0.serviceId == target })!
      let rect = layout.frames[targetPane.id]!
      let p = g.convert(
        CGPoint(x: rect.minX + fx * rect.width, y: rect.minY + fy * rect.height), to: nil)
      guard let page = lab.sessions[target]?.page, let root = window.contentView,
        let hit = root.hitTest(root.superview!.convert(p, from: nil)),
        hit.isDescendant(of: page) || hit === page
      else { throw Check("Target is outside live Chromium: \(target) \(p)") }
      let previous = lab.sessions[service]?.page
      let before = state
      let unshaded = try recorder.image()
      try await begin(service, to: p, header: header)
      try await pause(260)
      guard let overlay = root.superview?.subviews.compactMap({ $0 as? PlacementHighlight }).first
      else {
        throw Check("Missing highlight")
      }
      let preview = overlay.destination.map { g.convert($0, from: overlay) }
      try require(
        (preview == nil && label == nil) || (preview != nil && overlay.label == label),
        "Unexpected preview for \(label ?? "invalid"): \(overlay.label), \(String(describing:preview))"
      )
      if let preview {
        let probe = g.convert(
          CGPoint(x: preview.minX + preview.width * 0.34, y: preview.minY + preview.height * 0.72),
          to: nil)
        func color(_ image: CGImage) throws -> NSColor {
          let pixel = CGRect(x: Int(probe.x), y: image.height - Int(probe.y), width: 1, height: 1)
          guard let crop = image.cropping(to: pixel),
            let color = NSBitmapImageRep(cgImage: crop).colorAt(x: 0, y: 0)?.usingColorSpace(.sRGB)
          else { throw Check("Cannot sample the preview") }
          return color
        }
        let a = try color(unshaded)
        let b = try color(recorder.image())
        let change =
          abs(a.redComponent - b.redComponent) + abs(a.greenComponent - b.greenComponent)
          + abs(a.blueComponent - b.blueComponent)
        try require(
          change > 0.04, "Preview was not painted over Chromium at \(probe), colors \(a) and \(b)")
      }
      send(.leftMouseUp, p)
      var samples = Set<Int>()
      for _ in 0..<26 {
        try await pause(10)
        try require(window.frame == frame, "Window moved during split")
        if let page = lab.sessions[service]?.page, page.window === window {
          samples.insert(Int(page.frame.width.rounded()) * 10000 + Int(page.frame.height.rounded()))
        }
      }
      guard let preview else {
        try require(before == state, "Invalid edge changed layout")
        return
      }
      let id = state.panes.first(where: { $0.serviceId == service })!.id
      let result = PaneGeometry(state, size: g.bounds.size, gutter: lab.workspaceGutter).frames[id]!
      try require(preview.equalTo(result), "Preview \(preview) differed from result \(result)")
      try require(lab.sessions[service]?.page === previous, "Recreated a browser during placement")
      if label?.hasPrefix("Split") == true {
        try require(
          reduced ? samples.count <= 2 : samples.count >= 3,
          "\(label!) observed \(samples.count) browser frame sizes, reduced \(reduced)")
      }
      // Compare the painted header and footer against actual Chromium NSView bounds in the window recording.
      try await pause(100)
      try checkMarkers(recorder.image())
      print(label ?? "invalid", service, target, "frame samples", samples.count)
      fflush(stdout)
    }
    try await arrange("fixture-1", base, 0.07, 0.5, "Split left")
    try await arrange("fixture-2", base, 0.93, 0.5, "Split right")
    try await arrange("fixture-3", base, 0.5, 0.16, "Split above")
    try await arrange("fixture-4", base, 0.93, 0.5, nil)
    try await arrange("fixture-1", base, 0.5, 0.9, "Split below", header: true)
    try await arrange("fixture-2", "fixture-3", 0.5, 0.5, "Swap")
    try await arrange("fixture-4", "fixture-3", 0.5, 0.5, "Replace")
    for _ in 0..<2 {
      try await arrange("fixture-1", base, 0.08, 0.5, "Split left")
      try await arrange("fixture-1", base, 0.5, 0.9, "Split below")
    }
    for _ in 0..<2 {
      let g = try grid
      let bar = PaneGeometry(state, size: g.bounds.size, gutter: lab.workspaceGutter).bars.first!
      let start = g.convert(CGPoint(x: bar.rect.midX, y: bar.rect.midY), to: nil)
      let before = state.splitTreeJson
      send(.leftMouseDown, start)
      try await pause(25)
      for i in 1...6 {
        send(
          .leftMouseDragged,
          CGPoint(
            x: start.x + (bar.verticalSplit ? 0 : CGFloat(i * 4)),
            y: start.y + (bar.verticalSplit ? CGFloat(i * 4) : 0)))
        try await pause(22)
      }
      send(
        .leftMouseUp,
        CGPoint(
          x: start.x + (bar.verticalSplit ? 0 : 24), y: start.y + (bar.verticalSplit ? 24 : 0)))
      try await pause(160)
      try require(
        before != state.splitTreeJson && window.frame == frame,
        "Divider drag did not resize custom branch")
      try checkMarkers(recorder.image())
    }
    try await stream.stopCapture()
    for _ in 0..<80 where !recorder.finished && recorder.failure == nil { try await pause(50) }
    try require(
      recorder.finished && recorder.failure == nil,
      "Window recording failed: \(String(describing:recorder.failure))")
  }

  func checkMarkers(_ image: CGImage) throws {
    let w = image.width
    let h = image.height
    let bitmap = CGContext(
      data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    bitmap.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    let px = bitmap.data!.assumingMemoryBound(to: UInt8.self)
    for p in state.panes {
      guard let view = lab.sessions[p.serviceId]?.page, view.window === window else {
        throw Check("Missing visible page")
      }
      let rect = view.convert(view.bounds, to: nil)
      let x = Int(rect.midX)
      let top = h - Int(rect.maxY)
      let bottom = h - Int(rect.minY)
      func matches(_ y: Int, _ header: Bool) -> Bool {
        guard (0..<w).contains(x), (0..<h).contains(y) else { return false }
        let n = (y * w + x) * 4
        let r = Int(px[n])
        let g = Int(px[n + 1])
        let b = Int(px[n + 2])
        return header ? g - max(r, b) > 95 : min(r, b) - g > 95
      }
      try require(
        matches(top + 3, true) && matches(bottom - 4, false),
        "Painted page edge missing for \(p.serviceId), expected header/footer at \(x),\(top),\(bottom) in \(w)x\(h)"
      )
    }
  }
}

@main private enum PlacementContract {
  // Only touch the generated profile while its browser is closed. Use the same
  // atomic commits and cleanup queue that the settings sheet uses.
  @MainActor private static func profileStep(_ action: String, _ home: String) throws {
    let root = URL(fileURLWithPath: home, isDirectory: true)
    let directory = try FileManager.default.url(for: .applicationSupportDirectory,
      in: .userDomainMask, appropriateFor: nil, create: false).appendingPathComponent(profileName)
    guard let canonical = realpath(directory.path, nil) else { throw Check("Missing profile") }
    defer { free(canonical) }
    try require(root.deletingLastPathComponent().path == "/private/tmp"
      && String(cString: canonical) == home + "/Library/Application Support/" + profileName
      && FileManager.default.fileExists(atPath: root.appendingPathComponent(".login-test").path),
      "Expected an isolated profile")
    let profile = try Profile()
    switch action {
    case "legacy":
      guard profile.savedLogins.count == 1, let login = profile.savedLogins.first,
        login.recovery, login.accountId == "personal", login.provider == "google",
        let id = UUID(uuidString: login.storeId)
      else { throw Check("Missing previous Google profile") }
      let orphans = try profile.orphanStores()
      try require(!orphans.contains(id), "Recovery candidate treated as unused")
      try profile.apply(.addService(catalogId: "gmail", name: "Previous Gmail", url: nil,
        account: .saved(storeId: login.storeId)))
      try require(profile.selected?.storeId == login.storeId && profile.savedLogins.isEmpty,
        "Previous browser profile was not reattached")
    case "hidden":
      try require(profile.savedLogins.isEmpty, "A missing or linked directory was offered for recovery")
    case "remove":
      try profile.apply(.edit(change: .removeService(service: "fixture-0")))
      try require(profile.savedLogins.isEmpty, "Calendar still uses this profile")
      try profile.apply(.edit(change: .removeService(service: "fixture-1")))
      try require(profile.savedLogins.count == 1, "Expected one inactive login")
    case "restore":
      guard let saved = profile.savedLogins.first else { throw Check("No saved login to restore") }
      try profile.apply(.addService(catalogId: "gmail", name: "Gmail", url: nil,
        account: .saved(storeId: saved.storeId)))
      try require(profile.savedLogins.isEmpty && profile.selected?.storeId == saved.storeId,
        "Restoration did not reattach the selected browser store")
    case "forget":
      guard let item = profile.state.connections.first(where: { $0.catalogId == "gmail" })
      else { throw Check("Missing restored Gmail") }
      try profile.apply(.edit(change: .removeService(service: item.id)))
      guard let saved = profile.savedLogins.first else { throw Check("Missing login to forget") }
      try profile.forgetLogin(saved)
      try require(profile.savedLogins.isEmpty, "Forgotten login still offered")
    default: throw Check("Unknown profile action")
    }
  }

  @MainActor static func main() {
    let env = ProcessInfo.processInfo.environment
    guard let path = env["PLACEMENT_OUTPUT"], let mode = env["PLACEMENT_MODE"],
      env["CFFIXED_USER_HOME"]?.hasPrefix("/private/tmp/hg-") == true
    else { exit(2) }
    if let action = env["PROFILE_TEST"], let home = env["CFFIXED_USER_HOME"] {
      do { try profileStep(action, home) }
      catch { print("Profile check failed", error); exit(1) }
      return
    }
    let reduced = mode == "reduced"
    // Scope the system accessibility reading to this fixture process.
    let method = class_getInstanceMethod(
      NSWorkspace.self, #selector(getter: NSWorkspace.accessibilityDisplayShouldReduceMotion))!
    let read: @convention(block) (AnyObject) -> Bool = { _ in reduced }
    method_setImplementation(method, imp_implementationWithBlock(read))
    if env["PANE_CONTROLS"] == "contrast" {
      let getter = class_getInstanceMethod(NSWorkspace.self, #selector(getter: NSWorkspace.accessibilityDisplayShouldIncreaseContrast))!
      let enabled: @convention(block) (AnyObject) -> Bool = { _ in true }
      method_setImplementation(getter, imp_implementationWithBlock(enabled))
    }
    if env["PANE_CONTROLS"] != nil && reduced {
      for selector in [#selector(getter: NSWorkspace.accessibilityDisplayShouldReduceTransparency),
          #selector(getter: NSWorkspace.accessibilityDisplayShouldIncreaseContrast)] {
        let method = class_getInstanceMethod(NSWorkspace.self, selector)!
        method_setImplementation(method, imp_implementationWithBlock(read))
      }
    }
    // Fixture accounts never need the user to unlock a Keychain item.
    SecKeychainSetUserInteractionAllowed(false)
    if env["WORKFLOW_TEST_BROWSER_HANDOFF"] == "1", env["WORKFLOW_INPUT"] == "1",
      let handoff = class_getInstanceMethod(NSWorkspace.self, #selector(NSWorkspace.open(_:))) {
      let record = URL(fileURLWithPath: path).appendingPathComponent("browser-handoff")
      let capture: @convention(block) (NSWorkspace, NSURL) -> Bool = { _, url in
        guard let value = url.absoluteString else { return false }
        let previous = (try? String(contentsOf: record, encoding: .utf8)) ?? ""
        return (try? (previous + value + "\n").write(to: record, atomically: true, encoding: .utf8)) != nil
      }
      method_setImplementation(handoff, imp_implementationWithBlock(capture))
    }
    HGPrepareApplication()
    if env["WORKFLOW_INPUT"] != "1" {
      // These synthetic drag and pane-control sequences never use a wheel or arrow key.
      // Ignore those inputs in the disposable fixture so they cannot scroll its documents.
      _ = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .keyDown]) { event in
        if event.type == .scrollWheel || (123...126).contains(event.keyCode) { return nil }
        return event
      }
    }
    Task { @MainActor in
      do {
        for attempt in 0..<300 {
          if attempt % 25 == 5 { Lab.running?.showWindow() }
          if let lab = Lab.running, let window = lab.active?.page?.window {
            if env["WORKFLOW_INPUT"] == "1" {
              #if HANGAR_FIXTURE
                let window = try env["HANGAR_SIGNIN_WINDOW_TEST"] == "1"
                  ? SignInTestWindow.hosting(window) : window
              #endif
              let driver = PaneControlsContract(lab: lab, window: window, output: URL(fileURLWithPath: path), mode: "workflow")
              try await driver.driveWorkflows()
              return
            }
            lab.showWindow()
            window.setContentSize(CGSize(width: 940, height: 660))
            window.level = .floating
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            window.orderFrontRegardless()
            try await pause(550)
            let driver = Driver(lab, window, reduced, URL(fileURLWithPath: path))
            if let appearance = env["PANE_CONTROLS"] {
              if env["PLACEMENT_RESTART"] != nil {
                try require(driver.state.panes.count == 4 && driver.state.customSplit, "Lost restored layout")
              } else {
                try await PaneControlsContract(lab: lab, window: window,
                  output: URL(fileURLWithPath: path), mode: appearance).run()
              }
            } else if env["PLACEMENT_RESTART"] != nil {
              try require(
                driver.order == [
                  "fixture-1", "fixture-0", "fixture-2", "fixture-3", "fixture-4", "folder",
                ] && driver.state.customSplit
                  && driver.state.panes.count == 4, "Lost placement on relaunch")
            } else {
              try await driver.rails()
              if env["PLACEMENT_SIDEBAR_ONLY"] != "1" { try await driver.panes() }
              try JSONEncoder().encode(driver.dropCommitMS).write(
                to: URL(fileURLWithPath: path).appendingPathComponent(mode + "-drop-commit-ms.json"))
            }
            NSApp.terminate(nil)
            return
          }
          try await pause(100)
        }
        throw Check(
          "Fixture window never became ready: \(Lab.running?.problem ?? "no reported error"), active \(Lab.running?.active?.connection.id ?? "nil"), windows \(NSApp.windows.map(\.title))"
        )
      } catch {
        FileHandle.standardError.write(Data("PLACEMENT FAILURE: \(error)\n".utf8))
        exit(1)
      }
    }
    HangarApp.main()
  }
}
