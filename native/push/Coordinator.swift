import AppKit
import UserNotifications

@MainActor final class WebPushCoordinator: ObservableObject {
  @Published private(set) var status = ""
  weak var lab: Lab?
  private var api: PushRegistrationAPI?
  private var registrations: [String: PushRegistration] = [:]
  private var loaded = Set<String>()
  private var sockets: [String: PushReceiver] = [:]
  private var operations: [String: UUID] = [:]
  private var retry: [String: Date] = [:]
  private var failures: [String: Int] = [:]
  private var changedKey: [String: Date] = [:]
  private var previousProject: String?
  private var project = FirebaseProject()
  private func key(_ c: BrowserConnection) -> String { c.storeId + "/" + c.id }
  private func eligible(_ c: BrowserConnection) -> Bool {
    guard let lab else { return false }
    return project.available && lab.profile.preference("notifications", "push", fallback: false)
      && lab.profile.preference("notifications", "enabled", fallback: true)
      && c.notifications
      && (c.notificationLevel != "muted" || c.mutedUntil.map { $0 <= epochMs } == true)
  }
  func allowed(_ c: BrowserConnection) -> Bool { eligible(c) }
  private func current(_ c: BrowserConnection, _ token: UUID) -> Bool {
    operations[key(c)] == token && eligible(c)
      && lab?.profile.state.connections.contains(where: {
        $0.id == c.id && $0.storeId == c.storeId && $0.startUrl == c.startUrl
      }) == true
  }
  private func wire() throws -> PushRegistrationAPI {
    if let api { return api }
    let value = try PushRegistrationAPI()
    api = value
    return value
  }
  func stop() {
    for s in sockets.values { s.stop() }
    sockets.removeAll()
    operations.removeAll()
    retry.removeAll()
    failures.removeAll()
  }
  func wake() { stop() }
  private func clear(_ id: String, erase: Bool) {
    sockets.removeValue(forKey: id)?.stop()
    operations.removeValue(forKey: id)
    retry.removeValue(forKey: id)
    failures.removeValue(forKey: id)
    if erase {
      do {
        try PushVault.save(nil, id)
        loaded.remove(id)
        registrations.removeValue(forKey: id)
      } catch { status = error.localizedDescription }
    }
  }
  func tick(_ owner: Lab) {
    lab = owner
    project = owner.profile.preference("notifications", "firebase", fallback: FirebaseProject())
    defer {
      let count = sockets.count
      if subscriptionCount != count { subscriptionCount = count }
      if failures.isEmpty && !status.isEmpty { status = "" }
    }
    let signature = project.identifier
    if previousProject != signature {
      stop()
      loaded.removeAll()
      registrations.removeAll()
      previousProject = signature
    }
    let configured = owner.profile.state.connections
    let ids = Set(configured.map(key))
    for id in loaded.subtracting(ids) { clear(id, erase: true) }
    for c in configured {
      let id = key(c)
      guard eligible(c) else {
        clear(id, erase: false)
        continue
      }
      guard retry[id, default: .distantPast] <= Date(), operations[id] == nil else { continue }
      do {
        if !loaded.contains(id) {
          let item = try PushVault.load(id)
          if let item, item.project == signature, origin(c) == item.origin {
            registrations[id] = item
          }
          loaded.insert(id)
        }
        guard let item = registrations[id] else { continue }
        if item.expires.timeIntervalSinceNow < 3600 {
          let token = UUID()
          operations[id] = token
          Task {
            do {
              let renewed = try await wire().refresh(item, project)
              guard current(c, token), var live = registrations[id], live.token == item.token else {
                return
              }
              live.installationToken = renewed.installationToken
              live.expires = renewed.expires
              try PushVault.save(live, id)
              registrations[id] = live
              operations[id] = nil
              connect(c, live)
            } catch {
              if current(c, token) {
                operations[id] = nil
                failed(id, error)
              }
            }
          }
        } else {
          connect(c, item)
        }
      } catch { failed(id, error) }
    }
  }
  private func origin(_ c: BrowserConnection) -> String? {
    guard var parts = URLComponents(string: c.startUrl), parts.scheme?.lowercased() == "https",
      parts.host != nil, parts.user == nil, parts.password == nil
    else { return nil }
    parts.path = ""
    parts.query = nil
    parts.fragment = nil
    if parts.port == 443 { parts.port = nil }
    return parts.string?.lowercased()
  }
  func subscription(_ c: BrowserConnection, operation: String, vapid: String) async throws
    -> [String: String]?
  {
    let id = key(c)
    guard eligible(c), let origin = origin(c) else { return nil }
    if !loaded.contains(id) {
      if let item = try PushVault.load(id), item.project == project.identifier,
        item.origin == origin
      {
        registrations[id] = item
      }
      loaded.insert(id)
    }
    if operation == "get" { return try registrations[id]?.subscription() }
    if operation == "unsubscribe" {
      clear(id, erase: true)
      return [:]
    }
    guard operation == "subscribe", vapid.utf8.count <= 96, let bytes = Data(pushBase64: vapid),
      bytes.count == 65
    else { return nil }
    if let item = registrations[id], item.vapid == bytes.pushBase64 {
      connect(c, item)
      return try item.subscription()
    }
    guard operations[id] == nil, changedKey[id, default: .distantPast] <= Date() else {
      throw LabError("Web Push registration is already pending. Try again shortly.")
    }
    changedKey[id] = Date().addingTimeInterval(60)
    let token = UUID()
    operations[id] = token
    defer { if operations[id] == token { operations[id] = nil } }
    let item = try await wire().register(project, vapid: bytes.pushBase64, origin: origin)
    guard current(c, token) else { return nil }
    try PushVault.save(item, id)
    sockets.removeValue(forKey: id)?.stop()
    registrations[id] = item
    retry[id] = nil
    failures[id] = nil
    connect(c, item)
    return try item.subscription()
  }
  @Published private(set) var subscriptionCount = 0
  private func failed(_ id: String, _ error: Error) {
    let prior = failures[id, default: 0]
    failures[id] = min(8, prior + 1)
    retry[id] = Date().addingTimeInterval(Double(min(300, 2 << min(prior, 8))))
    let name = lab?.profile.state.connections.first(where: { key($0) == id })?.paneLabel ?? "Web Push"
    status = name + " · " + error.localizedDescription + " Retrying automatically."
  }
  private func connect(_ c: BrowserConnection, _ item: PushRegistration) {
    let id = key(c)
    guard sockets[id] == nil, retry[id, default: .distantPast] <= Date() else { return }
    do {
      let socket = try PushReceiver(
        item, wire(), event: { [weak self] row in try self?.received(c, row) },
        closed: { [weak self] in
          self?.sockets[id] = nil
          self?.failed(id, LabError("Firebase disconnected."))
        })
      sockets[id] = socket
      socket.start()
    } catch { failed(id, error) }
  }
  private func received(_ c: BrowserConnection, _ row: [String: Any]) throws {
    let id = key(c)
    guard let lab, let live = lab.profile.state.connections.first(where: { key($0) == id }),
      eligible(live), var item = registrations[id]
    else { return }
    let persistent = (row["persistentId"] as? String).flatMap {
      $0.utf8.count <= 256 && !$0.isEmpty ? $0 : nil
    }
    if let persistent, item.seen.contains(persistent) { return }
    guard let clear = try? PushEncryption.open(row, registration: item),
      let content = try wire().call("notification", [clear, c.name]).toDictionary()
        as? [String: Any]
    else { return }
    if let persistent {
      item.seen = Array((item.seen + [persistent]).suffix(512))
      try PushVault.save(item, id)
      registrations[id] = item
    }
    failures[id] = nil
    let visible =
      lab.profile.state.panes.contains {
        $0.serviceId == c.id && (!lab.profile.state.maximised || $0.id == lab.profile.state.focused)
      }
      && lab.sessions[c.id]?.page?.window?.occlusionState.contains(.visible) == true
    guard let policy = lab.notificationDecision(c.id, visible: visible), policy.count else {
      return
    }
    lab.connector.localEvent(service: c.id)
    let title = live.paneLabel
    lab.connector.record(title + " · New notification")
    if policy.banner {
      let banner = UNMutableNotificationContent()
      banner.title = String((content["title"] as? String ?? title).prefix(180))
      banner.subtitle = title
      banner.body = String((content["body"] as? String ?? "").prefix(500))
      banner.userInfo = live.notificationTarget
      if lab.profile.preference("notifications", "sound", fallback: true) {
        banner.sound = .default
      }
      let identifier = digest(
        Data((id + "/" + (content["tag"] as? String ?? persistent ?? UUID().uuidString)).utf8))
      UNUserNotificationCenter.current().add(
        .init(identifier: identifier, content: banner, trigger: nil))
    }
  }
}
