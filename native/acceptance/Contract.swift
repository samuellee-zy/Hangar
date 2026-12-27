import AppKit
import ApplicationServices
import Foundation

struct Failure: Error {
  let detail: String
  init(_ detail: String) { self.detail = detail }
}
@main struct Contract {
  static func require(_ value: Bool, _ detail: String) throws {
    if !value { throw Failure(detail) }
  }
  static func checkCalendarReminders() throws {
    let withLocation = "Meeting is starting at 14:30 in See attached Google Meet link."
    for message in [
      "Meeting is starting at 12:00.", withLocation,
      "Meeting is starting at 2:30 PM in Room 2.", "Meeting is starting at 2 pm\nLocation: Room 2",
    ] {
      try require(isCalendarStartReminder(scheme: "https", host: "calendar.google.com", port: nil,
        message: message), "Calendar start reminder would open a dialog")
    }
    for (scheme, host, port, message) in [
      ("https", "calendar.google.com", 443, "Could not save this event."),
      ("https", "calendar.google.com", 443, "Meeting is starting at 14:300."),
      ("https", "mail.google.com", 443, withLocation),
      ("http", "calendar.google.com", 80, withLocation),
      ("https", "calendar.google.com", 8443, withLocation),
    ] {
      try require(!isCalendarStartReminder(scheme: scheme, host: host, port: port, message: message),
        "Unrelated alert would be suppressed")
    }
  }
  static func main() throws {
    let args = Array(CommandLine.arguments.dropFirst())
    if args.count == 2, args[0] == "profiles" {
      try checkAccountPairs(String(contentsOfFile: args[1], encoding: .utf8))
      return
    }
    if args.count == 3, ["resize", "sidebar"].contains(args[0]), let pid = Int32(args[1]),
      let app = NSRunningApplication(processIdentifier: pid)
    {
      guard
        app.bundleURL?.resolvingSymlinksInPath().path
          == URL(fileURLWithPath: args[2]).resolvingSymlinksInPath().path
      else { throw Failure("Unexpected executable") }
      guard AXIsProcessTrusted() else {
        print("unavailable")
        return
      }
      let target = AXUIElementCreateApplication(pid)
      var windows: CFTypeRef?
      guard
        AXUIElementCopyAttributeValue(target, kAXWindowsAttribute as CFString, &windows)
          == .success,
        let first = (windows as? [AXUIElement])?.first
      else {
        print("unavailable")
        return
      }
      if args[0] == "sidebar" {
        func find(_ parent: AXUIElement, _ depth: Int) -> AXUIElement? {
          guard depth < 20 else { return nil }
          var id: CFTypeRef?
          var children: CFTypeRef?
          var role: CFTypeRef?
          AXUIElementCopyAttributeValue(parent, kAXRoleAttribute as CFString, &role)
          if role as? String == "AXWebArea" { return nil }
          AXUIElementCopyAttributeValue(parent, kAXIdentifierAttribute as CFString, &id)
          if id as? String == "toggle-sidebar" { return parent }
          AXUIElementCopyAttributeValue(parent, kAXChildrenAttribute as CFString, &children)
          for node in (children as? [AXUIElement] ?? []) {
            if let button = find(node, depth + 1) { return button }
          }
          return nil
        }
        // Chromium can create another window before the SwiftUI toolbar
        // appears in the app's accessibility tree. Inspect only this fixture.
        var button: AXUIElement?
        for _ in 0..<20 {
          let candidates = windows as? [AXUIElement] ?? []
          button = candidates.lazy.compactMap { find($0, 0) }.first
          if button != nil { break }
          Thread.sleep(forTimeInterval: 0.1)
          AXUIElementCopyAttributeValue(target, kAXWindowsAttribute as CFString, &windows)
        }
        guard let button,
          AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
        else { throw Failure("Sidebar button was unavailable") }
        print("pressed")
        return
      }
      var size = CGSize(width: 875, height: 570)
      guard let v = AXValueCreate(.cgSize, &size),
        AXUIElementSetAttributeValue(first, kAXSizeAttribute as CFString, v) == .success
      else {
        print("unavailable")
        return
      }
      print("resized")
      return
    }
    if args.count == 3, args[0] == "quit", let pid = Int32(args[1]),
      let app = NSRunningApplication(processIdentifier: pid)
    {
      guard
        app.bundleURL?.resolvingSymlinksInPath().path
          == URL(fileURLWithPath: args[2]).resolvingSymlinksInPath().path
      else { throw Failure("Unexpected executable") }
      try require(app.terminate(), "Graceful quit refused")
      return
    }
    guard args.count == 3 else {
      throw Failure("Expected catalog, workspace fixture and native output paths")
    }
    let actions = NativeAction.defaults
    let keys = actions.map(\.defaultChord).filter { !$0.isEmpty }
    try require(actions.count == 31 && Set(actions.map(\.id)).count == actions.count, "Missing or duplicate Mac actions")
    try require(Set(keys).count == keys.count, "Conflicting shortcut defaults")
    try require(NativeAction.websiteOwns("meta+k", in: ["mod+k"])
      && NativeAction.websiteOwns("meta+f", in: ["meta+f"])
      && !NativeAction.websiteOwns("ctrl+k", in: ["mod+k"])
      && !NativeAction.websiteOwns("meta+k", in: []), "Site-owned shortcut routing")
    try require(actions.first { $0.id == "add-connection" }?.defaultChord == "meta+n"
      && actions.first { $0.id == "split" }?.label == NativeAction.splitTitle,
      "Mac menu or shortcut drift")
    try checkCalendarReminders()
    let catalog = try String(contentsOfFile: args[0], encoding: .utf8)
    let input = try String(contentsOfFile: args[1], encoding: .utf8)
    try checkConnections(catalog)
    let core = try Workspace.dailyServices(catalogJson: catalog)
    let services = try core.snapshot().connections
    guard let calendar = services.first(where: { $0.catalogId == "gcal" }),
      let mail = services.first(where: { $0.catalogId == "gmail" })
    else { throw Failure("Missing built-in Google services") }
    for connection in services where ["gmail", "gcal"].contains(connection.catalogId) {
      let isMail = connection.catalogId == "gmail"
      let product = isMail ? "gmail" : "calendar"
      let expected = isMail ? "https://mail.google.com/mail/" : "https://calendar.google.com/calendar/r"
      let landing = "https://workspace.google.com/intl/en_us/products/" + product + "/?continue=https://example.test"
      guard let login = googleSignInEntry(connection: connection, destination: connection.startUrl),
        let url = URLComponents(string: login) else { throw Failure("Missing sign-in entry for " + product) }
      try require(url.scheme == "https" && url.host == "accounts.google.com" && url.path == "/ServiceLogin" &&
        url.queryItems?.first(where: { $0.name == "service" })?.value == (isMail ? "mail" : "cl") &&
        url.queryItems?.first(where: { $0.name == "continue" })?.value == expected &&
        routeNavigation(connection: connection, destination: login, subframe: false, userLink: false) == .inPane &&
        googleSignInEntry(connection: connection, destination: landing) == login,
        "Incorrect sign-in destination for " + product)
      for untouched in [expected + "#event", login, "https://workspace.google.com.example.test/products/" + product,
        "https://workspace.google.com/products/" + (isMail ? "calendar" : "gmail")] {
        try require(googleSignInEntry(connection: connection, destination: untouched) == nil, "Rewrote an unrelated URL")
      }
      var restricted = connection
      restricted.hosts = [isMail ? "mail.google.com" : "calendar.google.com"]
      try require(googleSignInEntry(connection: restricted, destination: restricted.startUrl) == nil, "Bypassed account host restriction")
    }
    let landing = "https://workspace.google.com/products/calendar/"
    try require(
      routeNavigation(connection: calendar, destination: landing, subframe: false, userLink: false) == .inPane &&
      routeNavigation(connection: calendar, destination: "https://accounts.google.com/ServiceLogin?service=cl", subframe: false, userLink: false) == .inPane &&
      routeNavigation(connection: calendar, destination: "https://workspace.google.com.example.test/", subframe: false, userLink: false) == .refuse &&
      routeNavigation(connection: mail, destination: landing, subframe: false, userLink: false) == .refuse,
      "Calendar redirect policy")
    let first = try Workspace.emptyWorkspace(catalogJson: catalog).importConfig(configJson: input)
    let second = try first.importConfig(configJson: input)
    let before = try first.snapshot()
    let after = try second.snapshot()
    try require(
      before.connections.map(\.storeId) == after.connections.map(\.storeId),
      "Import changed account storage")
    try require(
      after.connections[0].storeId == after.connections[1].storeId
        && after.connections[0].storeId != after.connections[2].storeId, "Account isolation")
    let encoded = second.encoded()
    let restored = try Workspace.restore(encoded: encoded, catalogJson: catalog).snapshot()
    try require(
      restored.focused == after.focused && restored.rowWeights == after.rowWeights
        && restored.weights == after.weights, "Lost layout")
    do {
      _ = try second.importConfig(configJson: "{")
      throw Failure("Malformed import accepted")
    } catch is WorkspaceError {}
    try require(
      linksFromArguments(arguments: ["--open", "fixture-2", "--new-pane"]) == [
        "hangar://open/fixture-2?pane=new"
      ], "CLI mapping")
    let bytes = try JSONSerialization.data(withJSONObject: [
      "workspace": encoded, "icons": [String: String](),
    ])
    try bytes.write(to: URL(fileURLWithPath: args[2]), options: .atomic)
  }
}
