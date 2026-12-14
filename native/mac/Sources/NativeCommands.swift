import AppKit
import SwiftUI

struct NativeAction: Decodable, Identifiable {
  static let splitTitle = "Open in Split View…"
  static let muse = NativeAction(id: "toggle-muse", catalogLabel: "Toggle Muse", defaultChord: "", menu: nil)
  let id: String
  private let catalogLabel: String
  let defaultChord: String
  let menu: String?

  var label: String { id == "split" ? Self.splitTitle : catalogLabel }
  private enum CodingKeys: String, CodingKey {
    case id, defaultChord, menu
    case catalogLabel = "label"
  }
}
extension Lab {
  func chord(for action: NativeAction) -> String {
    let overrides: [String: String] = profile.preference("keyboard", "bindings", fallback: [:])
    return overrides[action.id]
      ?? (overrides.values.contains(action.defaultChord) ? "" : action.defaultChord)
  }
  func installKeyboard() {
    struct Schema: Decodable { let actions: [NativeAction] }
    if let data = try? bundledText("schema", "json").data(using: .utf8),
      let schema = try? JSONDecoder().decode(Schema.self, from: data)
    {
      commands = schema.actions
      #if NATIVE_RELEASE
        commands.append(.muse)
      #endif
    }
    #if NATIVE_RELEASE
      if keyboardMonitor == nil {
        keyboardMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) {
          [weak self] event in
          guard let self else { return event }
          if let pane = self.sessions.values.first(where: { $0.popout(event.window) != nil }) {
            guard event.window?.attachedSheet == nil, let key = Self.key(event),
              !pane.connection.passthrough.contains(key),
              let action = self.commands.first(where: { self.chord(for: $0) == key }),
              self.performPopoutAction(action.id, window: event.window)
            else { return event }
            return nil
          }
          guard event.window?.identifier?.rawValue == "workspace" || event.window?.title == labName,
            event.window?.attachedSheet == nil,
            self.splitTarget == nil && !self.palette && !self.settingsOpen && !self.chatsOpen && !self.activityOpen,
            let key = Self.key(event)
          else { return event }
          if !self.muse.wantsFocus && self.active?.connection.passthrough.contains(key) == true { return event }
          if let action = self.commands.first(where: { self.chord(for: $0) == key }) {
            self.performAction(action.id)
            return nil
          }
          if self.muse.wantsFocus { return event }
          let parts = key.components(separatedBy: "+")
          if let number = Int(parts.last ?? ""), (1...9).contains(number) {
            if parts.dropLast() == ["meta"],
              let id = self.profile.state.rail.flatMap(\.services).dropFirst(number - 1).first
            {
              self.openService(id)
              return nil
            }
            if parts.dropLast() == ["alt", "meta"],
              let ws = self.profile.state.workspaces.dropFirst(number - 1).first
            {
              self.command(.switch(workspace: ws.id))
              return nil
            }
          }
          return event
        }
      }
    #endif
  }
  static func key(_ event: NSEvent) -> String? {
    let flags = event.modifierFlags
    guard flags.contains(.command) || flags.contains(.control) else { return nil }
    let special: [UInt16: String] = [
      36: "enter", 48: "tab", 123: "arrowleft", 124: "arrowright", 125: "arrowdown", 126: "arrowup",
    ]
    guard
      let raw = special[event.keyCode] ?? event.characters(byApplyingModifiers: [])?.lowercased(),
      !raw.isEmpty
    else { return nil }
    let mods: [(NSEvent.ModifierFlags, String)] = [
      (.control, "ctrl"), (.option, "alt"), (.shift, "shift"), (.command, "meta"),
    ]
    return (mods.compactMap { flags.contains($0.0) ? $0.1 : nil } + [raw]).joined(separator: "+")
  }
  #if CEF_COMPARISON
    func auxiliaryPage(in window: NSWindow?) -> HGChromiumView? {
      if let page = sessions.values.compactMap({ $0.popout(window) }).first { return page }
      #if NATIVE_RELEASE
        if muse.isOpen && muse.wantsFocus && muse.page?.window === window { return muse.page }
      #endif
      return nil
    }
    private func performPopoutAction(_ id: String, window: NSWindow?) -> Bool {
      guard let page = auxiliaryPage(in: window) else { return false }
      let pane = sessions.values.first { $0.popout(window) != nil }
      switch id {
      case "back": page.goBack()
      case "forward": page.goForward()
      case "reload": page.reload()
      case "hard-reload": page.reloadIgnoringCache()
      case "print": page.printPage()
      case "close-pane":
        #if NATIVE_RELEASE
          if page === muse.page { toggleMuse(); return true }
        #endif
        window?.performClose(nil)
      case "find":
        let alert = NSAlert()
        alert.messageText = "Find in " + (pane?.connection.paneLabel ?? "Muse")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 250, height: 24))
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: "Find")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { page.findText(field.stringValue) }
      case "zoom-in", "zoom-out", "zoom-reset":
        let zoom = page.pageZoom > 0 ? page.pageZoom : 1
        page.pageZoom = id == "zoom-reset" ? 1 : min(5, max(0.25, zoom + (id == "zoom-in" ? 0.1 : -0.1)))
      case "reopen-pane", "maximise-pane", "move-pane-left", "move-pane-right",
           "layout-shape", "equal-widths", "widen-pane", "narrow-pane", "split", "sleep-others",
           "focus-prev-pane", "focus-next-pane", "previous-service", "next-unread", "mark-all-read":
        break
      default: return false
      }
      return true
    }
  #endif
  func performAction(_ id: String) {
    #if CEF_COMPARISON
      if performPopoutAction(id, window: NSApp.keyWindow) { return }
    #endif
    switch id {
    case "settings", "add-connection", "shortcuts":
      settingsSection =
        id == "shortcuts" ? "Shortcuts" : id == "add-connection" ? "Connections" : "Appearance"
      settingsOpen = true
    #if NATIVE_RELEASE
      case "toggle-muse": toggleMuse()
    #endif
    case "inbox": chatsOpen = true
    case "palette": palette = true
    case "activity": activityOpen = true
    case "find": find = true
    case "split":
      if let focus = profile.state.panes.first(where: { $0.id == profile.state.focused }) {
        chooseSplit(focus)
      }
    case "close-pane":
      if profile.state.panes.count == 1 {
        NSApp.keyWindow?.performClose(nil)
      } else if let id = profile.state.focused {
        arrange(.close(pane: id))
      }
    case "reopen-pane": arrange(.reopen)
    case "maximise-pane": arrange(.maximise)
    case "focus-prev-pane", "focus-next-pane":
      arrange(.cycle(delta: id == "focus-prev-pane" ? -1 : 1))
    case "move-pane-left", "move-pane-right": moveFocused(id == "move-pane-left" ? -1 : 1)
    case "layout-shape": arrange(.toggleShape)
    case "equal-widths": arrange(.resetSizes)
    case "widen-pane", "narrow-pane":
      let s = profile.state
      let n = s.panes.count
      guard n > 1, !s.maximised, let i = s.panes.firstIndex(where: { $0.id == s.focused }) else {
        return
      }
      if s.customSplit, let focus = s.focused, let json = s.splitTreeJson,
        let tree = try? JSONDecoder().decode(PaneTree.self, from: Data(json.utf8)),
        let fork = tree.widthDivider(for: focus)
      {
        let width = max(1, Double(active?.page?.bounds.width ?? 480))
        let available = width / (fork.first ? fork.ratio : 1 - fork.ratio)
        let delta = (id == "widen-pane" ? 48.0 : -48.0) * (fork.first ? 1 : -1)
        let minimum = min(280 / available, 1 / 3.0)
        let next = max(minimum, min(1 - minimum, fork.ratio + delta / available))
        arrange(.resizeSplit(path: fork.path, ratio: next))
        return
      }
      guard !s.customSplit else { return }
      let stacked = s.shape == "main-stack"
      let count = stacked || n == 4 ? 2 : n
      let col = stacked ? min(i, 1) : n == 4 ? i % 2 : i
      let other = col == count - 1 ? col - 1 : col + 1
      let width = Double(active?.page?.bounds.width ?? 480)
      let stored =
        s.weights.count == count && s.weights.allSatisfy({ $0 > 0 })
        ? s.weights : Array(repeating: 1.0, count: count)
      var weights = stored.map { $0 * max(1, width) / stored[col] }
      let floor = min(280, (weights[col] + weights[other]) / 3)
      let delta =
        id == "widen-pane" ? min(48, weights[other] - floor) : -min(48, weights[col] - floor)
      weights[col] += delta
      weights[other] -= delta
      arrange(.resize(rows: false, weights: weights))
    case "back": active?.page?.goBack()
    case "forward": active?.page?.goForward()
    case "reload", "hard-reload":
      #if CEF_COMPARISON
        if id == "hard-reload" { active?.page?.reloadIgnoringCache() } else { active?.retry() }
      #else
        active?.retry()
      #endif
    case "print":
      #if CEF_COMPARISON
        active?.page?.printPage()
      #endif
    case "zoom-in", "zoom-out", "zoom-reset":
      if let c = active?.connection {
        command(
          .setZoom(
            service: c.id,
            zoom: id == "zoom-reset"
              ? 1 : min(5, max(0.25, c.zoom + (id == "zoom-in" ? 0.1 : -0.1)))))
      }
    case "previous-service": previousService()
    case "next-unread":
      if let c = profile.state.connections.first(where: { connector.counts[$0.id, default: 0] > 0 })
      {
        openService(c.id)
      }
    case "mark-all-read": for id in Array(connector.counts.keys) { connector.markViewed(id) }
    case "sleep-others":
      let visible = Set(profile.state.panes.map(\.serviceId))
      for (id, pane) in sessions where !visible.contains(id) && !pane.connection.keepRunning {
        Task {
          try? await pane.sleep {
            !self.profile.state.panes.contains { $0.serviceId == id } && !pane.connection.keepRunning
          }
        }
      }
    default: break
    }
  }
}
struct WorkspaceMenus: Commands {
  @ObservedObject var lab: Lab
  @ObservedObject private var profile: Profile

  init(lab: Lab) {
    self.lab = lab
    profile = lab.profile
  }
  var body: some Commands {
    CommandGroup(replacing: .appSettings) { Button("Settings…") { lab.performAction("settings") } }
    CommandGroup(after: .newItem) {
      actionItems("file")
      Button("Export configuration…") {
        do { try lab.profile.export() } catch { lab.problem = error.localizedDescription }
      }
      Button("Import configuration…") { lab.importWorkspace() }
    }
    CommandGroup(after: .toolbar) {
      actionItems("view")
      Button("Keep Only This Pane") {
        if let focus = profile.state.focused { lab.arrange(.keepOnly(pane: focus)) }
      }.disabled(profile.state.panes.count < 2)
      if profile.state.canRestoreLayout {
        Button("Restore Previous Layout") { lab.arrange(.reopen) }
      }
      #if CEF_COMPARISON
        Button("Open page developer tools") {
          let window = NSApp.keyWindow
          let view = lab.auxiliaryPage(in: window) ?? lab.active?.page
          view?.showDeveloperTools()
        }
      #endif
    }
    CommandMenu("Go") {
      ForEach(profile.state.rail.flatMap(\.services), id: \.self) { id in
        if let c = profile.state.connections.first(where: { $0.id == id }) {
          Button(c.name + " · " + c.accountLabel) {
            lab.showWindow()
            lab.openService(id)
          }
        }
      }
      Menu("Workspaces") {
        ForEach(profile.state.workspaces, id: \.id) { ws in
          Button(ws.name) {
            lab.showWindow()
            lab.command(.switch(workspace: ws.id))
          }
        }
      }
      actionItems("go")
    }
    CommandGroup(after: .windowList) { Button("Show Hangar") { lab.showWindow() } }
    CommandGroup(after: .help) {
      actionItems("help")
      Button("Show activity log") {
        lab.showWindow()
        lab.activityOpen = true
      }
    }
  }
  @ViewBuilder private func actionItems(_ menu: String) -> some View {
    ForEach(lab.commands.filter { $0.menu == menu }) { item in
      Button(
        item.id == "maximise-pane" && profile.state.maximised ? "Show All Panes" : item.label
      ) { lab.performAction(item.id) }
    }
  }
}
