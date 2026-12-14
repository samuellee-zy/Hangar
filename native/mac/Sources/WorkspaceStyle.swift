import AppKit
import Combine
import SwiftUI

enum WorkspaceStyle {
  private static func color(_ name: String, light: UInt32, dark: UInt32,
                            highLight: UInt32? = nil, highDark: UInt32? = nil) -> NSColor {
    NSColor(name: .init(name)) { appearance in
      let value: UInt32
      switch appearance.bestMatch(from: [.accessibilityHighContrastDarkAqua,
                                         .accessibilityHighContrastAqua, .darkAqua, .aqua]) {
      case .accessibilityHighContrastDarkAqua: value = highDark ?? dark
      case .accessibilityHighContrastAqua: value = highLight ?? light
      // SwiftUI may resolve an AppKit color against ordinary Aqua while macOS
      // Increase Contrast is enabled, including windows with an explicit theme.
      case .darkAqua: value = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? highDark ?? dark : dark
      default: value = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? highLight ?? light : light
      }
      return NSColor(srgbRed: CGFloat(value >> 16) / 255,
                     green: CGFloat((value >> 8) & 255) / 255, blue: CGFloat(value & 255) / 255, alpha: 1)
    }
  }

  static let windowColor = color("Workspace", light: 0xF5F3EE, dark: 0x202022)
  static let selectionColor = color("Selection", light: 0x536914, dark: 0xBAEC47,
                                    highLight: 0x354908, highDark: 0xD6FF70)
  static let surface = Color(nsColor: windowColor)
  static let panel = Color(nsColor: color("Panel", light: 0xFBFAF6, dark: 0x29292B))
  static let divider = Color(nsColor: color("Divider", light: 0xDAD7CE, dark: 0x343436,
                                           highLight: 0x8B887F, highDark: 0x747477))
  static let selection = Color(nsColor: selectionColor)
  static let detail = Color(nsColor: color("Detail", light: 0x474740, dark: 0xCECEC7,
                                          highLight: 0x20201D, highDark: 0xF2F2ED))
  static let titleFont = Font.title2.weight(.semibold)
}

struct RailIdentity {
  let label: String
  let mark: String
}

extension BrowserConnection {
  var accountMark: String {
    let words = accountLabel.split(whereSeparator: \.isWhitespace)
    if let last = words.last, last.allSatisfy(\.isNumber) { return String(last) }
    return words.first?.prefix(1).uppercased() ?? ""
  }
}

extension WorkspaceSnapshot {
  var railIdentities: [String: RailIdentity] {
    Self.identities(for: connections, members: Set(rail.flatMap(\.services)))
  }

  static func identities(for connections: [BrowserConnection], members: Set<String>) -> [String: RailIdentity] {
    let groups = Dictionary(grouping: connections.filter { members.contains($0.id) }) {
      $0.icon.isEmpty ? (URL(string: $0.startUrl)?.host ?? $0.catalogId) : $0.icon
    }
    var result: [String: RailIdentity] = [:]
    for group in groups.values where group.count > 1 {
      var seen = Set<String>()
      let accounts = group.filter { seen.insert($0.accountId).inserted }.sorted { $0.accountId < $1.accountId }
      let distinct = Set(accounts.map(\.accountMark)).count == accounts.count && accounts.allSatisfy { $0.accountMark.count <= 3 }
      let labels = Dictionary(grouping: accounts, by: { $0.accountLabel.lowercased() })
      var identities: [String: RailIdentity] = [:]
      for (index, c) in accounts.enumerated() {
        let mark = distinct && !c.accountMark.isEmpty ? c.accountMark : String(index + 1)
        let duplicate = (labels[c.accountLabel.lowercased()]?.count ?? 0) > 1
        identities[c.accountId] = RailIdentity(label: duplicate ? c.accountLabel + " " + mark : c.accountLabel, mark: mark)
      }
      for c in group { result[c.id] = identities[c.accountId] }
    }
    return result
  }
}

extension Profile {
  var workspaceColorScheme: ColorScheme? {
    switch preference("appearance", "theme", fallback: "system") {
    case "light": return .light
    case "dark": return .dark
    default: return nil
    }
  }
}

private struct WorkspaceSearchField: ViewModifier {
  @FocusState private var focused: Bool

  func body(content: Content) -> some View {
    content.textFieldStyle(.plain).focused($focused).padding(4)
      .overlay {
        if focused {
          RoundedRectangle(cornerRadius: 3).strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 2)
            .allowsHitTesting(false).accessibilityHidden(true)
        }
      }
  }
}

extension View {
  func workspaceSearchField() -> some View { modifier(WorkspaceSearchField()) }

  func workspaceSheet() -> some View {
    scrollContentBackground(.hidden)
      .background(WorkspaceStyle.surface)
      .presentationBackground(WorkspaceStyle.surface)
      .tint(WorkspaceStyle.selection)
  }

  func selectionTick(_ selected: Bool) -> some View {
    padding(.leading, 10).overlay(alignment: .leading) {
      Rectangle().fill(selected ? WorkspaceStyle.selection : .clear).frame(width: 3, height: 14)
        .allowsHitTesting(false).accessibilityHidden(true)
    }
  }

  func workspaceRule() -> some View {
    overlay(alignment: .bottom) {
      Rectangle().fill(WorkspaceStyle.divider).frame(height: 1)
        .allowsHitTesting(false).accessibilityHidden(true)
    }
  }
}

struct ConnectionTitle: View {
  let connection: BrowserConnection
  var accountLabel: String? = nil
  var body: some View {
    let service = Text(verbatim: connection.name).fontWeight(.medium)
    let account = Text(verbatim: accountLabel ?? connection.accountLabel).foregroundStyle(WorkspaceStyle.detail)
    Text("\(service) · \(account)").font(.callout).lineLimit(1)
  }
}

private final class PinButton: NSButton {
  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    if state == .on {
      WorkspaceStyle.selectionColor.setFill()
      NSRect(x: bounds.midX - 10, y: isFlipped ? bounds.maxY - 3 : bounds.minY,
             width: 20, height: 3).fill()
    }
  }
}

/// Keep the pin accessible both on the toolbar and in its overflow menu.
final class PopoutToolbar: NSToolbar, NSToolbarDelegate {
  private weak var owner: NSWindow?
  private let pin = NSToolbarItem(itemIdentifier: .init("pin-popout"))
  private let button = PinButton()
  private let overflow = NSMenuItem()
  private var theme: AnyCancellable?

  init(window: NSWindow) {
    owner = window
    super.init(identifier: "hangar-popout")
    delegate = self
    button.setButtonType(.toggle)
    button.title = "Keep on Top"
    button.imagePosition = .imageLeading
    button.isBordered = false
    button.target = self
    button.action = #selector(togglePin)
    pin.label = button.title
    pin.view = button
    overflow.title = button.title
    overflow.target = self
    overflow.action = #selector(togglePin)
    pin.menuFormRepresentation = overflow
    displayMode = .iconOnly
    window.titlebarAppearsTransparent = true
    window.backgroundColor = WorkspaceStyle.windowColor
    window.toolbarStyle = .unifiedCompact
    window.toolbar = self
    if let profile = Lab.running?.profile {
      theme = profile.$state.map { [weak profile] _ in profile?.workspaceColorScheme }
        .removeDuplicates().sink { [weak window] scheme in
          switch scheme {
          case .light: window?.appearance = NSAppearance(named: .aqua)
          case .dark: window?.appearance = NSAppearance(named: .darkAqua)
          default: window?.appearance = nil
          }
        }
    }
    updatePin()
  }

  func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
    [.flexibleSpace, pin.itemIdentifier]
  }
  func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
    toolbarDefaultItemIdentifiers(toolbar)
  }
  func toolbar(
    _ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
    willBeInsertedIntoToolbar flag: Bool
  ) -> NSToolbarItem? {
    id == pin.itemIdentifier ? pin : nil
  }
  @objc private func togglePin() {
    guard let owner else { return }
    owner.level = owner.level == .floating ? .normal : .floating
    updatePin()
  }
  private func updatePin() {
    let on = owner?.level == .floating
    button.image = NSImage(systemSymbolName: on ? "pin.fill" : "pin", accessibilityDescription: nil)
    button.state = on ? .on : .off
    button.contentTintColor = .labelColor
    button.setAccessibilityValue(on ? "On" : "Off")
    overflow.state = on ? .on : .off
  }
}
