import Security
// The feasibility reader verifies a user-authorized provider call independently of website sign-in.
import SwiftUI
import UserNotifications

final class NoRedirects: NSObject, URLSessionTaskDelegate {
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
  ) { completionHandler(nil) }
}

struct Credential: Codable {
  var remoteID: String?
  var databaseKey: Data?
  var clientId: String?
  var clientSecret: String?
  var refreshToken: String?
  var expires: Date?
  var token: String
  let identity: String
  let generation: UInt64
  let provider: String
  let capabilities: [String]
}

enum Vault {
  static func query(_ id: String) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "dev.hangar.native.probe")
        + ".connector",
      kSecAttrAccount as String: id,
    ]
  }
  static func get(_ id: String) throws -> Credential? {
    var query = query(id)
    query[kSecReturnData as String] = true
    var value: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &value)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess, let data = value as? Data else {
      throw LabError("Could not read the connector from Keychain.")
    }
    return try JSONDecoder().decode(Credential.self, from: data)
  }
  static func put(_ c: Credential, id: String) throws {
    let attributes: [String: Any] = [
      kSecValueData as String: try JSONEncoder().encode(c),
      kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
    ]
    let key = query(id)
    var status = SecItemUpdate(key as CFDictionary, attributes as CFDictionary)
    if status == errSecItemNotFound {
      status = SecItemAdd(key.merging(attributes) { _, v in v } as CFDictionary, nil)
    }
    guard status == errSecSuccess else {
      throw LabError("Could not save this connector to Keychain.")
    }
  }
}

@MainActor
final class ConnectorProbe: ObservableObject {
  @Published var status = ""
  @Published var working = false
  private var task: Task<Void, Never>?
  private var login: OAuth?
  private var operation = UUID()
  private let http = URLSession(
    configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)
  private var nextPoll: [String: Date] = [:]
  private var unread: [String: Set<String>] = [:]
  private var enabled: [String: String] = [:]
  struct Activity: Identifiable {
    let id = UUID()
    let title: String
    let time = Date()
  }
  @Published private(set) var activity: [Activity] = []
  func record(_ title: String) {
    activity.insert(Activity(title: title), at: 0)
    activity = Array(activity.prefix(100))
  }
  @Published private(set) var counts: [String: Int] = [:]
  var isConfigured: (BrowserConnection) -> Bool = { _ in false }
  func key(_ c: BrowserConnection) -> String { c.storeId + "/" + c.catalogId }
  var stores: [String: ChatStore] = [:]
  var profileDirectory: URL?
  var helpers: [String: WhatsAppHelper] = [:]
  var helperRuns: [String: UUID] = [:]
  @Published var pairingCodes: [String: String] = [:]
  private var authoritative: [String: Int] = [:]
  func providerActivity(
    _ count: Int, connection: BrowserConnection, policy: NotificationDecision, sound: Bool
  ) {
    let id = connection.id
    let previous = authoritative[id]
    if policy.count {
      observeProviderCount(count, service: id)
    } else {
      authoritative[id] = count
      markViewed(id)
    }
    guard policy.count, let previous, count > previous else { return }
    record(connection.name + " · " + connection.accountLabel + " · New unread activity")
    if policy.banner {
      let content = UNMutableNotificationContent()
      content.userInfo = connection.notificationTarget
      content.title = connection.name + " · " + connection.accountLabel
      content.body = "New unread activity"
      if sound { content.sound = .default }
      UNUserNotificationCenter.current().add(
        .init(identifier: UUID().uuidString, content: content, trigger: nil))
    }
  }
  func observeProviderCount(_ count: Int, service: String) {
    if authoritative[service] != count {
      authoritative[service] = count
      counts[service] = count
    }
  }
  func localEvent(service: String) {
    if authoritative[service] == nil {
      counts[service] = min(999999, counts[service, default: 0] + 1)
    }
  }
  func markViewed(_ id: String) {
    if counts[id] != nil { counts.removeValue(forKey: id) }
  }
  func forget(_ id: String) {
    unread[id] = nil
    nextPoll[id] = nil
    counts[id] = nil
    authoritative[id] = nil
    enabled[id] = nil
  }
  func releaseStore(_ c: BrowserConnection) {
    let id = key(c)
    helperRuns[id] = nil
    pairingCodes[id] = nil
    helpers.removeValue(forKey: id)?.stop()
    stores[id] = nil
  }
  func cancel() {
    operation = UUID()
    login?.cancel()
    login = nil
    task?.cancel()
    task = nil
    working = false
    status = ""
  }
  private func perform(_ work: @escaping () async throws -> String) {
    cancel()
    let id = operation
    working = true
    task = Task {
      do {
        let message = try await work()
        if operation == id { status = message }
      } catch {
        if operation == id { status = error.localizedDescription }
      }
      if operation == id {
        working = false
        login = nil
      }
    }
  }
  struct ProviderFailure: LocalizedError {
    let denied: Bool
    let rateLimited: Bool
    var errorDescription: String? {
      if denied {
        return "Access to this account or conversation was revoked. Reconnect in Message access."
      }
      return rateLimited
        ? "The provider rate limit was reached. Try again later."
        : "The provider declined this request."
    }
  }
  func json(_ request: URLRequest) async throws -> [String: Any] {
    let (bytes, response) = try await http.bytes(for: request)
    if let http = response as? HTTPURLResponse, [401, 403, 429].contains(http.statusCode) {
      throw ProviderFailure(denied: http.statusCode != 429, rateLimited: http.statusCode == 429)
    }
    guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode)
    else {
      throw LabError("The provider rejected this request. Check the registration or reconnect.")
    }
    var data = Data()
    for try await byte in bytes {
      guard data.count < 2_000_000 else { throw LabError("The provider response was too large.") }
      data.append(byte)
    }
    try Task.checkCancellation()
    guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw LabError("Unreadable provider response.")
    }
    if json["ok"] as? Bool == false {
      let code = json["error"] as? String ?? ""
      let denied = [
        "invalid_auth", "token_revoked", "account_inactive", "not_authed", "missing_scope",
        "not_in_channel", "channel_not_found",
      ].contains(code)
      if denied
        || [
          "ratelimited", "msg_too_long", "no_text", "is_archived", "restricted_action",
          "cannot_dm_bot",
        ].contains(code)
      {
        throw ProviderFailure(denied: denied, rateLimited: code == "ratelimited")
      }
      throw LabError("The provider could not confirm the request.")
    }
    return json
  }
  func get(_ url: String, token: String) async throws -> [String: Any] {
    var request = URLRequest(url: URL(string: url)!, timeoutInterval: 20)
    request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
    return try await json(request)
  }
  func connect(_ c: BrowserConnection, clientId: String, secret: String, writing: Bool = false) {
    perform {
      let slack = c.catalogId == "slack"
      guard slack || c.catalogId == "gmail" else { throw LabError("Choose Gmail or Slack.") }
      let oauth = OAuth()
      oauth.requestWriting = writing
      self.login = oauth
      let (code, redirect) = try await oauth.authorize(slack: slack, clientId: clientId)
      var values = [
        "code": code, "redirect_uri": redirect, "client_id": clientId,
        "code_verifier": oauth.verifier, "grant_type": "authorization_code",
      ]
      if !slack && !secret.isEmpty { values["client_secret"] = secret }
      let safe = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
      let form = values.map {
        $0.key + "=" + ($0.value.addingPercentEncoding(withAllowedCharacters: safe) ?? "")
      }.joined(separator: "&")
      var request = URLRequest(
        url: URL(
          string: slack
            ? "https://slack.com/api/oauth.v2.access" : "https://oauth2.googleapis.com/token")!,
        timeoutInterval: 30)
      request.httpMethod = "POST"
      request.httpBody = Data(form.utf8)
      request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
      let response = try await self.json(request)
      let payload = slack ? response["authed_user"] as? [String: Any] : response
      guard let token = payload?["access_token"] as? String, !token.isEmpty else {
        throw LabError("The provider did not grant read access.")
      }
      let info = try await self.get(
        slack
          ? "https://slack.com/api/auth.test"
          : "https://gmail.googleapis.com/gmail/v1/users/me/profile", token: token)
      guard let label = info[slack ? "user" : "emailAddress"] as? String, !label.isEmpty else {
        throw LabError("The provider did not identify this login.")
      }
      let scopes = Set(
        (payload?["scope"] as? String ?? "").components(
          separatedBy: CharacterSet(charactersIn: " ,")))
      guard
        slack
          ? scopes.contains("im:read")
          : scopes.contains("https://www.googleapis.com/auth/gmail.readonly")
      else { throw LabError("The read scope was declined.") }
      let id = self.key(c)
      let existing = try Vault.get(id)
      let remoteID: String
      if slack {
        guard let team = info["team_id"] as? String, let user = info["user_id"] as? String,
          !team.isEmpty, !user.isEmpty
        else { throw LabError("Slack did not identify the workspace and user.") }
        remoteID = team + "/" + user
      } else {
        remoteID = label.lowercased()
      }
      if let previous = existing?.remoteID, previous != remoteID {
        throw LabError(
          "This grant belongs to another account. Disconnect the existing message account first.")
      }
      var capabilities = [slack ? "messaging.list" : "search.query"]
      if slack {
        for (scope, capability) in [
          ("im:history", "messaging.history"), ("mpim:history", "messaging.groupHistory"),
          ("mpim:read", "messaging.groups"), ("users:read", "contacts.list"),
          ("search:read", "search.query"), ("im:write", "messaging.open"),
          ("mpim:write", "messaging.openGroup"), ("chat:write", "messaging.send"),
        ]
        where scopes.contains(scope)
          && (writing || !["im:write", "mpim:write", "chat:write"].contains(scope))
        {
          capabilities.append(capability)
        }
      }
      var fresh = Data(count: 32)
      guard
        fresh.withUnsafeMutableBytes({ SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) })
          == errSecSuccess
      else { throw LabError("Could not generate a storage key.") }
      let generation = UInt64.random(in: 1...UInt64.max)
      try Task.checkCancellation()
      guard self.isConfigured(c) else { throw LabError("This connection changed during sign-in.") }
      try Vault.put(
        Credential(
          remoteID: remoteID, databaseKey: existing?.databaseKey ?? fresh,
          clientId: clientId, clientSecret: slack ? nil : secret,
          refreshToken: slack ? nil : payload?["refresh_token"] as? String
            ?? (existing?.clientId == clientId ? existing?.refreshToken : nil),
          expires: (payload?["expires_in"] as? Double).map { Date().addingTimeInterval($0) },
          token: token,
          identity: label, generation: generation, provider: c.catalogId,
          capabilities: capabilities), id: id)
      for (service, binding) in self.enabled where binding == id {
        self.unread.removeValue(forKey: service)
      }
      return "Connected as " + label
    }
  }

  // Refresh before starting a read. Revoking or replacing the grant during
  // the request must never restore the previous credentials.
  func credential(_ c: BrowserConnection) async throws -> Credential {
    let id = key(c)
    guard var record = try Vault.get(id), isConfigured(c) else {
      throw LabError("Connect message access for this account.")
    }
    guard c.catalogId == "gmail", let until = record.expires, until.timeIntervalSinceNow < 60 else {
      return record
    }
    guard let client = record.clientId, let refresh = record.refreshToken else {
      throw LabError("Gmail access expired. Choose Message access and reconnect this account.")
    }
    var fields = ["client_id": client, "grant_type": "refresh_token", "refresh_token": refresh]
    if let secret = record.clientSecret, !secret.isEmpty { fields["client_secret"] = secret }
    let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
    var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!, timeoutInterval: 20)
    request.httpMethod = "POST"
    request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    request.httpBody = Data(fields.map { $0.key + "=" + ($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "") }.joined(separator: "&").utf8)
    let response = try await json(request)
    try Task.checkCancellation()
    guard isConfigured(c), let current = try Vault.get(id), current.generation == record.generation,
      let token = response["access_token"] as? String, !token.isEmpty,
      let seconds = response["expires_in"] as? Double, seconds > 0
    else { throw LabError("Gmail access changed. Reconnect this account in Message access.") }
    if current.token != record.token { return current }
    record.token = token
    record.expires = Date().addingTimeInterval(seconds)
    record.refreshToken = response["refresh_token"] as? String ?? refresh
    try Vault.put(record, id: id)
    return record
  }

  private func read(_ c: BrowserConnection) async throws -> (String, [String]) {
    let id = key(c)
    let record = try await credential(c)
    let slack = c.catalogId == "slack"
    let cap = Capability(id: slack ? "messaging.list" : "search.query", version: 1)
    func context() throws -> DispatchContext {
      let current = try Vault.get(id)
      let binding = current.map { item in
        AccountBinding(
          accountId: id, provider: item.provider, adapterId: item.provider + ".api",
          executorId: "local-desktop", target: "desktop", available: true,
          generation: item.generation,
          capabilities: item.capabilities.map { Capability(id: $0, version: 1) })
      }
      return DispatchContext(
        nowMs: Int64(Date().timeIntervalSince1970 * 1000), cancelled: Task.isCancelled,
        grant: ConnectorGrant(accountIds: isConfigured(c) ? [id] : [], capabilities: [cap]),
        binding: binding,
        manifest: ConnectorManifest(
          id: c.catalogId + ".api", provider: c.catalogId, protocolVersion: 1, targets: ["desktop"],
          capabilities: [cap]))
    }
    let req = ConnectorRequest(
      protocolVersion: 1, requestId: UUID().uuidString, accountId: id, capability: cap,
      deadlineMs: Int64(Date().timeIntervalSince1970 * 1000) + 30000,
      inputJson: slack ? "{}" : #"{"query":"in:inbox is:unread"}"#)
    let call = try ConnectorRead.begin(request: req, context: context())
    let url =
      slack
      ? "https://slack.com/api/conversations.list?types=im&exclude_archived=true&limit=20"
      : "https://gmail.googleapis.com/gmail/v1/users/me/threads?q=in%3Ainbox%20is%3Aunread&maxResults=20"
    let response = try await get(url, token: record.token)
    let rows = (response[slack ? "channels" : "threads"] as? [[String: Any]] ?? []).prefix(20)
    let ids = rows.compactMap { row in
      (!slack || row["is_im"] as? Bool == true) ? row["id"] as? String : nil
    }
    let data = try JSONEncoder().encode(ids)
    let released = try call.release(
      context: context(), responseJson: String(decoding: data, as: UTF8.self))
    return (record.identity, try JSONDecoder().decode([String].self, from: Data(released.utf8)))
  }
  func verify(_ c: BrowserConnection) {
    perform {
      let (identity, rows) = try await self.read(c)
      return identity + " · " + String(rows.count)
        + (c.catalogId == "slack" ? " direct conversations returned" : " unread threads returned")
    }
  }
  func enableNotifications(_ c: BrowserConnection) {
    perform {
      guard
        try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
      else { throw LabError("Allow Hangar in System Settings → Notifications.") }
      let (_, ids) = try await self.read(c)
      self.unread[c.id] = Set(ids)
      self.enabled[c.id] = self.key(c)
      self.nextPoll[c.id] = Date().addingTimeInterval(60)
      return "Sleeping Gmail will check for new unread threads once a minute during this run."
    }
  }
  func pollSleeping(
    sessions: [String: BrowserPane], decision: (BrowserPane) -> NotificationDecision?
  ) async {
    for pane in sessions.values
    where pane.sleeping && pane.connection.catalogId == "gmail" {
      let c = pane.connection
      let id = c.id
      guard enabled[id] == key(c), nextPoll[id] ?? .distantPast <= Date(),
        let current = decision(pane)
      else { continue }
      nextPoll[id] = Date().addingTimeInterval(60)
      guard current.count else {
        unread.removeValue(forKey: id)
        continue
      }
      do {
        let (_, ids) = try await read(c)
        guard !Task.isCancelled, pane.sleeping, enabled[id] == key(c), let policy = decision(pane)
        else { continue }
        let batch = Set(ids)
        let newCount = unread[id].map { batch.subtracting($0).count } ?? 0
        unread[id] = batch
        if newCount > 0 && policy.count {
          authoritative.removeValue(forKey: id)
          counts[id, default: 0] += newCount
          record(c.name + " · " + c.accountLabel + " · New unread mail")
        }
        if newCount > 0 && policy.banner {
          let content = UNMutableNotificationContent()
          content.userInfo = c.notificationTarget
          content.title = c.name + " · " + c.accountLabel
          content.body = "New unread mail"
          try await UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
      } catch {
        let reason = c.paneLabel + " · " + error.localizedDescription
        if status != reason { record(reason) }
        status = reason
      }
    }
  }
}

struct ConnectorView: View {
  @ObservedObject var probe: ConnectorProbe
  let connection: BrowserConnection
  @Environment(\.dismiss) private var dismiss
  @ViewState private var clientId = ""
  @ViewState private var secret = ""
  @ViewState private var identity = ""
  var body: some View {
    VStack(alignment: .leading) {
      HStack {
        Text(connection.paneLabel).font(.headline)
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
      }.padding(.vertical, 8).workspaceRule()
      Form {
        if connection.catalogId == "whatsapp" {
          WhatsAppPairing(probe: probe, connection: connection)
        } else {
          Text(identity.isEmpty ? "Message access is disconnected." : "Last authorized as " + identity)
            .font(.callout.weight(.medium)).textSelection(.enabled)
          if connection.catalogId == "gmail" {
            Text("Enable the Gmail API in Google Cloud. In Google Auth Platform, create a Desktop app client and enter its ID and secret. Sign in with the account above to allow read-only mail access.")
              .fixedSize(horizontal: false, vertical: true).font(.callout)
            Text("Hangar saves these credentials in Keychain for reconnection.").font(.caption)
          }
          TextField("OAuth client ID", text: $clientId)
          if connection.catalogId == "gmail" { SecureField("Desktop client secret", text: $secret) }
          Button(identity.isEmpty ? "Connect in system browser" : "Reconnect in system browser") {
            probe.connect(connection, clientId: clientId, secret: secret)
          }.disabled(clientId.isEmpty || probe.working)
          if connection.catalogId == "slack" {
            Button("Grant conversation creation and sending…") {
              probe.connect(connection, clientId: clientId, secret: secret, writing: true)
            }
            .disabled(clientId.isEmpty || probe.working)
          }
          Button("Verify read access") { probe.verify(connection) }.disabled(probe.working)
          if connection.catalogId == "gmail" {
            Button("Enable sleeping mail notifications") { probe.enableNotifications(connection) }
              .disabled(probe.working)
          }
        }
        if !probe.status.isEmpty { Text(probe.status).textSelection(.enabled) }
        if probe.working {
          ProgressView()
          Button("Cancel", action: probe.cancel)
        }
      }
    }.padding(24).frame(width: 480).workspaceSheet()
    .onChange(of: probe.working) {
      if !probe.working { identity = (try? Vault.get(probe.key(connection)))?.identity ?? "" }
    }
    .onAppear {
      do {
        if let existing = try Vault.get(probe.key(connection)) {
          identity = existing.identity
          clientId = existing.clientId ?? ""
          secret = existing.clientSecret ?? ""
        }
      } catch { probe.status = error.localizedDescription }
      if connection.catalogId == "slack", clientId.isEmpty,
        let data = try? bundledText("registrations", "json").data(using: .utf8),
        let registrations = try? JSONDecoder().decode([String: [String: String]].self, from: data)
      {
        clientId = registrations["slack"]?["clientId"] ?? ""
      }
    }
  }
}
