import AppKit
import ApplicationServices

// Only send events to the disposable fixture process selected by its parent runner.
let args = Array(CommandLine.arguments.dropFirst())
guard args.count == 3, let pid = Int32(args[0]),
  let app = NSRunningApplication(processIdentifier: pid),
  app.bundleURL?.standardizedFileURL == URL(fileURLWithPath: args[1], isDirectory: true).standardizedFileURL,
  CGPreflightPostEventAccess() else { exit(2) }
if !app.isActive {
  _ = app.activate(options: [.activateIgnoringOtherApps])
  RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.12))
}
let root = AXUIElementCreateApplication(pid)
func attribute(_ node: AXUIElement, _ key: String) -> AnyObject? {
  var result: CFTypeRef?
  guard AXUIElementCopyAttributeValue(node, key as CFString, &result) == .success else { return nil }
  return result
}
var windows: [AXUIElement] = []
var status = AXError.noValue
for _ in 0..<15 where windows.isEmpty {
  var value: CFTypeRef?
  status = AXUIElementCopyAttributeValue(root, kAXWindowsAttribute as CFString, &value)
  windows = value as? [AXUIElement] ?? []
  if windows.isEmpty { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.08)) }
}
let displayed = (CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
  as? [[String: Any]] ?? []).filter { $0[kCGWindowOwnerPID as String] as? Int32 == pid && $0[kCGWindowLayer as String] as? Int == 0 }
if args[2].hasPrefix("back-state-") || args[2].hasPrefix("back-press-") {
  let identifier = "back-" + String(args[2].dropFirst("back-state-".count))
  func find(_ node: AXUIElement, depth: Int) -> AXUIElement? {
    if attribute(node, kAXIdentifierAttribute) as? String == identifier { return node }
    guard depth < 22, attribute(node, kAXRoleAttribute) as? String != "AXWebArea" else { return nil }
    for child in attribute(node, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
      if let hit = find(child, depth: depth + 1) { return hit }
    }
    return nil
  }
  guard let button = windows.compactMap({ find($0, depth: 0) }).first else {
    if args[2].hasPrefix("back-press-") { exit(3) }
    print("absent"); exit(0)
  }
  if args[2].hasPrefix("back-state-") {
    print(attribute(button, kAXEnabledAttribute) as? Bool == true ? "enabled" : "disabled")
  } else if AXUIElementPerformAction(button, kAXPressAction as CFString) != .success { exit(4) }
  exit(0)
}
// Find a control in this fixture process, including Chromium-owned prompts.
if ["find ", "press ", "decrement ", "controls"].contains(where: { args[2].hasPrefix($0) }) {
  let query = args[2].split(separator: " ", maxSplits: 1).dropFirst().first.map(String.init)
  var labels: [String] = []
  func search(_ node: AXUIElement, depth: Int) -> AXUIElement? {
    guard depth < 28 else { return nil }
    let role = attribute(node, kAXRoleAttribute) as? String ?? ""
    let names = [kAXTitleAttribute, kAXDescriptionAttribute, kAXIdentifierAttribute, kAXValueAttribute]
      .compactMap { attribute(node, $0) as? String }.filter { !$0.isEmpty }
    if let query, names.contains(where: { $0.caseInsensitiveCompare(query) == .orderedSame }) { return node }
    if query == nil, ["AXButton", "AXLink", "AXStaticText", "AXRadioButton"].contains(role),
       let name = names.first { labels.append(name) }
    for child in attribute(node, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
      if let match = search(child, depth: depth + 1) { return match }
    }
    return nil
  }
  for window in windows {
    if let match = search(window, depth: 0) {
      if args[2].hasPrefix("decrement "), AXUIElementPerformAction(match, kAXDecrementAction as CFString) != .success {
        print("unavailable")
      } else if args[2].hasPrefix("press "), AXUIElementPerformAction(match, kAXPressAction as CFString) != .success {
        print("unavailable")
      } else { print("found") }
      exit(0)
    }
  }
  print(query == nil ? labels.joined(separator: "\n") : "absent")
  exit(0)
}
switch args[2] {
case "summary":
  print("Fixture Accessibility:", AXIsProcessTrusted(), status.rawValue, "windows:", windows.count, "fixture CG windows:", displayed.compactMap { $0[kCGWindowName as String] as? String }, "active:", app.isActive, "hidden:", app.isHidden)
case "forms":
  let titles = windows.compactMap { attribute($0, kAXTitleAttribute) as? String }
  let visible = displayed.compactMap { $0[kCGWindowName as String] as? String }
  print(max(titles.filter { $0.hasPrefix("Google Forms · ") }.count,
            visible.filter { $0.hasPrefix("Google Forms · ") }.count))
case "close-form", "close-call", "close-teams":
  func matches(_ title: String) -> Bool {
    if args[2] == "close-form" { return title.hasPrefix("Google Forms · ") }
    return title.contains(args[2] == "close-teams" ? "Fixture Teams Call" : "Fixture Huddle")
  }
  if let window = windows.first(where: { matches(attribute($0, kAXTitleAttribute) as? String ?? "") }),
     let button = attribute(window, kAXCloseButtonAttribute) {
    guard AXUIElementPerformAction(button as! AXUIElement, kAXPressAction as CFString) == .success else { exit(4) }
  } else {
    // Chromium-created windows can be visible before their accessibility tree is available.
    let titles = displayed.compactMap { $0[kCGWindowName as String] as? String }.filter { !$0.isEmpty }
    guard let front = titles.first, matches(front) else { exit(3) }
    for down in [true,false] {
      let event = CGEvent(keyboardEventSource: nil, virtualKey: 13, keyDown: down)
      event?.flags = .maskCommand
      event?.postToPid(pid)
      usleep(30_000)
    }
  }
case "command-w":
  for down in [true, false] {
    let event = CGEvent(keyboardEventSource: nil, virtualKey: 13, keyDown: down)
    event?.flags = .maskCommand
    event?.postToPid(pid)
    usleep(30_000)
  }
  print("found")
case "enter", "escape":
  let code: CGKeyCode = args[2] == "enter" ? 36 : 53
  for down in [true, false] {
    CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)?.postToPid(pid)
    usleep(30_000)
  }
default: exit(2)
}
