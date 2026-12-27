import SwiftUI

/// Keep the changing selection out of the other rows. Drag placement observes
/// its own state so a normal switch only changes the old and new buttons.
struct WorkspaceRailButton: View {
  let lab: Lab
  let c: BrowserConnection
  let accountMark: RailIdentity?
  let image: NSImage?
  let count: Int
  let playing: Bool
  let selected: Bool
  let compact: Bool
  let horizontal: Bool
  let showRailLabels: Bool
  let compactDensity: Bool
  let folders: [RailGroup]
  let destinations: [WorkspaceName]

  @ViewBuilder private var serviceGlyph: some View {
    if let image {
      Image(nsImage: image).resizable().scaledToFit().frame(width: 20, height: 20)
    } else {
      ServiceIcon(slug: c.icon)
    }
  }

  private func railLabel(_ connection: BrowserConnection, _ identity: RailIdentity?) -> some View {
    ViewThatFits(in: .horizontal) {
      Text(identity?.label ?? connection.name).fixedSize()
      Text(identity?.mark ?? connection.initials).lineLimit(1)
    }
  }

  private func railButtonWidth(compact: Bool) -> CGFloat? {
    guard horizontal else { return nil }
    if !compact { return compactDensity ? 132 : 148 }
    if showRailLabels { return 104 }
    return compactDensity ? 34 : 40
  }

  var body: some View {
    let horizontalLabel = horizontal && (showRailLabels || accountMark != nil)
    let accountLabel = accountMark?.label ?? c.accountLabel
    let identity = c.name + " · " + accountLabel
    let status = [count > 0 ? "\(count) unread" : nil, c.muted ? "Muted" : nil, playing ? "Playing" : nil]
      .compactMap { $0 }.joined(separator: ", ")
    return Button {
      lab.command(.select(service: c.id))
    } label: {
      HStack(spacing: compact ? 4 : 8) {
        VStack(spacing: 1) {
          serviceGlyph
            .railIconAnchor(selected: selected)
            .overlay(alignment: .topTrailing) {
              if count > 0 {
                Text(count > 99 ? "99+" : String(count))
                  .font(.system(size: 8, weight: .bold).monospacedDigit())
                  .padding(.horizontal, 2).background(WorkspaceStyle.panel, in: Capsule())
                  .fixedSize().offset(x: 8, y: -3)
              }
            }
            .overlay(alignment: .bottomLeading) {
              if c.muted || playing {
                Image(systemName: c.muted ? "speaker.slash.fill" : "waveform")
                  .font(.system(size: 9)).background(WorkspaceStyle.panel, in: Circle())
                  .offset(x: -4, y: 2)
              }
            }
          if compact && !horizontal && (showRailLabels || accountMark != nil) {
            railLabel(c, accountMark).font(.system(size: 10, weight: .medium)).foregroundStyle(WorkspaceStyle.detail)
              .lineLimit(1).truncationMode(.middle)
          }
        }.frame(width: compact && !horizontal ? 40 : 28)
        if !compact {
          VStack(alignment: .leading, spacing: 1) {
            Text(c.name).font(.callout.weight(.medium))
            Text(accountLabel).font(.caption).foregroundStyle(WorkspaceStyle.detail)
          }.lineLimit(1)
        } else if horizontalLabel {
          railLabel(c, accountMark).font(.caption).lineLimit(1)
        }
      }
      .padding(.horizontal, compact ? 0 : 6)
      .frame(width: compact && horizontalLabel ? 104 : railButtonWidth(compact: compact), alignment: compact ? .center : .leading)
      .frame(maxWidth: horizontal ? nil : .infinity, alignment: compact ? .center : .leading)
      .frame(height: horizontal ? (compact ? 34 : 42) : (compactDensity ? 34 : 40))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain).help(identity)
    .accessibilityLabel(identity)
    .accessibilityValue(status)
    .accessibilityAddTraits(selected ? .isSelected : [])
    .railAnchor(c.id, selected: selected ? c.id : nil)
    .modifier(
      RailPlacement(lab: lab, placement: lab.placement, id: c.id, horizontal: horizontal) {
        lab.command(.select(service: c.id))
      }
    )
    .contextMenu {
      Button("Open in new pane") { lab.arrange(.open(service: c.id, beside: nil, before: false)) }
      Button("Open") { lab.command(.select(service: c.id)) }
      Menu("Move to folder") {
        Button("Top level") { lab.edit(.fileService(service: c.id, folder: nil)) }
        ForEach(folders, id: \.id) { folder in
          Button(folder.name ?? "Folder") {
            lab.edit(.fileService(service: c.id, folder: folder.id))
          }
        }
      }
      Menu("Move to workspace") {
        ForEach(destinations, id: \.id) { w in
          Button(w.name) { lab.edit(.moveService(service: c.id, workspace: w.id)) }
        }
      }
      Button("Duplicate with new account") {
        lab.command(.duplicate(service: c.id, reuseAccount: false))
      }
      Button("Duplicate using this login") {
        lab.command(.duplicate(service: c.id, reuseAccount: true))
      }
      Button(c.muted ? "Unmute playback" : "Mute playback") {
        lab.command(.setMute(service: c.id, muted: !c.muted))
      }
    }
  }
}
