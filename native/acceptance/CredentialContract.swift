// No network or Keychain dependencies. Run the real refresh code against
// temporary in-memory records and deterministic provider replies.
import Foundation

struct LabError: Error {
  let message: String
  init(_ message: String) { self.message = message }
}

@MainActor private final class Fixture {
  var record: Credential?
  var writes = 0
  var requests = 0
  let renewals = CredentialRenewals()
  var reply: [String: Any] = [
    "ok": true, "token_type": "user", "access_token": "updated", "refresh_token": "rotated", "expires_in": 43200,
  ]
  var onRequest: () throws -> Void = {}

  init(_ provider: String = "slack") {
    record = Credential(remoteID: provider == "gmail" ? "a@example.test" : "team/user",
      databaseKey: Data(repeating: 5, count: 32), clientId: "test-client", clientSecret: "gmail-only",
      refreshToken: "abc+/=&", expires: .distantPast, token: "previous", identity: "a@example.test",
      generation: 1, provider: provider,
      capabilities: provider == "gmail" ? ["search.query"] : ["messaging.list", "messaging.history"])
  }

  func read(provider: String = "slack") async throws -> Credential {
    try await renewals.current(id: "test-account", provider: provider, load: { self.record }, save: {
      self.writes += 1
      self.record = $0
    }, send: { request in
      self.requests += 1
      let content = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
      let slack = provider == "slack"
      precondition(request.httpMethod == "POST" && request.url?.scheme == "https")
      precondition(request.url?.host == (slack ? "slack.com" : "oauth2.googleapis.com"))
      precondition(content.contains("client_id=test-client") && content.contains("grant_type=refresh_token"))
      precondition(content.contains("refresh_token=abc%2B%2F%3D%26"))
      precondition(content.contains("client_secret=") == !slack)
      try await Task.sleep(for: .milliseconds(25))
      try self.onRequest()
      return self.reply
    })
  }

  func reject() async throws {
    do {
      _ = try await read()
      preconditionFailure("Invalid renewal succeeded")
    } catch is LabError {}
  }
}

@main private enum CredentialContract {
  @MainActor static func main() async throws {
    let shared = Fixture()
    let first = Task { try await shared.read() }
    let second = Task { try await shared.read() }
    while shared.requests == 0 { await Task.yield() }
    first.cancel()
    do { _ = try await first.value; preconditionFailure("Cancelled caller succeeded") }
    catch is CancellationError {}
    let next = try await second.value
    let cached = try await shared.read()
    precondition(shared.requests == 1 && shared.writes == 1 && next.token == "updated")
    precondition(cached.token == next.token && cached.refreshToken == "rotated")
    precondition(cached.generation == 1 && cached.capabilities == ["messaging.list", "messaging.history"]
      && cached.databaseKey?.count == 32)

    let narrower = Fixture()
    narrower.reply["scope"] = "im:read,chat:write,users:read"
    let limited = try await narrower.read()
    precondition(limited.capabilities == ["messaging.list"] && narrower.record?.refreshToken == "rotated")
    let permissions = "im:read,im:write mpim:write\tchat:write"
    precondition(Credential.permissions(for: "slack", scope: permissions, writing: false) == ["messaging.list"])
    precondition(Credential.permissions(for: "slack", scope: permissions, writing: true) ==
      ["messaging.list", "messaging.open", "messaging.openGroup", "messaging.send"])
    precondition(Credential.permissions(for: "gmail", scope: permissions, writing: true).isEmpty)
    precondition(Credential.expiration(Double.infinity) == nil && Credential.expiration(Double.nan) == nil)

    let nested = Fixture()
    nested.reply = ["ok": true, "authed_user": [
      "token_type": "user", "access_token": "nested", "refresh_token": "new", "id": "user", "expires_in": 43200,
    ] as [String: Any], "team": ["id": "team"]]
    let user = try await nested.read()
    precondition(user.token == "nested" && user.refreshToken == "new")
    precondition(!user.matches(provider: "slack", remote: "team/other"))
    precondition(!user.matches(provider: "gmail", remote: "team/user"))
    precondition(user.grant(for: "test-client", remote: "team/user") == nil)

    let gmail = Fixture("gmail")
    gmail.reply = ["access_token": "updated", "expires_in": 3600,
      "scope": "https://www.googleapis.com/auth/gmail.readonly"]
    let refreshed = try await gmail.read(provider: "gmail")
    precondition(refreshed.grant(for: "test-client", remote: "a@example.test") == "abc+/=&")
    precondition(refreshed.grant(for: "new-client", remote: "a@example.test") == nil)
    precondition(refreshed.grant(for: "test-client", remote: "different@example.test") == nil)
    var old = refreshed
    old.remoteID = nil
    precondition(old.matches(provider: "gmail", remote: old.identity))
    precondition(!old.matches(provider: "gmail", remote: "someone-else@example.test"))

    let disconnected = Fixture()
    disconnected.onRequest = { [weak disconnected] in disconnected?.record = nil }
    try await disconnected.reject()
    precondition(disconnected.record == nil && disconnected.writes == 0)
    let replaced = Fixture()
    replaced.onRequest = { [weak replaced] in
      replaced?.record = Credential(token: "replacement", identity: "test", generation: 2,
        provider: "slack", capabilities: [])
    }
    try await replaced.reject()
    precondition(replaced.record?.token == "replacement" && replaced.writes == 0)

    let revoked = Fixture()
    revoked.onRequest = { throw RenewalFailure.revoked }
    try await revoked.reject()
    try await revoked.reject()
    precondition(revoked.requests == 1 && revoked.writes == 1 && revoked.record?.refreshToken == nil)
    precondition(revoked.record?.databaseKey != nil && revoked.record?.remoteID == "team/user")
    precondition(RenewalFailure.isRevoked("invalid_grant") && !RenewalFailure.isRevoked("ratelimited"))
    let offline = Fixture()
    offline.onRequest = { throw URLError(.notConnectedToInternet) }
    do { _ = try await offline.read(); preconditionFailure("Simulated network failure succeeded") }
    catch is URLError {}
    precondition(offline.writes == 0 && offline.record?.refreshToken != nil)
    offline.onRequest = {}
    _ = try await offline.read()
    precondition(offline.requests == 2 && offline.writes == 1)

    for invalid in [["token_type": "bot"], ["team": ["id": "other"]], ["id": "other"],
      ["scope": 42], ["scope": "chat:write"], ["scope": ""], ["refresh_token": ""],
      ["expires_in": 0], ["expires_in": true], ["ok": false]] as [[String: Any]] {
      let fixture = Fixture()
      fixture.reply.merge(invalid) { _, replacement in replacement }
      try await fixture.reject()
      precondition(fixture.writes == 0 && fixture.record?.token == "previous")
    }
    print("Passed Slack rotation, Gmail reuse, cancellation, expiry, revocation, offline recovery and account isolation.")
  }
}
