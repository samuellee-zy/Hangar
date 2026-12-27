import Foundation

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
  private(set) var capabilities: [String]

  static func permissions(for provider: String, scope: String, writing: Bool) -> [String] {
    let scopes = Set(scope.split { $0.isWhitespace || $0 == "," }.map(String.init))
    if provider == "gmail" {
      return scopes.contains("https://www.googleapis.com/auth/gmail.readonly") ? ["search.query"] : []
    }
    guard provider == "slack", scopes.contains("im:read") else { return [] }
    let mappings = [
      ("im:read", "messaging.list"), ("im:history", "messaging.history"),
      ("mpim:history", "messaging.groupHistory"), ("mpim:read", "messaging.groups"),
      ("users:read", "contacts.list"), ("search:read", "search.query"),
      ("im:write", "messaging.open"), ("mpim:write", "messaging.openGroup"),
      ("chat:write", "messaging.send"),
    ]
    return mappings.compactMap { name, capability in
      scopes.contains(name) && (writing || !name.hasSuffix(":write")) ? capability : nil
    }
  }

  static func expiration(_ value: Any?) -> Date? {
    guard let seconds = value as? NSNumber, CFGetTypeID(seconds) != CFBooleanGetTypeID(),
      seconds.doubleValue.isFinite, seconds.doubleValue > 0,
      seconds.doubleValue < Date.distantFuture.timeIntervalSinceNow else { return nil }
    return Date().addingTimeInterval(seconds.doubleValue)
  }

  func matches(provider: String, remote: String) -> Bool {
    guard self.provider == provider else { return false }
    if let remoteID { return remoteID == remote }
    // An older Gmail record still has an email. A Slack display name by
    // itself cannot prove membership of the same workspace and user.
    return provider == "gmail" && identity.lowercased() == remote
  }

  func grant(for client: String, remote: String) -> String? {
    guard clientId == client, matches(provider: "gmail", remote: remote),
      let refreshToken, !refreshToken.isEmpty else { return nil }
    return refreshToken
  }

  var reconnect: LabError {
    let name = provider == "slack" ? "Slack" : "Gmail"
    return LabError(name + " message access expired. Reconnect this account in Message access.")
  }

  func renewalRequest() throws -> URLRequest {
    guard ["gmail", "slack"].contains(provider),
      let clientId, !clientId.isEmpty, let refreshToken, !refreshToken.isEmpty else { throw reconnect }
    var fields = ["client_id": clientId, "grant_type": "refresh_token", "refresh_token": refreshToken]
    if provider == "gmail", let clientSecret, !clientSecret.isEmpty { fields["client_secret"] = clientSecret }
    let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
    var request = URLRequest(url: URL(string: provider == "slack"
      ? "https://slack.com/api/oauth.v2.access" : "https://oauth2.googleapis.com/token")!, timeoutInterval: 20)
    request.httpMethod = "POST"
    request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    request.httpBody = Data(fields.map {
      $0.key + "=" + ($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
    }.joined(separator: "&").utf8)
    return request
  }

  func renewed(_ response: [String: Any]) throws -> Credential {
    let slack = provider == "slack"
    let payload = slack ? (response["authed_user"] as? [String: Any] ?? response) : response
    guard let token = payload["access_token"] as? String, !token.isEmpty, token.utf8.count <= 8192,
      let expiry = Self.expiration(payload["expires_in"]) else { throw reconnect }
    let rotated = payload["refresh_token"] as? String
    if slack {
      guard response["ok"] as? Bool == true,
        (payload["token_type"] as? String ?? "user") == "user",
        let rotated, !rotated.isEmpty, rotated != refreshToken else { throw reconnect }
      if let id = payload["id"] as? String, let remoteID, !remoteID.hasSuffix("/" + id) {
        throw reconnect
      }
      if let team = (response["team"] as? [String: Any])?["id"] as? String,
        let remoteID, !remoteID.hasPrefix(team + "/") { throw reconnect }
    }
    var updated = self
    updated.token = token
    updated.expires = expiry
    // A provider may omit unchanged scopes. Explicit scopes can remove
    // capabilities, but only an interactive grant may add them.
    if let scope = payload["scope"] {
      guard let scope = scope as? String else { throw reconnect }
      let granted = Self.permissions(for: provider, scope: scope, writing: true)
      guard !granted.isEmpty else { throw reconnect }
      updated.capabilities = capabilities.filter(granted.contains)
    }
    if let rotated, !rotated.isEmpty {
      guard rotated.utf8.count <= 8192 else { throw reconnect }
      updated.refreshToken = rotated
    }
    return updated
  }
}

enum RenewalFailure: Error {
  case revoked
  static func isRevoked(_ code: String) -> Bool {
    ["invalid_grant", "invalid_refresh_token", "refresh_token_revoked", "token_revoked"].contains(code)
  }
}

/// Slack uses rotating refresh tokens. Two simultaneous reads of one login
/// must share the same request, even if one of the readers goes away.
@MainActor
final class CredentialRenewals {
  private struct Pending {
    let generation: UInt64
    let operation: Task<Credential, Error>
  }
  private var pending = [String: Pending]()

  func current(id: String, provider: String,
    load: @escaping @MainActor () throws -> Credential?,
    save: @escaping @MainActor (Credential) throws -> Void,
    send: @escaping @MainActor (URLRequest) async throws -> [String: Any]
  ) async throws -> Credential {
    try Task.checkCancellation()
    guard let record = try load(), record.provider == provider else {
      throw LabError("Connect message access for this account.")
    }
    guard ["gmail", "slack"].contains(provider), let expiry = record.expires,
      expiry.timeIntervalSinceNow < 60 else { return record }

    func unchanged() throws -> Credential {
      guard let current = try load(), current.generation == record.generation,
        current.provider == provider, current.remoteID == record.remoteID else {
        throw LabError("The message connection changed during renewal. Try again.")
      }
      return current
    }
    let work: Task<Credential, Error>
    if let inFlight = pending[id], inFlight.generation == record.generation {
      work = inFlight.operation
    } else {
      let request = try record.renewalRequest()
      work = Task { @MainActor in
        defer {
          if self.pending[id]?.generation == record.generation { self.pending[id] = nil }
        }
        let response: [String: Any]
        do { response = try await send(request) }
        catch RenewalFailure.revoked {
          var latest = try unchanged()
          guard latest.token == record.token else { return latest }
          // Only an explicit revocation invalidates the stored grant. Keep the
          // account binding and local data key so reconnect can safely resume.
          latest.refreshToken = nil
          try save(latest)
          throw record.reconnect
        }
        let current = try unchanged()
        guard current.token == record.token else { return current }
        let renewed = try current.renewed(response)
        try save(renewed)
        return renewed
      }
      pending[id] = Pending(generation: record.generation, operation: work)
    }
    let result = try await work.value
    try Task.checkCancellation()
    guard try unchanged().token == result.token else { throw record.reconnect }
    return result
  }
}
