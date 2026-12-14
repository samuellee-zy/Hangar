import AppKit
import SwiftUI

enum PlacementAnchor: Equatable {
  case rail, grid
  case item(String)
  case header(String)
}

// AppKit delivers the entire mouse sequence to the view that received mouseDown,
// even across the NSView hosting Chromium. Website drags never start here.
struct PlacementSurface: NSViewRepresentable {
  let lab: Lab
  let anchor: PlacementAnchor
  var click: (() -> Void)?
  func makeNSView(context: Context) -> PlacementView {
    let view = PlacementView()
    lab.placement.anchors.add(view)
    view.setAccessibilityElement(false)
    return view
  }
  func updateNSView(_ view: PlacementView, context: Context) {
    view.lab = lab
    view.anchor = anchor
    view.click = click
  }
}

final class PlacementView: NSView {
  weak var lab: Lab?
  var anchor = PlacementAnchor.rail
  var click: (() -> Void)?
  private var down: (point: CGPoint, workspace: String)?
  private var tracking = false
  override var isFlipped: Bool { true }
  override var mouseDownCanMoveWindow: Bool { false }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? {
    guard click != nil, let event = NSApp.currentEvent,
      [.leftMouseDown, .leftMouseDragged, .leftMouseUp].contains(event.type),
      !event.modifierFlags.contains(.control)
    else { return nil }
    return super.hitTest(point)
  }
  override func mouseDown(with event: NSEvent) {
    down = lab.map { (event.locationInWindow, $0.profile.state.activeId) }
    tracking = false
  }
  override func mouseDragged(with event: NSEvent) {
    guard let lab, let down, down.workspace == lab.profile.state.activeId, let window else {
      return
    }
    let point = event.locationInWindow
    if !tracking {
      guard hypot(point.x - down.point.x, point.y - down.point.y) >= 4 else { return }
      switch anchor {
      case .item(let id), .header(let id): lab.placement.begin(id, lab: lab, window: window)
      default: return
      }
      tracking = true
    }
    lab.placement.update(point)
  }
  override func mouseUp(with event: NSEvent) {
    if tracking {
      lab?.placement.release(event.locationInWindow)
    } else if let down, down.workspace == lab?.profile.state.activeId,
      bounds.contains(convert(event.locationInWindow, from: nil))
    {
      click?()
    }
    down = nil
    tracking = false
  }
}

final class PlacementHighlight: NSView {
  var destination: CGRect? { didSet { needsDisplay = true } }
  var label = ""
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override var isFlipped: Bool { true }
  override func draw(_ dirtyRect: NSRect) {
    guard let rect = destination, !rect.isEmpty else { return }
    WorkspaceStyle.selectionColor.withAlphaComponent(0.12).setFill()
    rect.fill()
    WorkspaceStyle.selectionColor.setStroke()
    NSBezierPath(rect: rect.insetBy(dx: 1, dy: 1)).stroke()
    let text = NSAttributedString(
      string: label,
      attributes: [
        .font: NSFont.boldSystemFont(ofSize: 13),
        .foregroundColor: NSColor.white,
      ])
    let size = text.size()
    let badge = CGRect(
      x: rect.midX - size.width / 2 - 8, y: rect.midY - size.height / 2 - 4,
      width: size.width + 16, height: size.height + 8)
    NSColor.black.withAlphaComponent(0.72).setFill()
    NSBezierPath(roundedRect: badge, xRadius: 5, yRadius: 5).fill()
    text.draw(at: CGPoint(x: badge.minX + 8, y: badge.minY + 4))
  }
}

@MainActor final class WorkspacePlacement: ObservableObject {
  let anchors = NSHashTable<PlacementView>.weakObjects()
  @Published private(set) var item: String?
  @Published private(set) var slot: RailDestination?
  private weak var lab: Lab?
  private var workspace = ""
  private let highlight = PlacementHighlight()
  private var timer: Timer?
  private var monitor: Any?
  private var resign: NSObjectProtocol?
  private var point: CGPoint?
  private var dwell: (direction: Int, since: TimeInterval)?
  private var proposal:
    (base: Workspace, action: PaneCommand, next: Workspace, snapshot: WorkspaceSnapshot)?

  func begin(_ id: String, lab: Lab, window: NSWindow) {
    cancel()
    guard let root = window.contentView, let frameView = root.superview else { return }
    self.lab = lab
    workspace = lab.profile.state.activeId
    item = id
    highlight.frame = root.frame
    highlight.autoresizingMask = [.width, .height]
    highlight.wantsLayer = true
    // SwiftUI reorders the hosting view's children during layout. Keep the transient
    // highlight above that entire subtree, including Chromium's compositing layer.
    frameView.addSubview(highlight, positioned: .above, relativeTo: root)
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      if event.keyCode == 53 {
        self?.cancel()
        return nil
      }
      return event
    }
    resign = NotificationCenter.default.addObserver(
      forName: NSWindow.didResignKeyNotification,
      object: window, queue: .main
    ) { [weak self] _ in MainActor.assumeIsolated { self?.cancel() } }
    let clock = Timer(timeInterval: 0.04, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.scrollIfNeeded() }
    }
    timer = clock
    RunLoop.main.add(clock, forMode: .common)
  }

  func cancel() {
    timer?.invalidate()
    timer = nil
    if let monitor {
      NSEvent.removeMonitor(monitor)
      self.monitor = nil
    }
    if let resign {
      NotificationCenter.default.removeObserver(resign)
      self.resign = nil
    }
    highlight.destination = nil
    highlight.removeFromSuperview()
    proposal = nil
    point = nil
    dwell = nil
    if slot != nil { slot = nil }
    if item != nil { item = nil }
  }

  func anchor(_ key: PlacementAnchor) -> PlacementView? {
    anchors.allObjects.first {
      $0.window === highlight.window && $0.window != nil && $0.anchor == key
        && !$0.isHiddenOrHasHiddenAncestor
    }
  }
  private func railRows() -> [(String, PlacementView)] {
    guard let state = lab?.profile.state else { return [] }
    var views: [String: PlacementView] = [:]
    for view in anchors.allObjects
    where view.window === highlight.window && !view.isHiddenOrHasHiddenAncestor {
      if case .item(let id) = view.anchor { views[id] = view }
    }
    return state.rail.flatMap { group in
      group.name == nil ? group.services : [group.id] + (group.collapsed ? [] : group.services)
    }.compactMap { id in views[id].map { (id, $0) } }
  }
  private func scrollIfNeeded() {
    guard let point, let lab, lab.profile.state.activeId == workspace else {
      cancel()
      return
    }
    guard let dwell, ProcessInfo.processInfo.systemUptime - dwell.since >= 0.25,
      let scroll = railRows().compactMap({ $0.1.enclosingScrollView }).first,
      let document = scroll.documentView
    else { return }
    let clip = scroll.contentView
    var next = clip.bounds.origin
    let horizontal = ["top", "bottom"].contains(lab.profile.state.railPosition)
    let step = CGFloat(12 * dwell.direction)
    if horizontal { next.x += step } else { next.y += document.isFlipped ? step : -step }
    let constrained = clip.constrainBoundsRect(CGRect(origin: next, size: clip.bounds.size))
    if constrained.origin != clip.bounds.origin {
      clip.scroll(to: constrained.origin)
      scroll.reflectScrolledClipView(clip)
      update(point, scrolled: true)
    }
  }

  private func railTarget(_ point: CGPoint, rail: PlacementView, lab: Lab, item: String)
    -> RailDestination?
  {
    let state = lab.profile.state
    let horizontal = ["top", "bottom"].contains(state.railPosition)
    let local = rail.convert(point, from: nil)
    let coordinate = horizontal ? local.x : local.y
    let extent = horizontal ? rail.bounds.width : rail.bounds.height
    let direction = coordinate < 20 ? -1 : coordinate > extent - 20 ? 1 : 0
    if direction == 0 {
      dwell = nil
    } else if dwell?.direction != direction {
      dwell = (direction, ProcessInfo.processInfo.systemUptime)
    }
    let folders = Set(state.rail.filter { $0.name != nil }.map(\.id))
    let sourceFolder = folders.contains(item)
    var previous: String?
    for (id, view) in railRows() {
      let rect = rail.convert(view.bounds, from: view)
      let start = horizontal ? rect.minX : rect.minY
      let length = horizontal ? rect.width : rect.height
      guard length > 0 else { continue }
      if coordinate < start {
        // The insertion gap belongs to its current anchor all the way across.
        if let previous, slot == .after(anchor: previous) { return slot }
        if slot == .before(anchor: id) { return slot }
        return id == item ? nil : .before(anchor: id)
      }
      if coordinate <= start + length {
        guard id != item else { return nil }
        let fraction = (coordinate - start) / length
        if folders.contains(id), !sourceFolder, (0.25...0.75).contains(fraction) {
          return .into(folder: id)
        }
        if sourceFolder, state.rail.contains(where: { $0.name != nil && $0.services.contains(id) })
        {
          return nil
        }
        return fraction < 0.5 ? .before(anchor: id) : .after(anchor: id)
      }
      previous = id
    }
    return .end
  }

  func update(_ location: CGPoint, scrolled: Bool = false) {
    guard let item, let lab, workspace == lab.profile.state.activeId else {
      cancel()
      return
    }
    // Sliding the buttons must not change the destination of a stationary pointer.
    if !scrolled, point == location, slot != nil || proposal?.base === lab.profile.core { return }
    point = location
    let rail = anchor(.rail)
    let overRail = rail.map { $0.bounds.contains($0.convert(location, from: nil)) } ?? false
    var target =
      overRail ? rail.flatMap { railTarget(location, rail: $0, lab: lab, item: item) } : nil
    if lab.profile.state.rail.contains(where: { $0.id == item && $0.name != nil }) {
      switch target {
      case .before(let id), .after(let id):
        if !lab.profile.state.rail.contains(where: { $0.id == id }) { target = nil }
      default: break
      }
    }
    if slot != target { slot = target }
    highlight.destination = nil
    if !overRail { dwell = nil }
    guard !overRail, let grid = anchor(.grid), let point, let profile = self.lab?.profile,
      profile.state.rail.contains(where: { $0.services.contains(item) })
    else {
      proposal = nil
      return
    }
    let local = grid.convert(point, from: nil)
    let gutter = lab.workspaceGutter
    let current = PaneGeometry(profile.state, size: grid.bounds.size, gutter: gutter)
    guard let target = current.frames.first(where: { $0.value.contains(local) }),
      let pane = profile.state.panes.first(where: { $0.id == target.key }), pane.serviceId != item
    else {
      proposal = nil
      return
    }
    let open = profile.state.panes.contains { $0.serviceId == item }
    let edge = PaneGeometry.destination(local, in: target.value)
    if edge != nil && !open && profile.state.panes.count >= 4 {
      proposal = nil
      return
    }
    let action: PaneCommand =
      edge.map { .split(pane: pane.id, service: item, edge: $0) }
      ?? .replace(pane: pane.id, service: item)
    if proposal?.base !== profile.core || proposal?.action != action {
      guard let next = try? profile.core.applying(command: .arrange(action: action)),
        let state = try? next.snapshot()
      else {
        proposal = nil
        return
      }
      proposal = (profile.core, action, next, state)
    }
    guard let state = proposal?.snapshot,
      let id = state.panes.first(where: { $0.serviceId == item })?.id,
      let rect = PaneGeometry(state, size: grid.bounds.size, gutter: gutter).frames[id]
    else { return }
    switch edge {
    case .left: highlight.label = "Split left"
    case .right: highlight.label = "Split right"
    case .top: highlight.label = "Split above"
    case .bottom: highlight.label = "Split below"
    case nil: highlight.label = open ? "Swap" : "Replace"
    }
    highlight.destination = highlight.convert(rect, from: grid)
  }

  func release(_ location: CGPoint) {
    guard let item, let lab else { return }
    update(location)
    defer { cancel() }
    guard self.item == item, workspace == lab.profile.state.activeId else { return }
    if let slot {
      lab.edit(.moveItem(item: item, workspace: workspace, destination: slot))
    } else if let proposal, lab.profile.core === proposal.base {
      do {
        try lab.apply(.arrange(action: proposal.action), prepared: proposal.next)
      } catch {
        lab.problem = error.localizedDescription
      }
    }
  }
}

struct RailPlacement: ViewModifier {
  let lab: Lab
  @ObservedObject var placement: WorkspacePlacement
  let id: String
  let horizontal: Bool
  let click: () -> Void
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private func reorder(_ forward: Bool) -> KeyPress.Result {
    let state = lab.profile.state
    let siblings =
      state.rail.first(where: { $0.name != nil && $0.services.contains(id) })?.services
      ?? state.rail.map(\.id)
    guard let i = siblings.firstIndex(of: id), siblings.indices.contains(i + (forward ? 1 : -1))
    else { return .ignored }
    let neighbor = siblings[i + (forward ? 1 : -1)]
    lab.edit(
      .moveItem(
        item: id, workspace: state.activeId,
        destination: forward ? .after(anchor: neighbor) : .before(anchor: neighbor)))
    return .handled
  }

  func body(content: Content) -> some View {
    let state = lab.profile.state
    let visible = state.rail.flatMap { g in
      g.name == nil ? g.services : [g.id] + (g.collapsed ? [] : g.services)
    }
    let after: Bool = {
      switch placement.slot {
      case .after(let anchor):
        let group = state.rail.first { $0.name != nil && $0.id == anchor && !$0.collapsed }
        return id == (group?.services.last ?? anchor)
      case .end: return visible.last == id
      default: return false
      }
    }()
    let before = placement.slot == .before(anchor: id)
    let backLabel = horizontal ? "Move left" : "Move up"
    let nextLabel = horizontal ? "Move right" : "Move down"
    content
      .overlay(PlacementSurface(lab: lab, anchor: .item(id), click: click))
      .background(
        placement.slot == .into(folder: id) ? WorkspaceStyle.selection.opacity(0.35) : .clear,
        in: RoundedRectangle(cornerRadius: 6)
      )
      .opacity(placement.item == id ? 0.5 : 1)
      .padding(horizontal ? .leading : .top, before ? 24 : 0)
      .padding(horizontal ? .trailing : .bottom, after ? 24 : 0)
      .overlay(alignment: horizontal ? (before ? .leading : .trailing) : (before ? .top : .bottom))
    {
      if before || after {
        Capsule().fill(WorkspaceStyle.selection)
          .frame(width: horizontal ? 2 : 18, height: horizontal ? 18 : 2)
          .padding(horizontal ? .horizontal : .vertical, 10)
          .allowsHitTesting(false).accessibilityHidden(true)
      }
    }
      .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: placement.slot)
      .onKeyPress(keys: horizontal ? [.leftArrow, .rightArrow] : [.upArrow, .downArrow]) { press in
        guard press.modifiers == .option else { return .ignored }
        return reorder(press.key == .rightArrow || press.key == .downArrow)
      }
      .accessibilityAction(named: Text(backLabel)) { _ = reorder(false) }
      .accessibilityAction(named: Text(nextLabel)) { _ = reorder(true) }
  }
}
