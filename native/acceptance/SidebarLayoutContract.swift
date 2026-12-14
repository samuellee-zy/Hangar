import AppKit
import SwiftUI
import WebKit

@MainActor private final class Fixture: ObservableObject {
  @Published var compact = true
  @Published var edge: Edge = .leading
  let web = WKWebView()
  let rail = NSView()
}

private struct ServiceControl: NSViewRepresentable {
  let index: Int
  func makeNSView(context: Context) -> NSButton {
    let button = NSButton(title: String(index + 1), target: nil, action: nil)
    button.identifier = NSUserInterfaceItemIdentifier("service-\(index)")
    return button
  }
  func updateNSView(_ view: NSButton, context: Context) {}
}

private struct Surface<T: NSView>: NSViewRepresentable {
  let view: T
  func makeNSView(context: Context) -> T { view }
  func updateNSView(_ view: T, context: Context) {}
}

private struct SidebarFixture: View {
  @ObservedObject var fixture: Fixture
  let reducedMotion: Bool
  var body: some View {
    let edge = fixture.edge
    let horizontal = edge == .top || edge == .bottom
    WorkspaceSidebarLayout(edge: edge, compact: fixture.compact, expandedExtent: horizontal ? 50 : 190, reduceMotion: reducedMotion) {
      GeometryReader { geometry in
        Surface(view: fixture.web)
          .frame(width: geometry.size.width, height: geometry.size.height)
          .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
      }
    } sidebar: {
      WorkspaceRailItems(horizontal: horizontal) {
        ForEach(0..<12) { index in
          ServiceControl(index: index)
            .frame(width: fixture.compact ? 30 : 100, height: fixture.compact ? 30 : 40)
        }
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Surface(view: fixture.rail))
    }
  }
}

@main private struct SidebarLayoutContract {
  struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
  }

  @MainActor static func main() async throws {
    _ = NSApplication.shared
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1040, height: 640),
      styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.title = "Hangar sidebar fixture"
    window.titleVisibility = .hidden
    window.toolbarStyle = .unifiedCompact
    window.toolbar = NSToolbar(identifier: "HangarRailFixtureToolbar")
    defer { window.close() }
    for edge: Edge in [.leading, .trailing, .top, .bottom] {
      for reduce in [false, true] {
        let f = Fixture()
        window.contentView = NSHostingView(rootView: SidebarFixture(fixture: f, reducedMotion: reduce))
        window.orderFront(nil)
        f.web.loadHTMLString("""
          <input id="draft"><div style="height:4000px"></div><script>
          window.ready = true; window.changes = 0;
          window.addEventListener('resize', () => window.changes++);
          </script>
          """, baseURL: nil)
        for _ in 0..<100 {
          if (try? await f.web.evaluateJavaScript("window.ready")) as? Bool == true { break }
          try await Task.sleep(for: .milliseconds(30))
        }
        try await Task.sleep(for: .milliseconds(200))
        f.edge = edge
        try await Task.sleep(for: .milliseconds(250))
        _ = try await f.web.evaluateJavaScript("draft.focus(); draft.value='keep'; scrollTo(0,80); window.changes=0; true")
        let windowFrame = window.frame
        let horizontal = edge == .top || edge == .bottom
        let strip: CGFloat = horizontal ? 38 : 52
        let expanded: CGFloat = horizontal ? 50 : 190
        for compact in [false, true] {
          f.compact = compact
          var intermediateExtents = Set<Int>()
          var previousExtent: CGFloat = compact ? expanded : strip
          for _ in 0..<35 {
            try await Task.sleep(for: .milliseconds(9))
            let extent = horizontal ? f.rail.bounds.height : f.rail.bounds.width
            if extent > strip + 1 && extent < expanded - 1 { intermediateExtents.insert(Int(extent)) }
            let web = f.web.convert(f.web.bounds, to: nil)
            let rail = f.rail.convert(f.rail.bounds, to: nil)
            let available = window.contentLayoutRect.size
            let occupied = horizontal ? web.height + rail.height : web.width + rail.width
            guard abs(occupied - (horizontal ? available.height : available.width)) <= 1,
              web.intersection(rail).isEmpty || min(web.intersection(rail).width, web.intersection(rail).height) <= 1,
              compact ? extent <= previousExtent + 1 : extent >= previousExtent - 1,
              window.frame == windowFrame else {
              throw Failure("Page and sidebar did not resize together at \(edge), rail \(rail), page \(web), available \(available), previous \(previousExtent)")
            }
            previousExtent = extent
          }
          let extent = horizontal ? f.rail.bounds.height : f.rail.bounds.width
          let documentState = try await f.web.evaluateJavaScript(
            "[innerWidth, innerHeight, scrollY, draft.value, document.activeElement === draft, changes > 0].join('|')"
          ) as? String
          let bounds = f.web.bounds
          let query = horizontal ? "(min-height: \(Int(window.contentLayoutRect.height - 44))px)" : "(min-width: 920px)"
          let wideLayout = try await f.web.evaluateJavaScript("matchMedia('\(query)').matches") as? Bool
          guard abs(extent - (compact ? strip : expanded)) < 1,
            documentState == "\(Int(bounds.width))|\(Int(bounds.height))|80|keep|true|true",
            wideLayout == compact,
            reduce ? intermediateExtents.isEmpty : intermediateExtents.count >= 3 else {
              throw Failure("Unexpected sidebar transition at \(edge), compact \(compact), Reduce Motion \(reduce), extent \(extent), intermediate steps \(intermediateExtents.count)")
          }
          if let root = window.contentView {
            if horizontal {
              func visibleButton(_ id: Int, in view: NSView) -> Bool {
                if let button = view as? NSButton, button.identifier?.rawValue == "service-\(id)",
                  button.visibleRect.width > button.bounds.width - 1,
                  button.visibleRect.height > button.bounds.height - 1, button.bounds.width > 10 {
                  let center = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: root.superview)
                  let onScreen = button.convert(button.bounds, to: nil)
                  if window.contentLayoutRect.contains(onScreen),
                    let hit = root.hitTest(center), hit === button || hit.isDescendant(of: button) { return true }
                }
                return view.subviews.contains { visibleButton(id, in: $0) }
              }
              guard visibleButton(0, in: root), visibleButton(compact ? 11 : 4, in: root) else {
                throw Failure("Service buttons are missing or covered at \(edge), compact \(compact)")
              }
            }
            var point = CGPoint(x: root.bounds.midX, y: root.bounds.midY)
            switch edge {
            case .leading: point.x = 100
            case .trailing: point.x = root.bounds.width - 100
            case .top: point.y = root.convert(CGPoint(x: 0, y: window.contentLayoutRect.maxY - 44), from: nil).y
            case .bottom: point.y = root.convert(CGPoint(x: 0, y: window.contentLayoutRect.minY + 44), from: nil).y
            }
            guard let hit = root.hitTest(root.convert(point, to: root.superview)),
              hit.isDescendant(of: f.web) == compact else {
              throw Failure("Pointer target did not follow sidebar coverage at \(edge)")
            }
          }
        }
      }
    }
    print("Passed coordinated page and sidebar resizing on four edges with standard and reduced motion. Window frame, scroll, focused field and draft stayed stable.")
  }
}
