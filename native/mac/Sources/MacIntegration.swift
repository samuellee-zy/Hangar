import AppKit
import Carbon

@MainActor final class MacIntegration {
  private var hotKey: EventHotKeyRef?
  private var handler: EventHandlerRef?
  private var registered = ""
  private weak var lab: Lab?
  private(set) var shortcutStatus = "Off"
  func update(_ owner: Lab) {
    lab = owner
    let value = owner.profile.preference("behaviour", "globalShortcut", fallback: "")
    if registered != value {
      register(value)
      registered = value
    }
    #if CEF_COMPARISON
      let languages = owner.profile.preference(
        "behaviour", "spellcheckLanguages", fallback: ["en-US"])
      if languages != lastLanguages {
        HGConfigureSpelling(languages)
        lastLanguages = languages
      }
      struct Proxy: Decodable {
        let mode: String
        let host: String
        let port: Int
      }
      let proxy = owner.profile.preference(
        "network", "proxy", fallback: Proxy(mode: "system", host: "", port: 0))
      let signature = proxy.mode + "/" + proxy.host + "/" + String(proxy.port)
      if lastProxy != signature {
        HGConfigureProxy(proxy.mode, proxy.host, proxy.port)
        lastProxy = signature
      }
    #endif
    #if NATIVE_RELEASE
      do { try login(owner.profile) } catch { owner.problem = error.localizedDescription }
    #endif
  }
  private var lastLanguages: [String]?
  private var lastProxy = ""
  private func register(_ raw: String) {
    if let hotKey {
      UnregisterEventHotKey(hotKey)
      self.hotKey = nil
    }
    if raw.isEmpty {
      shortcutStatus = "Off"
      return
    }
    let parts = raw.lowercased().split(separator: "+").map(String.init)
    let keys: [String: UInt32] = [
      "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11,
      "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21,
      "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31,
      "u": 32, "[": 33, "i": 34, "p": 35, "return": 36, "l": 37, "j": 38, "k": 40, "n": 45, "m": 46,
      "space": 49, "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98,
      "f8": 100, "f9": 101, "f10": 109, "f11": 103, "f12": 111,
    ]
    guard let last = parts.last, let code = keys[last] else {
      shortcutStatus = "Invalid shortcut"
      return
    }
    var flags: UInt32 = 0
    for part in parts.dropLast() {
      switch part {
      case "command", "cmd", "meta", "commandorcontrol", "cmdorctrl": flags |= UInt32(cmdKey)
      case "option", "alt": flags |= UInt32(optionKey)
      case "control", "ctrl": flags |= UInt32(controlKey)
      case "shift": flags |= UInt32(shiftKey)
      default:
        shortcutStatus = "Invalid shortcut"
        return
      }
    }
    guard flags != 0 || last.hasPrefix("f") && last.count > 1 else {
      shortcutStatus = "Add a modifier"
      return
    }
    if handler == nil {
      var event = EventTypeSpec(
        eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
      let ref = Unmanaged.passUnretained(self).toOpaque()
      let status = InstallEventHandler(
        GetApplicationEventTarget(),
        { _, _, raw in
          guard let raw else { return OSStatus(eventNotHandledErr) }
          MainActor.assumeIsolated {
            let object = Unmanaged<MacIntegration>.fromOpaque(raw).takeUnretainedValue()
            if NSApp.isActive, NSApp.keyWindow?.isVisible == true {
              NSApp.hide(nil)
            } else {
              object.lab?.showWindow()
            }
          }
          return noErr
        }, 1, &event, ref, &handler)
      guard status == noErr else {
        shortcutStatus = "Unavailable"
        return
      }
    }
    let key = EventHotKeyID(signature: 0x4847_5253, id: 1)
    let result = RegisterEventHotKey(code, flags, key, GetApplicationEventTarget(), 0, &hotKey)
    shortcutStatus = result == noErr ? "Active" : "Already in use"
  }
  private func login(_ profile: Profile) throws {
    guard Bundle.main.bundleURL.standardizedFileURL.path == "/Applications/Hangar.app",
      Bundle.main.bundleIdentifier == "dev.hangar.mac",
      let executable = Bundle.main.executablePath
    else { return }
    let fm = FileManager.default
    let choice = profile.directory.deletingLastPathComponent().appendingPathComponent(
      "Hangar Cutover/login-choice.json")
    if fm.fileExists(atPath: choice.path) {
      let enabled = try JSONDecoder().decode(Bool.self, from: Data(contentsOf: choice))
      try profile.apply(
        .edit(
          change: .setPreference(
            section: "behaviour", key: "launchAtLogin", valueJson: enabled ? "true" : "false")))
      try fm.removeItem(at: choice)
    }
    let dir = fm.homeDirectoryForCurrentUser.appendingPathComponent(
      "Library/LaunchAgents", isDirectory: true)
    let file = dir.appendingPathComponent("dev.hangar.mac.plist")
    guard profile.preference("behaviour", "launchAtLogin", fallback: false) else {
      if fm.fileExists(atPath: file.path) { try fm.removeItem(at: file) }
      return
    }
    var job: [String: Any] = [
      "Label": "dev.hangar.mac", "AssociatedBundleIdentifiers": ["dev.hangar.mac"],
      "ProgramArguments": [executable], "RunAtLoad": true, "ThrottleInterval": 30,
    ]
    if profile.preference("behaviour", "relaunchOnCrash", fallback: false) {
      job["KeepAlive"] = ["SuccessfulExit": false]
    }
    let data = try PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0)
    if (try? Data(contentsOf: file)) != data {
      try fm.createDirectory(at: dir, withIntermediateDirectories: true)
      try data.write(to: file, options: .atomic)
    }
  }
}
