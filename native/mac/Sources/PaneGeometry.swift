import Foundation

// The same rectangles drive live browser frames, the drop highlight and divider handles.
struct PaneGeometry {
  struct Bar: Identifiable {
    let id: String
    let verticalSplit: Bool  // top and bottom panes
    let rect: CGRect
    let origin: CGFloat
    let available: CGFloat
    let lengths: [Double]
    let index: Int
  }
  var frames: [String: CGRect] = [:]
  var bars: [Bar] = []

  static func destination(_ point: CGPoint, in rect: CGRect) -> SplitEdge? {
    let x = (point.x - rect.minX) / rect.width
    let y = (point.y - rect.minY) / rect.height
    let distances: [(CGFloat, SplitEdge)] = [
      (x, .left), (1 - x, .right), (y, .top), (1 - y, .bottom),
    ]
    guard let nearest = distances.min(by: { $0.0 < $1.0 }), nearest.0 <= 0.25 else { return nil }
    return nearest.1
  }

  init(
    _ state: WorkspaceSnapshot, size: CGSize, gutter: CGFloat,
    columns: [Double]? = nil, rows: [Double]? = nil, ratios: [String: Double] = [:],
    retaining services: Set<String>? = nil
  ) {
    let bounds = CGRect(origin: .zero, size: size)
    if services == nil, state.maximised, let focus = state.focused {
      frames[focus] = bounds
      return
    }
    if state.customSplit || services != nil, let json = state.splitTreeJson,
      let tree = try? JSONDecoder().decode(PaneTree.self, from: Data(json.utf8))
    {
      let retained = services.map { ids in Set(state.panes.filter { ids.contains($0.serviceId) }.map(\.id)) }
      layout(tree, in: bounds, path: "", gutter: gutter, ratios: ratios, retaining: retained)
      return
    }
    let count = state.panes.count
    guard count > 0 else { return }
    let stacked = state.shape == "main-stack" && count > 1
    let cols = stacked || count == 4 ? 2 : count
    let rowCount = stacked ? count - 1 : count == 4 ? 2 : 1
    func lengths(_ weights: [Double], _ count: Int, _ extent: CGFloat) -> [Double] {
      let sum = weights.reduce(0, +)
      let valid =
        weights.count == count && weights.allSatisfy { $0.isFinite && $0 > 0 } && sum.isFinite
      let available = max(0, extent - gutter * CGFloat(count - 1))
      return (0..<count).map { available * (valid ? weights[$0] / sum : 1 / CGFloat(count)) }
    }
    let w = lengths(columns ?? state.weights, cols, size.width)
    let h = lengths(rows ?? state.rowWeights, rowCount, size.height)
    func offset(_ a: [Double], _ i: Int) -> CGFloat {
      a.prefix(i).reduce(0, +) + CGFloat(i) * gutter
    }
    for (i, p) in state.panes.enumerated() {
      let x = stacked ? min(i, 1) : count == 4 ? i % 2 : i
      let y = stacked ? max(0, i - 1) : count == 4 ? i / 2 : 0
      frames[p.id] = CGRect(
        x: offset(w, x), y: offset(h, y), width: w[x],
        height: stacked && x == 0 ? size.height : h[y])
    }
    for i in 0..<(cols - 1) {
      let start = offset(w, i)
      bars.append(
        Bar(
          id: "col\(i)", verticalSplit: false,
          rect: CGRect(x: start + w[i], y: 0, width: gutter, height: size.height),
          origin: start, available: w[i] + w[i + 1], lengths: w, index: i))
    }
    for i in 0..<(rowCount - 1) {
      let x = stacked ? offset(w, 1) : 0
      let start = offset(h, i)
      bars.append(
        Bar(
          id: "row\(i)", verticalSplit: true,
          rect: CGRect(x: x, y: start + h[i], width: max(0, size.width - x), height: gutter),
          origin: start, available: h[i] + h[i + 1], lengths: h, index: i))
    }
  }

  private mutating func layout(
    _ tree: PaneTree, in rect: CGRect, path: String, gutter: CGFloat,
    ratios: [String: Double], retaining panes: Set<String>?
  ) {
    switch tree {
    case .leaf(let id): frames[id] = rect
    case .split(let rows, let ratio, let first, let second):
      let extent = rows ? rect.height : rect.width
      let keepFirst = panes.map(first.containsAny) ?? true
      let keepSecond = panes.map(second.containsAny) ?? true
      let gap = keepFirst == keepSecond ? min(gutter, extent) : 0
      let available = extent - gap
      let r: CGFloat
      if keepFirst == keepSecond { r = ratios[path] ?? ratio }
      else { r = keepFirst ? 1 : 0 }
      let (a, rest) = rect.divided(atDistance: available * r, from: rows ? .minYEdge : .minXEdge)
      let (divider, b) = rest.divided(atDistance: gap, from: rows ? .minYEdge : .minXEdge)
      bars.append(
        Bar(
          id: path, verticalSplit: rows, rect: divider, origin: rows ? rect.minY : rect.minX,
          available: available, lengths: [], index: 0))
      layout(first, in: a, path: path + "0", gutter: gutter, ratios: ratios, retaining: panes)
      layout(second, in: b, path: path + "1", gutter: gutter, ratios: ratios, retaining: panes)
    }
  }
}

indirect enum PaneTree: Decodable {
  case leaf(String)
  case split(Bool, Double, PaneTree, PaneTree)
  private enum Keys: CodingKey { case pane, axis, ratio, first, second }
  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: Keys.self)
    if let id = try c.decodeIfPresent(String.self, forKey: .pane) {
      self = .leaf(id)
    } else {
      self = try .split(
        c.decode(String.self, forKey: .axis) == "vertical", c.decode(Double.self, forKey: .ratio),
        c.decode(Self.self, forKey: .first), c.decode(Self.self, forKey: .second))
    }
  }
  func widthDivider(for pane: String, path: String = "") -> (
    path: String, ratio: Double, first: Bool
  )? {
    guard case .split(let rows, let ratio, let a, let b) = self else { return nil }
    if let deeper = a.widthDivider(for: pane, path: path + "0")
      ?? b.widthDivider(for: pane, path: path + "1")
    {
      return deeper
    }
    guard !rows else { return nil }
    if a.containsAny([pane]) { return (path, ratio, true) }
    return b.containsAny([pane]) ? (path, ratio, false) : nil
  }
  fileprivate func containsAny(_ panes: Set<String>) -> Bool {
    switch self {
    case .leaf(let id): return panes.contains(id)
    case .split(_, _, let a, let b): return a.containsAny(panes) || b.containsAny(panes)
    }
  }
}
