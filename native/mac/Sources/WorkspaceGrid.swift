import SwiftUI

extension Lab {
  var workspaceGutter: CGFloat {
    max(2, min(20, profile.preference("appearance", "gutter", fallback: 6.0)))
  }
}

struct WorkspaceGrid: View {
  @ObservedObject var lab: Lab
  @ObservedObject var profile: Profile
  @ObservedObject private var motion: WorkspaceMotion
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @ViewState private var columns: [Double]?
  @ViewState private var rows: [Double]?
  @ViewState private var ratios: [String: Double] = [:]

  init(lab: Lab, profile: Profile) {
    self.lab = lab
    self.profile = profile
    motion = lab.paneMotion
  }
  private func adjust(_ bar: PaneGeometry.Bar, position: CGFloat, commit: Bool) {
    guard bar.available > 0 else { return }
    let minimum = min(bar.verticalSplit ? 160 : 280, bar.available / 3)
    let first = max(minimum, min(bar.available - minimum, position - bar.origin))
    if profile.state.customSplit {
      let ratio = first / bar.available
      if commit {
        ratios = [:]
        lab.arrange(.resizeSplit(path: bar.id, ratio: ratio))
      } else {
        ratios[bar.id] = ratio
      }
    } else {
      var lengths = bar.lengths
      lengths[bar.index] = first
      lengths[bar.index + 1] = bar.available - first
      if bar.verticalSplit {
        rows = commit ? nil : lengths
      } else {
        columns = commit ? nil : lengths
      }
      if commit { lab.arrange(.resize(rows: bar.verticalSplit, weights: lengths)) }
    }
  }
  private func divider(_ bar: PaneGeometry.Bar) -> some View {
    Rectangle().fill(.clear)
      .frame(width: bar.rect.width, height: bar.rect.height).contentShape(Rectangle())
      .overlay {
        DividerHandle(
          bar: bar, adjust: { adjust(bar, position: $0, commit: $1) },
          reset: { lab.arrange(.resetSizes) })
      }
      .accessibilityLabel(bar.verticalSplit ? "Row divider" : "Column divider")
      .accessibilityAdjustableAction { direction in
        let p = bar.verticalSplit ? bar.rect.minY : bar.rect.minX
        adjust(bar, position: p + (direction == .increment ? 48 : -48), commit: true)
      }
      .position(x: bar.rect.midX, y: bar.rect.midY)
  }
  var body: some View {
    GeometryReader { area in
      let state = profile.state
      let layout = PaneGeometry(
        state, size: area.size, gutter: lab.workspaceGutter, columns: columns, rows: rows, ratios: ratios)
      let settled = layout.serviceFrames(in: state)
      let transition = motion.transition.flatMap { !reduceMotion && $0.destination == settled ? $0 : nil }
      let services = transition?.services ?? state.panes.map(\.serviceId)
      TimelineView(.animation(paused: transition == nil)) { _ in
        let frames = transition?.frames() ?? settled
        ZStack(alignment: .topLeading) {
          ForEach(services, id: \.self) { id in
            if let browser = lab.sessions[id], let rect = frames[id] {
              PaneView(lab: lab, pane: browser)
                .frame(width: rect.width, height: rect.height).clipped()
                .position(x: rect.midX, y: rect.midY)
                .allowsHitTesting(settled[id] != nil)
                .accessibilityElement(children: .contain)
                .accessibilityLabel(browser.connection.paneLabel + " pane")
                .accessibilityHidden(settled[id] == nil)
            }
          }
          if transition == nil {
            ForEach(layout.bars) { bar in divider(bar) }
          }
        }
        .frame(width: area.size.width, height: area.size.height, alignment: .topLeading)
        .clipped().background(WorkspaceStyle.divider)
      }
      .onGeometryChange(for: CGSize.self) { $0.size } action: { motion.viewport = $0 }
      .onChange(of: reduceMotion) { if reduceMotion { motion.settle() } }
      .onDisappear { motion.viewport = .zero }
    }.background(PlacementSurface(lab: lab, anchor: .grid))
  }
}

private struct DividerHandle: NSViewRepresentable {
  let bar: PaneGeometry.Bar
  let adjust: (CGFloat, Bool) -> Void
  let reset: () -> Void

  func makeNSView(context: Context) -> Handle {
    let handle = Handle()
    handle.setAccessibilityElement(false)
    return handle
  }
  func updateNSView(_ handle: Handle, context: Context) {
    handle.bar = bar
    handle.adjust = adjust
    handle.reset = reset
  }

  final class Handle: NSView {
    var bar: PaneGeometry.Bar?
    var adjust: ((CGFloat, Bool) -> Void)?
    var reset: (() -> Void)?
    private var start: (point: CGFloat, divider: CGFloat)?
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() {
      addCursorRect(bounds, cursor: bar?.verticalSplit == true ? .resizeUpDown : .resizeLeftRight)
    }
    private func coordinate(_ event: NSEvent) -> CGFloat {
      bar?.verticalSplit == true ? -event.locationInWindow.y : event.locationInWindow.x
    }
    override func mouseDown(with event: NSEvent) {
      guard let bar else { return }
      if event.clickCount == 2 {
        start = nil
        reset?()
        return
      }
      start = (coordinate(event), bar.verticalSplit ? bar.rect.minY : bar.rect.minX)
    }
    override func mouseDragged(with event: NSEvent) {
      guard let start else { return }
      adjust?(start.divider + coordinate(event) - start.point, false)
    }
    override func mouseUp(with event: NSEvent) {
      if let start { adjust?(start.divider + coordinate(event) - start.point, true) }
      start = nil
    }
  }
}
