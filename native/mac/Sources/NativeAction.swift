// Used by the Mac menus, palette and keyboard settings. Persisted overrides use the stable id.
struct NativeAction: Identifiable {
  let id: String
  let label: String
  let defaultChord: String
  let menu: String?

  // The shared catalog spells the platform modifier "mod". AppKit sends
  // "meta" for Command. An empty per-connection override leaves all keys to Hangar.
  static func websiteOwns(_ key: String, in shortcuts: [String]) -> Bool {
    if shortcuts.contains(key) { return true }
    guard key.hasPrefix("meta+") else { return false }
    return shortcuts.contains("mod+" + key.dropFirst("meta+".count))
  }

  static let splitTitle = "Open in Split View…"
  static let defaults: [NativeAction] = [
    .init(id: "inbox", label: "Unified chats", defaultChord: "shift+meta+i", menu: "view"),
    .init(id: "settings", label: "Settings…", defaultChord: "meta+,", menu: "app"),
    .init(id: "shortcuts", label: "Keyboard shortcuts", defaultChord: "meta+/", menu: "help"),
    .init(id: "add-connection", label: "Add connection…", defaultChord: "meta+n", menu: "file"),
    .init(id: "print", label: "Print…", defaultChord: "meta+p", menu: "file"),
    .init(id: "close-pane", label: "Close pane", defaultChord: "meta+w", menu: "file"),
    .init(id: "reopen-pane", label: "Reopen closed pane", defaultChord: "shift+meta+t", menu: "file"),
    .init(id: "palette", label: "Command palette", defaultChord: "meta+k", menu: "view"),
    .init(id: "find", label: "Find in page…", defaultChord: "meta+f", menu: "view"),
    .init(id: "zoom-in", label: "Zoom in", defaultChord: "meta+=", menu: "view"),
    .init(id: "zoom-out", label: "Zoom out", defaultChord: "meta+-", menu: "view"),
    .init(id: "zoom-reset", label: "Actual size", defaultChord: "meta+0", menu: "view"),
    .init(id: "split", label: splitTitle, defaultChord: "meta+\\", menu: "view"),
    .init(id: "maximise-pane", label: "Maximise pane", defaultChord: "shift+meta+enter", menu: "view"),
    .init(id: "focus-prev-pane", label: "Focus previous pane", defaultChord: "alt+meta+arrowleft", menu: "view"),
    .init(id: "focus-next-pane", label: "Focus next pane", defaultChord: "alt+meta+arrowright", menu: "view"),
    .init(id: "move-pane-left", label: "Move pane left", defaultChord: "alt+shift+meta+arrowleft", menu: "view"),
    .init(id: "move-pane-right", label: "Move pane right", defaultChord: "alt+shift+meta+arrowright", menu: "view"),
    .init(id: "widen-pane", label: "Widen pane", defaultChord: "ctrl+meta+arrowright", menu: "view"),
    .init(id: "narrow-pane", label: "Narrow pane", defaultChord: "ctrl+meta+arrowleft", menu: "view"),
    .init(id: "layout-shape", label: "Switch between side by side and one large pane", defaultChord: "", menu: "view"),
    .init(id: "equal-widths", label: "Make panes equal size", defaultChord: "", menu: "view"),
    .init(id: "back", label: "Back", defaultChord: "meta+[", menu: "view"),
    .init(id: "forward", label: "Forward", defaultChord: "meta+]", menu: "view"),
    .init(id: "reload", label: "Reload page", defaultChord: "meta+r", menu: "view"),
    .init(id: "hard-reload", label: "Reload page, ignoring the cache", defaultChord: "shift+meta+r", menu: "view"),
    .init(id: "next-unread", label: "Next service with unread", defaultChord: "shift+meta+u", menu: "go"),
    .init(id: "previous-service", label: "Previous service", defaultChord: "ctrl+tab", menu: "go"),
    .init(id: "mark-all-read", label: "Mark all as read", defaultChord: "", menu: "go"),
    .init(id: "activity", label: "Recent notifications and downloads…", defaultChord: "shift+meta+j", menu: "go"),
    .init(id: "sleep-others", label: "Sleep background services", defaultChord: "", menu: "view"),
  ]
  #if NATIVE_RELEASE
    static let available = defaults + [
      NativeAction(id: "toggle-muse", label: "Toggle Muse", defaultChord: "", menu: nil)
    ]
  #else
    static let available = defaults
  #endif
}
