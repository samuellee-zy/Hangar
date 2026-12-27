import AppKit
import SwiftUI

enum SwitcherTarget: Hashable {
  case connection(workspace: String, service: String)
  case command(String)
  case add(String)
}

private struct SwitcherRow: Identifiable {
  let id: SwitcherTarget
  let section: String
  let title: String
  let workspace: String
  var accountLabel: String? = nil
  let connection: BrowserConnection?
  let relevance: Int
  let recency: Int

  var spoken: String { workspace.isEmpty ? title : title + ", " + workspace }
  var identifier: String {
    switch id {
    case .connection(let w, let s): "connection-" + w + "-" + s
    case .command(let command): "command-" + command
    case .add: "switcher-add"
    }
  }
}

struct ConnectionSwitcher: View {
  @ObservedObject var lab: Lab
  @ObservedObject var profile: Profile
  @ViewState private var query = ""
  @ViewState private var highlighted: SwitcherTarget?

  private func matches(_ fields: [String], words: [Substring]) -> Bool {
    words.allSatisfy { word in fields.contains { $0.localizedStandardContains(String(word)) } }
  }

  private var rows: [SwitcherRow] {
    let words = query.split(whereSeparator: \.isWhitespace)
    let normalized = words.map { $0.lowercased() }.sorted()
    let suggestion = profile.connectionCatalog?.exactChoice(query)
    let state = profile.state
    let spaces = state.workspaces.filter { $0.id == state.activeId } + state.workspaces.filter { $0.id != state.activeId }
    let byID = Dictionary(uniqueKeysWithValues: state.connections.map { ($0.id, $0) })
    let current = profile.selected?.id
    let ranks = Dictionary(uniqueKeysWithValues: lab.recent.filter { $0 != current }.enumerated().map { ($1, $0) })
    var seen = Set<String>()
    var rows: [SwitcherRow] = []
    for space in spaces {
      let identities = WorkspaceSnapshot.identities(for: state.connections, members: Set(space.services))
      for id in space.services {
        guard let c = byID[id] else { continue }
        let label = identities[id]?.label ?? c.accountLabel
        let terms = words.isEmpty ? [] : profile.connectionCatalog?.terms(for: c) ?? [c.catalogId]
        let exactApp = suggestion?.custom == false && suggestion?.id == c.catalogId
        guard exactApp || matches([c.name, label, space.name] + terms, words: words) else { continue }
        let rank = ranks[id] ?? Int.max
        // A connection may appear in several imported workspaces. Recents opens the current one first.
        if words.isEmpty && !seen.insert(id).inserted { continue }
        let section = words.isEmpty && rank < Int.max ? "Recent" : "Connections"
        let identityWords = (c.name + " " + c.accountLabel).lowercased().split(whereSeparator: \.isWhitespace)
        let exact = !words.isEmpty && (exactApp || normalized == identityWords.map(String.init).sorted()
          || ([c.name] + terms).contains { $0.localizedCaseInsensitiveCompare(query) == .orderedSame })
        let inIdentity = matches([c.name, c.accountLabel], words: words)
        rows.append(SwitcherRow(id: .connection(workspace: space.id, service: id), section: section,
          title: c.name + " · " + label, workspace: space.name, accountLabel: label, connection: c, relevance: exact ? 0 : inIdentity ? 1 : 2, recency: rank))
      }
    }
    rows.sort {
      ($0.relevance, $0.recency) < ($1.relevance, $1.recency)
    }
    if let app = suggestion, app.custom ? rows.isEmpty : !rows.contains(where: { $0.connection?.catalogId == app.id }) {
      let add = SwitcherRow(id: .add(query), section: "Connections", title: app.custom ? "Add website…" : "Add " + app.name + "…",
        workspace: app.host, connection: nil, relevance: 0, recency: Int.max)
      rows.insert(add, at: rows.firstIndex { $0.relevance > 0 } ?? rows.endIndex)
    }
    for action in lab.commands where action.id != "palette"
      && (words.isEmpty ? action.id == "toggle-muse" : matches([action.label], words: words)) {
      rows.append(SwitcherRow(id: .command(action.id), section: "Commands", title: action.label,
        workspace: "", connection: nil, relevance: 0, recency: 0))
    }
    return rows
  }

  var body: some View {
    let results = rows
    let selected = highlighted.flatMap { key in results.first { $0.id == key } } ?? results.first
    VStack(spacing: 0) {
      HStack(spacing: 10) {
        SwitcherSearch(text: $query, move: { delta in
          guard !results.isEmpty else { return }
          let index = results.firstIndex { $0.id == selected?.id } ?? 0
          let next = results[min(max(0, index + delta), results.count - 1)]
          highlighted = next.id
          if NSWorkspace.shared.isVoiceOverEnabled, let window = NSApp.keyWindow {
            NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [
              .announcement: next.spoken, .priority: NSAccessibilityPriorityLevel.high.rawValue])
          }
        }, submit: { if let selected { lab.chooseInSwitcher(selected.id) } },
           cancel: { lab.palette = false })
        Button("Close") { lab.palette = false }.keyboardShortcut(.cancelAction)
      }.padding(12).workspaceRule()
      if results.isEmpty {
        ContentUnavailableView {
          Label("No matches", systemImage: "magnifyingglass")
        } description: {
          Text("Try another name or search for a new app.")
        } actions: {
          Button("Add connection…") { lab.chooseInSwitcher(.add(query)) }
            .accessibilityIdentifier("switcher-add")
        }
      } else {
        ScrollViewReader { proxy in
          ScrollView {
            VStack(alignment: .leading, spacing: 2) {
              ForEach(Array(results.enumerated()), id: \.element.id) { index, row in
                if index == 0 || results[index - 1].section != row.section {
                  Text(row.section).font(.caption.weight(.semibold)).foregroundStyle(WorkspaceStyle.detail)
                    .padding(.leading, 8).padding(.top, 8).accessibilityAddTraits(.isHeader)
                }
                Button { lab.chooseInSwitcher(row.id) } label: {
                  HStack(spacing: 9) {
                    if let c = row.connection {
                      if let image = profile.icon(for: c) {
                        Image(nsImage: image).resizable().scaledToFit().frame(width: 20, height: 20)
                      } else { ServiceIcon(slug: c.icon) }
                      ConnectionTitle(connection: c, accountLabel: row.accountLabel)
                    } else {
                      Image(systemName: row.section == "Commands" ? "command" : "plus").frame(width: 20)
                      Text(row.title).font(.callout)
                    }
                    Spacer(minLength: 6)
                    Text(row.workspace).font(.caption).foregroundStyle(WorkspaceStyle.detail).lineLimit(1)
                    Image(systemName: "return").font(.caption).foregroundStyle(WorkspaceStyle.selection)
                      .opacity(row.id == selected?.id ? 1 : 0).accessibilityHidden(true)
                  }.padding(.horizontal, 8).frame(height: 32).contentShape(Rectangle())
                }.buttonStyle(.plain)
                  .background(row.id == selected?.id ? WorkspaceStyle.selection.opacity(0.14) : .clear,
                              in: RoundedRectangle(cornerRadius: 5))
                  .id(row.id).accessibilityLabel(row.spoken).accessibilityIdentifier(row.identifier)
                  .accessibilityAddTraits(row.id == selected?.id ? .isSelected : [])
              }
            }.padding(.horizontal, 8).padding(.bottom, 10)
          }.onChange(of: selected?.id) { if let selected { proxy.scrollTo(selected.id) } }
        }
      }
      Spacer(minLength: 0)
    }.frame(minWidth: 360, idealWidth: 450, maxWidth: 480, minHeight: 310, idealHeight: 360)
      .workspaceSheet().onChange(of: query) { highlighted = nil }
  }
}

// Handle navigation in the field editor so the insertion point stays in the query.
struct SwitcherSearch: NSViewRepresentable {
  @Binding var text: String
  let move: (Int) -> Void
  let submit: () -> Void
  let cancel: () -> Void
  var placeholder = "Find an app, account or command"
  var label = "Find a connection or command"
  var identifier = "switcher-search"

  final class Coordinator: NSObject, NSSearchFieldDelegate {
    var owner: SwitcherSearch
    init(_ owner: SwitcherSearch) { self.owner = owner }
    func controlTextDidChange(_ note: Notification) {
      if let field = note.object as? NSSearchField { owner.text = field.stringValue }
    }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
      guard !textView.hasMarkedText() else { return false }
      switch selector {
      case #selector(NSResponder.moveDown(_:)): owner.move(1)
      case #selector(NSResponder.moveUp(_:)): owner.move(-1)
      case #selector(NSResponder.insertNewline(_:)): owner.submit()
      case #selector(NSResponder.cancelOperation(_:)): owner.cancel()
      default: return false
      }
      return true
    }
  }

  final class SearchField: NSSearchField {
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      guard let window else { return }
      window.initialFirstResponder = self
      DispatchQueue.main.async { [weak self, weak window] in
        guard let self, let window, self.window === window else { return }
        window.makeFirstResponder(self)
      }
    }
  }

  func makeCoordinator() -> Coordinator { Coordinator(self) }
  func makeNSView(context: Context) -> NSSearchField {
    let field = SearchField()
    field.delegate = context.coordinator
    field.placeholderString = placeholder
    field.setAccessibilityLabel(label)
    field.setAccessibilityIdentifier(identifier)
    field.setAccessibilityHelp(identifier == "add-search"
      ? "Use the arrow keys to select an app. Choose a login if needed, then press Return."
      : "Use the arrow keys to select a result and Return to open it.")
    field.setContentHuggingPriority(.defaultLow, for: .horizontal)
    return field
  }
  func updateNSView(_ field: NSSearchField, context: Context) {
    context.coordinator.owner = self
    if field.stringValue != text { field.stringValue = text }
  }
}
