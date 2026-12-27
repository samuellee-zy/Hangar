import SwiftUI

struct SplitTarget: Identifiable {
  let workspace: String
  let pane: Pane
  var id: String { pane.id }
}

struct SplitPicker: View {
  let lab: Lab
  @ObservedObject var profile: Profile
  let target: SplitTarget
  @ViewState private var service = ""
  @ViewState private var edge = SplitEdge.right
  @ViewState private var proposal: Proposal?

  private struct Proposal {
    let base: Workspace
    let action: WorkspaceCommand
    let next: Workspace
    let snapshot: WorkspaceSnapshot
  }

  private var action: WorkspaceCommand {
    .arrange(action: .split(pane: target.id, service: service, edge: edge))
  }

  private var choices: [BrowserConnection] {
    let members = Set(profile.state.rail.flatMap(\.services))
    return profile.state.connections.filter {
      members.contains($0.id) && $0.id != target.pane.serviceId
    }
  }
  private func available(_ id: String) -> Bool {
    profile.state.panes.count < 4 || profile.state.panes.contains { $0.serviceId == id }
  }

  var body: some View {
    let state = profile.state
    let name = state.connections.first { $0.id == target.pane.serviceId }?.paneLabel ?? "Pane"
    let moving = state.panes.contains { $0.serviceId == service }
    let selectedName = choices.first { $0.id == service }?.paneLabel ?? "connection"
    let confirmTitle: LocalizedStringKey = moving ? "Move Pane" : "Open in Split View"
    let verb = moving ? "Move" : "Open"
    let confirmLabel = "\(verb) \(selectedName), \(edge.title.lowercased()) of \(name)"
    VStack(alignment: .leading, spacing: 12) {
      Text("Split View with " + name).font(WorkspaceStyle.titleFont).lineLimit(2)
      if choices.isEmpty {
        Text("Add another connection to this workspace to split the pane.")
      } else {
        Picker("Connection", selection: $service) {
          ForEach(choices, id: \.id) { c in
            Text(c.paneLabel).tag(c.id).disabled(!available(c.id))
          }
        }
        if state.panes.count == 4 {
          Text("Four panes are open. Choose an open connection to move it.")
            .font(.callout).foregroundStyle(.secondary)
        }
        Picker("Placement", selection: $edge) {
          ForEach(SplitEdge.directions, id: \.self) { Text($0.title).tag($0) }
        }.pickerStyle(.segmented).labelsHidden()
        if let preview = proposal?.snapshot {
          GeometryReader { area in
            let frames = PaneGeometry(preview, size: area.size, gutter: 4).frames
            ZStack(alignment: .topLeading) {
              ForEach(preview.panes, id: \.id) { p in
                if let rect = frames[p.id] {
                  let selected = p.serviceId == service
                  Rectangle().fill(WorkspaceStyle.panel)
                    .overlay {
                      if let c = state.connections.first(where: { $0.id == p.serviceId }) {
                        ViewThatFits {
                          Text(c.paneLabel)
                          HStack(spacing: 3) {
                            ServiceIcon(slug: c.icon).frame(width: 20, height: 20)
                            Text(c.accountLabel).fixedSize()
                          }
                          VStack(spacing: 3) {
                            ServiceIcon(slug: c.icon).frame(width: 20, height: 20)
                            Text(state.railIdentities[c.id]?.mark ?? c.accountMark)
                          }

                        }.font(.caption.weight(.medium)).lineLimit(1).padding(3)
                          .selectionTick(selected)
                      }
                    }
                    .frame(width: rect.width, height: rect.height).clipped()
                    .position(x: rect.midX, y: rect.midY)
                }
              }
            }
          }.frame(height: 110).background(WorkspaceStyle.divider)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Destination for " + selectedName)
            .accessibilityValue(edge.title + " of " + name)
        }
      }
      HStack {
        Spacer()
        Button("Cancel") { lab.splitTarget = nil }.keyboardShortcut(.cancelAction)
        Button(confirmTitle, action: confirm)
          .keyboardShortcut(.defaultAction).disabled(proposal == nil)
          .accessibilityIdentifier("confirm-split")
          .accessibilityLabel(confirmLabel)
      }
    }
    .padding(20).frame(width: 360).workspaceSheet()
    .onAppear {
      selectAvailable()
      refreshProposal()
    }
    .onChange(of: action) { refreshProposal() }
    .onChange(of: ObjectIdentifier(profile.core)) {
      if target.workspace != state.activeId || !state.panes.contains(target.pane) {
        lab.splitTarget = nil
      } else if !choices.contains(where: { $0.id == service && available(service) }) {
        selectAvailable()
      }
      refreshProposal()
    }
  }

  private func refreshProposal() {
    let base = profile.core
    let command = action
    guard profile.state.activeId == target.workspace, profile.state.panes.contains(target.pane),
      choices.contains(where: { $0.id == service && available(service) }),
      let next = try? base.applying(command: command), let snapshot = try? next.snapshot()
    else {
      proposal = nil
      return
    }
    proposal = Proposal(base: base, action: command, next: next, snapshot: snapshot)
  }

  private func confirm() {
    // A default-button keyboard action can outlive the render that registered it.
    // Read the current preview at activation, including its exact pane IDs and dividers.
    guard let proposal, proposal.base === profile.core, proposal.action == action else {
      refreshProposal()
      return
    }
    do {
      try lab.apply(proposal.action, prepared: proposal.next)
      lab.splitTarget = nil
    } catch { lab.problem = error.localizedDescription }
  }

  private func selectAvailable() {
    let open = Set(profile.state.panes.map(\.serviceId))
    service =
      (choices.first { !open.contains($0.id) && available($0.id) }
      ?? choices.first { available($0.id) })?.id ?? ""
  }
}

extension BrowserConnection {
  var paneLabel: String { name + " · " + accountLabel }
}

extension SplitEdge {
  fileprivate static let directions: [Self] = [.left, .right, .top, .bottom]
  fileprivate var title: String {
    switch self {
    case .left: "Left"
    case .right: "Right"
    case .top: "Above"
    case .bottom: "Below"
    }
  }
}
