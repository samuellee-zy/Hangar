import Foundation
import Security

struct ChatPeer: Identifiable, Hashable, Codable {
  let id: String
  let name: String
}
struct ChatThread: Identifiable, Hashable, Codable {
  let id: String
  let label: String
  let group: Bool
}
struct ChatDirectory: Codable {
  let threads: [ChatThread]
  let peers: [ChatPeer]
}
struct ChatHistory {
  let messages: [ChatMessage]
  let deleted: Set<String>
  let next: String?
  let limited: Bool
  var coverage: String?
  var expirations: [String: Int64] = [:]
}
extension ConnectorProbe {
  private func databasePath(_ c: BrowserConnection, root: URL) -> URL {
    root.appendingPathComponent("Messages", isDirectory: true).appendingPathComponent(
      digest(Data(key(c).utf8)) + ".sqlite")
  }
  func messageStore(_ c: BrowserConnection, root: URL) throws -> ChatStore {
    let id = key(c)
    guard isConfigured(c), let credential = try Vault.get(id), let identity = credential.remoteID,
      let databaseKey = credential.databaseKey
    else { throw LabError("Connect message access for this account in Connections.") }
    if let store = stores[id] { return store }
    let path = databasePath(c, root: root)
    try FileManager.default.createDirectory(
      at: path.deletingLastPathComponent(), withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    let store = try ChatStore.open(
      path: path.path, key: databaseKey, identity: identity, nowMs: epochMs)
    stores[id] = store
    return store
  }
  func disconnect(_ c: BrowserConnection, root: URL) throws {
    cancel()
    let id = key(c)
    helperRuns[id] = nil
    pairingCodes[id] = nil
    helpers.removeValue(forKey: id)?.stop()
    let status = SecItemDelete(Vault.query(id) as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else {
      throw LabError("Keychain could not disconnect this account.")
    }
    stores.removeValue(forKey: id)
    for path in [databasePath(c, root: root), protocolFile(c, root: root)] {
      for suffix in ["", "-wal", "-shm", "-journal"]
      where FileManager.default.fileExists(atPath: path.path + suffix) {
        try FileManager.default.removeItem(atPath: path.path + suffix)
      }
    }
    forget(c.id)
  }

  // Both checkpoints read the current grant. Provider replies stay in memory until release succeeds.
  private func authorized(
    _ c: BrowserConnection, capability: String, input: [String: String],
    run: (String) async throws -> [String: Any]
  ) async throws -> [String: Any] {
    let id = key(c)
    let record = try await credential(c)
    let cap = Capability(id: capability, version: 1)
    func context() throws -> DispatchContext {
      let current = try Vault.get(id)
      let allowed = current?.capabilities.map { Capability(id: $0, version: 1) } ?? []
      return DispatchContext(
        nowMs: epochMs, cancelled: Task.isCancelled,
        grant: ConnectorGrant(accountIds: isConfigured(c) ? [id] : [], capabilities: allowed),
        binding: current.map {
          AccountBinding(
            accountId: id, provider: $0.provider, adapterId: $0.provider + ".api",
            executorId: "mac", target: "desktop", available: $0.remoteID != nil,
            generation: $0.generation, capabilities: allowed)
        },
        manifest: ConnectorManifest(
          id: c.catalogId + ".api", provider: c.catalogId, protocolVersion: 1,
          targets: ["desktop"], capabilities: allowed))
    }
    let request = ConnectorRequest(
      protocolVersion: 1, requestId: UUID().uuidString, accountId: id, capability: cap,
      deadlineMs: epochMs + 30_000,
      inputJson: String(decoding: try JSONEncoder().encode(input), as: UTF8.self))
    let call = try ConnectorRead.begin(request: request, context: context())
    let result = try await run(record.token)
    let data = try JSONSerialization.data(withJSONObject: result)
    let released = try call.release(
      context: context(), responseJson: String(decoding: data, as: UTF8.self))
    guard let value = try JSONSerialization.jsonObject(with: Data(released.utf8)) as? [String: Any]
    else { throw LabError("Invalid provider reply.") }
    return value
  }
  private func slack(
    _ c: BrowserConnection, _ capability: String, _ method: String, _ parameters: [String: String],
    post: Bool = false, onDispatch: () -> Void = {}
  ) async throws -> [String: Any] {
    guard c.catalogId == "slack" else {
      throw LabError("Open this connection in its provider pane.")
    }
    return try await authorized(c, capability: capability, input: parameters) { token in
      var parts = URLComponents(string: "https://slack.com/api/" + method)!
      if !post { parts.queryItems = parameters.map { URLQueryItem(name: $0.key, value: $0.value) } }
      var request = URLRequest(url: parts.url!, timeoutInterval: 20)
      request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
      if post {
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(parameters)
      }
      onDispatch()
      return try await json(request)
    }
  }
  private func cursor(_ json: [String: Any]) -> String? {
    guard let cursor = (json["response_metadata"] as? [String: Any])?["next_cursor"] as? String,
      !cursor.isEmpty
    else { return nil }
    return cursor
  }
  private func wa(
    _ c: BrowserConnection, _ capability: String, _ op: String, _ values: [String: Any] = [:],
    onDispatch: () -> Void = {}
  ) async throws -> [String: Any] {
    guard let root = profileDirectory else {
      throw LabError("The native workspace is unavailable.")
    }
    return try await authorized(c, capability: capability, input: ["operation": op]) { _ in
      let helper = try whatsapp(c, root: root)
      onDispatch()
      return try await helper.request(op, input: values)
    }
  }
  func peers(_ c: BrowserConnection) async throws -> [ChatPeer] {
    if c.catalogId == "whatsapp" {
      let result = try await wa(c, "contacts.list", "contacts")
      return (result["peers"] as? [[String: String]] ?? []).compactMap { row in
        guard let id = row["id"], let name = row["name"] else { return nil }
        return ChatPeer(id: id, name: name)
      }
    }
    var result: [ChatPeer] = []
    var seen = Set<String>()
    var page = ""
    repeat {
      let json = try await slack(
        c, "contacts.list", "users.list", ["limit": "200", "cursor": page])
      for row in json["members"] as? [[String: Any]] ?? [] where row["deleted"] as? Bool != true {
        if let id = row["id"] as? String {
          result.append(
            ChatPeer(id: id, name: row["real_name"] as? String ?? row["name"] as? String ?? id))
        }
      }
      page = cursor(json) ?? ""
    } while !page.isEmpty && seen.insert(page).inserted
    return result
  }
  func threads(_ c: BrowserConnection, peers: [ChatPeer]) async throws -> [ChatThread] {
    if c.catalogId == "whatsapp" {
      let result = try await wa(c, "messaging.list", "list")
      return (result["threads"] as? [[String: Any]] ?? []).compactMap { row in
        guard let id = row["id"] as? String, let label = row["label"] as? String else { return nil }
        return ChatThread(id: id, label: label, group: row["group"] as? Bool == true)
      }
    }
    let names = Dictionary(peers.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
    let groups = try Vault.get(key(c))?.capabilities.contains("messaging.groups") == true
    var result: [ChatThread] = []
    var seen = Set<String>()
    var page = ""
    repeat {
      let json = try await slack(
        c, "messaging.list", "users.conversations",
        [
          "types": groups ? "im,mpim" : "im", "limit": "200", "cursor": page,
          "exclude_archived": "true",
        ])
      for row in json["channels"] as? [[String: Any]] ?? [] {
        guard let id = row["id"] as? String else { continue }
        let group = row["is_mpim"] as? Bool == true
        let peer = row["user"] as? String ?? id
        let label =
          group
          ? (row["purpose"] as? [String: Any])?["value"] as? String ?? row["name"] as? String ?? id
          : names[peer] ?? peer
        result.append(ChatThread(id: id, label: label, group: group))
      }
      page = cursor(json) ?? ""
    } while !page.isEmpty && seen.insert(page).inserted
    return result
  }
  func history(
    _ c: BrowserConnection, thread: ChatThread, cursor page: String?, store: ChatStore,
    known: [String] = []
  )
    async throws -> ChatHistory
  {
    if c.catalogId == "whatsapp" {
      let result = try await wa(
        c, thread.group ? "messaging.groupHistory" : "messaging.history", "history",
        ["destination": thread.id, "before": page ?? "", "known": Array(known.suffix(500))])
      let rows = result["messages"] as? [[String: Any]] ?? []
      let pending = try store.pending(draftId: thread.id)
      let own = try Vault.get(key(c))?.remoteID
      var values = [ChatMessage]()
      var expirations = [String: Int64]()
      for row in rows {
        guard let id = row["id"] as? String, let sender = row["sender"] as? String,
          let body = row["body"] as? String, let time = row["ts"] as? Int64,
          let expires = row["expires"] as? Int64, expires > epochMs
        else { continue }
        let message = ChatMessage(remoteId: id, sender: sender, body: body, timestampMs: time)
        values.append(message)
        expirations[id] = expires
        if sender == own
          && pending.contains(where: {
            $0.id == id && $0.destination == thread.id
              && ["sending", "uncertain"].contains($0.status)
          })
        {
          try store.acknowledge(id: id, destination: thread.id, message: message, cacheBody: false)
        }
      }
      let date = Date(timeIntervalSince1970: Double(result["since"] as? Int64 ?? epochMs) / 1000)
        .formatted(date: .abbreviated, time: .omitted)
      let next = result["next"] as? String
      return ChatHistory(
        messages: values.reversed(), deleted: Set(result["deleted"] as? [String] ?? []),
        next: next?.isEmpty == false ? next : nil, limited: false,
        coverage: result["phone"] as? Bool == true && rows.isEmpty
          ? "The linked phone returned no earlier text."
          : "Linked " + date + " · 30-day local cache · Earlier history depends on the phone",
        expirations: expirations)
    }
    var parameters = ["channel": thread.id, "limit": "15"]
    if let page {
      if page.hasPrefix("before:") {
        parameters["latest"] = String(page.dropFirst(7))
      } else {
        parameters["cursor"] = page
      }
    }
    let response = try await slack(
      c, thread.group ? "messaging.groupHistory" : "messaging.history", "conversations.history",
      parameters)
    guard let entries = response["messages"] as? [[String: Any]] else {
      throw LabError("Slack returned an unreadable history page.")
    }
    let ownUser = try Vault.get(key(c))?.remoteID?.split(separator: "/").last.map(String.init)
    let pending = try store.pending(draftId: thread.id)
    var messages = [ChatMessage]()
    var deleted = Set<String>()
    for entry in entries {
      if let id = entry["deleted_ts"] as? String {
        deleted.insert(id)
        continue
      }
      let row = entry["message"] as? [String: Any] ?? entry
      guard let ts = row["ts"] as? String, let time = Double(ts), time.isFinite, time > 0,
        time < 1e11
      else { continue }
      if row["subtype"] as? String == "tombstone" {
        deleted.insert(ts)
        continue
      }
      let message = ChatMessage(
        remoteId: ts, sender: row["user"] as? String ?? row["username"] as? String ?? "Slack",
        body: row["text"] as? String ?? "", timestampMs: Int64(time * 1000))
      messages.append(message)
      if message.sender == ownUser, let echo = row["client_msg_id"] as? String,
        pending.contains(where: {
          $0.id == echo && $0.destination == thread.id
            && ["sending", "uncertain"].contains($0.status)
        })
      {
        try store.acknowledge(id: echo, destination: thread.id, message: message, cacheBody: true)
      }
    }
    let ids = Set(messages.map(\.remoteId))
    let limited = response["is_limited"] as? Bool == true
    if !limited, let lo = ids.min(), let hi = ids.max() {
      // Only this contiguous slice was enumerated. Unvisited pages remain cached.
      for old in try store.history(destination: thread.id, nowMs: epochMs)
      where old.remoteId >= lo && old.remoteId <= hi && !ids.contains(old.remoteId) {
        deleted.insert(old.remoteId)
      }
    }
    try store.cache(
      destination: thread.id, messages: messages, deleted: Array(deleted), nowMs: epochMs)
    let next =
      cursor(response)
      ?? (response["has_more"] as? Bool == true ? ids.min().map { "before:" + $0 } : nil)
    return ChatHistory(
      messages: messages.reversed(), deleted: deleted, next: next == page ? nil : next,
      limited: limited)
  }
  func members(_ c: BrowserConnection, thread: ChatThread) async throws -> [String] {
    guard thread.group else { return [] }
    if c.catalogId == "whatsapp" {
      return try await wa(c, "messaging.groups", "members", ["destination": thread.id])["members"]
        as? [String] ?? []
    }
    let result = try await slack(
      c, "messaging.groups", "conversations.members", ["channel": thread.id, "limit": "100"])
    return result["members"] as? [String] ?? []
  }
  func search(_ c: BrowserConnection, query: String) async throws -> [String] {
    if c.catalogId == "whatsapp" {
      return
        (try await wa(c, "search.query", "search", ["query": query])["messages"] as? [[String: Any]]
        ?? []).compactMap { $0["body"] as? String }
    }
    if c.catalogId == "slack" {
      let json = try await slack(
        c, "search.query", "search.messages", ["query": query, "count": "30"])
      let matches = (json["messages"] as? [String: Any])?["matches"] as? [[String: Any]] ?? []
      return matches.compactMap { $0["text"] as? String }
    }
    guard c.catalogId == "gmail" else { throw LabError("Search in the provider pane.") }
    let value = try await authorized(c, capability: "search.query", input: ["query": query]) {
      token in
      var url = URLComponents(string: "https://gmail.googleapis.com/gmail/v1/users/me/messages")!
      url.queryItems = [.init(name: "q", value: query), .init(name: "maxResults", value: "20")]
      let list = try await get(url.url!.absoluteString, token: token)
      var snippets = [String]()
      for row in list["messages"] as? [[String: Any]] ?? [] {
        guard let id = row["id"] as? String,
          id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else { continue }
        let detail = try await get(
          "https://gmail.googleapis.com/gmail/v1/users/me/messages/" + id
            + "?format=metadata&metadataHeaders=Subject", token: token)
        if let headers = (detail["payload"] as? [String: Any])?["headers"] as? [[String: String]] {
          snippets.append(
            headers.first(where: { $0["name"]?.lowercased() == "subject" })?["value"]
              ?? "(No subject)")
        }
      }
      return ["matches": snippets]
    }
    return value["matches"] as? [String] ?? []
  }
  func send(
    _ c: BrowserConnection, thread: ChatThread?, recipients: [String], draft: String, body: String,
    store: ChatStore, groupName: String = ""
  ) async throws -> ChatThread {
    let id = try store.enqueue(draftId: draft, destination: thread?.id, body: body)
    var dispatched = false
    do {
      let destination: ChatThread
      if let thread {
        destination = thread
      } else {
        guard !recipients.isEmpty, recipients.count <= 8 else {
          throw LabError("Choose one to eight recipients.")
        }
        let channel: String?
        if c.catalogId == "whatsapp" {
          guard
            recipients.count == 1
              || (1...25).contains(groupName.trimmingCharacters(in: .whitespacesAndNewlines).count)
          else { throw LabError("Enter a WhatsApp group name of 1–25 characters.") }
          if recipients.count > 1 { try store.beginGroup(id: id) }
          channel =
            try await wa(
              c, recipients.count > 1 ? "messaging.openGroup" : "messaging.open", "open",
              ["recipients": recipients, "name": groupName],
              onDispatch: { dispatched = recipients.count > 1 })["id"] as? String
        } else {
          let opened = try await slack(
            c, recipients.count > 1 ? "messaging.openGroup" : "messaging.open",
            "conversations.open",
            ["users": recipients.joined(separator: ",")], post: true)
          channel = (opened["channel"] as? [String: Any])?["id"] as? String
        }
        guard let channel else { throw LabError("The provider did not identify the conversation.") }
        destination = ChatThread(
          id: channel, label: groupName.isEmpty ? recipients.joined(separator: ", ") : groupName,
          group: recipients.count > 1)
      }
      try store.beginSend(id: id, destination: destination.id)
      if c.catalogId == "whatsapp" {
        let ack = try await wa(
          c, "messaging.send", "send",
          ["destination": destination.id, "body": body, "clientID": id],
          onDispatch: { dispatched = true })
        guard ack["id"] as? String == id, ack["chat"] as? String == destination.id,
          let sender = ack["sender"] as? String, let ts = ack["ts"] as? Int64
        else { throw LabError("WhatsApp has not confirmed delivery.") }
        try store.acknowledge(
          id: id, destination: destination.id,
          message: ChatMessage(remoteId: id, sender: sender, body: body, timestampMs: ts),
          cacheBody: false)
        return destination
      }
      let ack = try await slack(
        c, "messaging.send", "chat.postMessage",
        ["channel": destination.id, "text": body, "client_msg_id": id], post: true,
        onDispatch: { dispatched = true })
      guard ack["channel"] as? String == destination.id, let ts = ack["ts"] as? String,
        let time = Double(ts),
        time.isFinite, time > 0, time < 1e11
      else { throw LabError("Slack has not confirmed delivery.") }
      try store.acknowledge(
        id: id, destination: destination.id,
        message: ChatMessage(
          remoteId: ts, sender: (ack["message"] as? [String: Any])?["user"] as? String ?? "You",
          body: body, timestampMs: Int64(time * 1000)), cacheBody: true)
      return destination
    } catch {
      try store.sendFailed(id: id, uncertain: dispatched && !(error is ProviderFailure))
      throw error
    }
  }
}
var epochMs: Int64 { Int64(Date().timeIntervalSince1970 * 1000) }
