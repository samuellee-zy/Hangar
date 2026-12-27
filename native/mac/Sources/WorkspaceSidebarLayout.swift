import SwiftUI

private struct RailSelection: PreferenceKey {
  struct Anchors {
    var item: Anchor<CGRect>?
    var icon: Anchor<CGRect>?
  }
  static let defaultValue = Anchors()
  static func reduce(value: inout Anchors, nextValue: () -> Anchors) {
    let next = nextValue()
    value.item = next.item ?? value.item
    value.icon = next.icon ?? value.icon
  }
}

extension View {
  func railIconAnchor(selected: Bool) -> some View {
    anchorPreference(key: RailSelection.self, value: .bounds) { .init(icon: selected ? $0 : nil) }
  }

  func railAnchor(_ id: String, selected: String?) -> some View {
    transformAnchorPreference(key: RailSelection.self, value: .bounds) { value, bounds in
      if id == selected { value.item = bounds }
    }.id(id)
  }
}

/// Resolve the active button inside the scrolling content so the mark scrolls with its icon.
struct WorkspaceRailItems<Items: View>: View {
  let horizontal: Bool
  let edge: Edge
  let selected: String?
  let compact: Bool
  let caption: String?
  let color: Color
  @ViewBuilder let items: () -> Items
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  init(horizontal: Bool, edge: Edge = .leading, selected: String? = nil, compact: Bool = false, caption: String? = nil,
       color: Color = .accentColor, @ViewBuilder items: @escaping () -> Items) {
    self.horizontal = horizontal
    self.edge = edge
    self.selected = selected
    self.compact = compact
    self.caption = caption
    self.color = color
    self.items = items
  }

  private struct ScrollTarget: Equatable {
    let id: String?
    let edge: Edge
    let compact: Bool
  }

  private func mark(_ anchors: RailSelection.Anchors) -> some View {
    GeometryReader { proxy in
      if let item = anchors.item {
        let rect = proxy[item]
        let iconX = anchors.icon.map { proxy[$0].midX } ?? rect.midX
        let center = CGPoint(
          x: horizontal ? iconX : (edge == .leading ? rect.maxX - 1.5 : rect.minX + 1.5),
          y: horizontal ? rect.maxY - 1.5 : rect.midY)
        Rectangle().fill(color)
          .frame(width: horizontal ? min(28, rect.width) : 3, height: horizontal ? 3 : 18)
          .position(center)
          .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: center)
          .id(reduceMotion)
      }
    }.allowsHitTesting(false).accessibilityHidden(true)
  }

  private func row(in width: CGFloat) -> some View {
    HStack(spacing: 4) { items() }
      .fixedSize(horizontal: true, vertical: false)
      .padding(.horizontal, 4)
      .overlayPreferenceValue(RailSelection.self, mark)
      .overlay {
        GeometryReader { icons in
          let available = width - icons.size.width
          if let caption, available > 0 {
            ViewThatFits(in: .horizontal) {
              HStack(spacing: 14) {
                Divider().frame(height: 16)
                Text(caption).font(.callout.weight(.medium)).lineLimit(1)
              }.padding(.horizontal, 12).fixedSize()
              Color.clear.frame(width: 0, height: 0)
            }
            .frame(width: available, height: icons.size.height, alignment: .leading)
            .offset(x: icons.size.width)
          }
        }.allowsHitTesting(false).accessibilityHidden(true)
      }
      .frame(minWidth: width, alignment: .leading)
  }

  var body: some View {
    ScrollViewReader { proxy in
      GeometryReader { area in
        if horizontal {
          ScrollView(.horizontal) {
            row(in: area.size.width).frame(maxHeight: .infinity)
          }
          .scrollBounceBehavior(.basedOnSize)
          .contentMargins(.vertical, 0, for: .scrollContent)
          .scrollIndicators(.hidden)
        } else {
          ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 2) { items() }.padding(4)
              .overlayPreferenceValue(RailSelection.self, mark)
          }
        }
      }
      // Changing the axis creates a new scroll view. Compact mode can alter
      // the distance to a row even if the selected connection is unchanged.
      .onChange(of: ScrollTarget(id: selected, edge: edge, compact: compact), initial: true) {
        if let selected { proxy.scrollTo(selected) }
      }
    }
  }
}

/// The sidebar and the adjacent browser share one animated edge.
struct WorkspaceSidebarLayout<Page: View, Sidebar: View>: View {
  let edge: Edge
  let compact: Bool
  let expandedExtent: CGFloat
  let reduceMotion: Bool
  @ViewBuilder let page: () -> Page
  @ViewBuilder let sidebar: () -> Sidebar

  private var horizontal: Bool { edge == .top || edge == .bottom }
  private var alignment: Alignment {
    switch edge {
    case .leading: .leading
    case .trailing: .trailing
    case .top: .top
    case .bottom: .bottom
    }
  }
  var body: some View {
    let strip: CGFloat = horizontal ? 38 : 52
    let extent = compact ? strip : expandedExtent
    page()
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .padding(Edge.Set(edge), extent)
      .overlay(alignment: alignment) {
        sidebar()
          .frame(width: horizontal ? nil : extent, height: horizontal ? extent : nil)
          .frame(maxWidth: horizontal ? .infinity : nil, maxHeight: horizontal ? nil : .infinity)
          .clipped()
      }
      .animation(reduceMotion ? nil : .easeInOut(duration: 0.20), value: extent)
  }
}
