import AppKit
import SwiftUI

extension PaneGeometry {
  func serviceFrames(in state: WorkspaceSnapshot) -> [String: CGRect] {
    var result: [String: CGRect] = [:]
    for pane in state.panes { result[pane.serviceId] = frames[pane.id] }
    return result
  }
}

struct PaneMotion {
  static let duration: TimeInterval = 0.22
  let destination: [String: CGRect]
  let services: [String]
  private let start = ProcessInfo.processInfo.systemUptime
  private let phases: [Phase]

  typealias Frames = [String: CGRect]

  // A folded layout gives each missing branch zero space along its original split
  // axis. The pages on either side therefore define the visible divider at every frame.
  init(from presented: Frames, to destination: Frames, order: [String],
       foldedOld: Frames, foldedNew: Frames, moving: Bool) {
    self.destination = destination
    services = order + presented.keys.filter { !order.contains($0) }.sorted()
    if moving {
      // Move an already-open page only once it has folded out of its old split.
      phases = [Phase(from: presented, to: foldedOld, ids: services),
                Phase(from: foldedNew, to: destination, ids: services)]
    } else {
      let from = presented.merging(foldedNew) { current, _ in current }
      let to = destination.merging(foldedOld) { final, _ in final }
      phases = [Phase(from: from, to: to, ids: services)]
    }
  }

  private struct Phase {
    let edges: [String: (from: CGRect, to: CGRect)]

    init(from: Frames, to: Frames, ids: [String]) {
      var edges: [String: (CGRect, CGRect)] = [:]
      for id in ids {
        guard let rect = from[id] ?? to[id] else { continue }
        // A rapid second command can still see a retiring page from the first layout.
        let point = CGRect(x: rect.midX, y: rect.midY, width: 0, height: 0)
        edges[id] = (from[id] ?? point, to[id] ?? point)
      }
      self.edges = edges
    }

    func frames(at fraction: CGFloat) -> Frames {
      let t = UnitCurve.easeInOut.value(at: fraction)
      func blend(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * t }
      return edges.mapValues { a, b in
        CGRect(x: blend(a.minX, b.minX), y: blend(a.minY, b.minY),
               width: blend(a.width, b.width), height: blend(a.height, b.height))
      }
    }
  }

  func frames() -> Frames {
    let elapsed = (ProcessInfo.processInfo.systemUptime - start) / Self.duration
    let progress = min(1, max(0, elapsed)) * Double(phases.count)
    let index = min(Int(progress), phases.count - 1)
    return phases[index].frames(at: progress - Double(index))
  }
}

@MainActor final class WorkspaceMotion: ObservableObject {
  @Published private(set) var transition: PaneMotion?
  var viewport: CGSize = .zero {
    didSet { if viewport != oldValue { settle() } }
  }
  private var completion: Task<Void, Never>?

  func settle() {
    completion?.cancel()
    completion = nil
    if transition != nil { transition = nil }
  }

  func update(from old: WorkspaceSnapshot, to new: WorkspaceSnapshot, command: WorkspaceCommand, gutter: CGFloat) {
    guard viewport.width > 0, viewport.height > 0, old.activeId == new.activeId,
      !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { settle(); return }
    func frames(_ state: WorkspaceSnapshot, retaining: Set<String>? = nil) -> PaneMotion.Frames {
      PaneGeometry(state, size: viewport, gutter: gutter, retaining: retaining).serviceFrames(in: state)
    }
    guard case .arrange(let action) = command else {
      if let transition, transition.destination != frames(new) { settle() }
      return
    }
    // A direct divider drag has already presented its final size.
    switch action {
    case .resize, .resizeSplit: settle(); return
    default: break
    }
    let before = frames(old)
    let after = frames(new)
    guard before != after else { return }
    // Ordinary connection selection in a maximised pane or a full workspace is immediate.
    let sameSlots = old.panes.map(\.id) == new.panes.map(\.id)
    if sameSlots && Set(before.keys) != Set(after.keys) && old.maximised == new.maximised {
      settle()
      return
    }
    var retained = Set(before.keys).intersection(after.keys)
    guard !retained.isEmpty else { settle(); return }
    let moving: Bool
    if case .split(_, let service, _) = action, before.count > 1, retained.contains(service) {
      retained.remove(service)
      moving = true
    } else {
      moving = false
    }

    let presented = transition.flatMap { $0.destination == before ? $0.frames() : nil } ?? before
    completion?.cancel()
    transition = PaneMotion(
      from: presented, to: after, order: new.panes.map(\.serviceId).filter { after[$0] != nil },
      foldedOld: frames(old, retaining: retained), foldedNew: frames(new, retaining: retained), moving: moving)
    completion = Task { @MainActor [weak self] in
      do { try await Task.sleep(for: .seconds(PaneMotion.duration)) } catch { return }
      self?.settle()
    }
  }
}
