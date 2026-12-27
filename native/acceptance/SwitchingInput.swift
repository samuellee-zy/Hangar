import AppKit
import ApplicationServices

/// The release driver and the in-process AppKit fixture read the same accessibility tree
/// and send the same keys to the disposable window.
@MainActor enum SwitchingInput {
  struct Key {
    let code: UInt16
    let characters: String
    let flags: NSEvent.ModifierFlags
  }

  static func keys(_ action: String) -> [Key]? {
    switch action {
    case "add": return [Key(code: 45, characters: "n", flags: .command)]
    case "all": return [Key(code: 0, characters: "a", flags: .command)]
    case "open": return [Key(code: 40, characters: "k", flags: .command)]
    case "previous": return [Key(code: 48, characters: "\t", flags: .control)]
    case "daily": return [Key(code: 18, characters: "1", flags: [.command, .option])]
    case "projects": return [Key(code: 19, characters: "2", flags: [.command, .option])]
    case "enter": return [Key(code: 36, characters: "\r", flags: [])]
    case "escape": return [Key(code: 53, characters: "\u{1b}", flags: [])]
    case "down": return [Key(code: 125, characters: "\u{f701}", flags: .function)]
    default:
      guard action.hasPrefix("type ") else { return nil }
      return action.dropFirst(5).map { Key(code: 0, characters: String($0), flags: []) }
    }
  }

  static func inspect(pid: pid_t, press label: String? = nil) throws -> String {
    func attribute(_ element: AXUIElement, _ key: String) -> AnyObject? {
      var value: CFTypeRef?
      guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
      return value
    }
    var query: String?
    var rows: [[String: String]] = []
    var seen = Set<String>()
    var button: AXUIElement?
    func walk(_ element: AXUIElement, depth: Int) {
      let role = attribute(element, kAXRoleAttribute) as? String
      guard depth < 28, role != "AXWebArea" else { return }
      if let label, role == "AXButton", attribute(element, kAXDescriptionAttribute) as? String == label {
        button = element
      }
      if let id = attribute(element, kAXIdentifierAttribute) as? String {
        if id == "switcher-search" { query = attribute(element, kAXValueAttribute) as? String ?? "" }
        if id.hasPrefix("connection-"), seen.insert(id).inserted {
          let label = attribute(element, kAXDescriptionAttribute) as? String
            ?? attribute(element, kAXTitleAttribute) as? String ?? ""
          rows.append(["id": id, "label": label])
        }
      }
      for child in attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
        walk(child, depth: depth + 1)
      }
    }
    let root = AXUIElementCreateApplication(pid)
    for window in attribute(root, kAXWindowsAttribute) as? [AXUIElement] ?? [] {
      walk(window, depth: 0)
    }
    if label != nil {
      guard let button, AXUIElementPerformAction(button, kAXPressAction as CFString) == .success else { return "absent" }
      return "pressed"
    }
    var result: [String: Any] = ["open": query != nil, "rows": rows]
    if let query { result["query"] = query }
    return String(decoding: try JSONSerialization.data(withJSONObject: result), as: UTF8.self)
  }

  static func perform(_ action: String, window: NSWindow) throws -> String {
    if action == "snapshot" { return try inspect(pid: getpid()) }
    if action.hasPrefix("press ") { return try inspect(pid: getpid(), press: String(action.dropFirst(6))) }
    guard let keys = keys(action) else { throw CocoaError(.validationMissingMandatoryProperty) }
    let target = window.attachedSheet ?? window
    for key in keys {
      for type in [NSEvent.EventType.keyDown, .keyUp] {
        guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: key.flags,
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: target.windowNumber,
          context: nil, characters: key.characters, charactersIgnoringModifiers: key.characters,
          isARepeat: false, keyCode: key.code) else { throw CocoaError(.coderInvalidValue) }
        NSApp.postEvent(event, atStart: false)
      }
    }
    return "sent"
  }
}

#if SWITCHING_EXTERNAL
  @main private enum SwitchingDriver {
    @MainActor static func main() throws {
      let args = Array(CommandLine.arguments.dropFirst())
      guard args.count == 3, let pid = Int32(args[0]), let app = NSRunningApplication(processIdentifier: pid),
        app.bundleURL?.resolvingSymlinksInPath() == URL(fileURLWithPath: args[1], isDirectory: true).resolvingSymlinksInPath(),
        AXIsProcessTrusted(), CGPreflightPostEventAccess() else {
        FileHandle.standardError.write(Data("External fixture input requires macOS Accessibility access. Use --in-process for the AppKit fixture.\n".utf8))
        exit(2)
      }
      if args[2] == "prepare" {
        let root = AXUIElementCreateApplication(pid)
        app.activate()
        _ = AXUIElementSetAttributeValue(root, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(root, kAXWindowsAttribute as CFString, &value) == .success,
          let window = (value as? [AXUIElement])?.first {
          _ = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        }
        // Let the provider page report actual keyboard focus after the raise.
        print("Requested workspace focus")
        return
      }
      if args[2] == "snapshot" { print(try SwitchingInput.inspect(pid: pid)); return }
      if args[2].hasPrefix("press ") {
        print(try SwitchingInput.inspect(pid: pid, press: String(args[2].dropFirst(6))))
        return
      }
      guard let keys = SwitchingInput.keys(args[2]) else { exit(2) }
      for key in keys {
        for down in [true, false] {
          guard let event = CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: down) else { exit(3) }
          event.flags = CGEventFlags(rawValue: UInt64(key.flags.rawValue))
          if args[2].hasPrefix("type ") {
            let units = Array(key.characters.utf16)
            event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
          }
          event.postToPid(pid)
          usleep(12_000)
        }
      }
      print("sent")
    }
  }
#endif
