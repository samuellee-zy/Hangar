import CryptoKit
import Foundation
import JavaScriptCore
import Security

struct FirebaseProject: Codable, Equatable {
  var projectId = ""
  var appId = ""
  var apiKey = ""
  var messagingSenderId = ""
  var available: Bool {
    !projectId.isEmpty && projectId.utf8.count <= 63
      && projectId.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
      && [apiKey, appId, messagingSenderId].allSatisfy {
        !$0.isEmpty && $0.utf8.count <= 256 && !$0.contains(where: { $0.isWhitespace })
      }
  }
  var identifier: String {
    digest(Data([projectId, appId, apiKey, messagingSenderId].joined(separator: "/").utf8))
  }
}

extension Data {
  var pushBase64: String {
    base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(
      of: "/", with: "_"
    ).replacingOccurrences(of: "=", with: "")
  }
  init?(pushBase64 value: String) {
    let s = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    self.init(base64Encoded: s + String(repeating: "=", count: (4 - s.utf8.count % 4) % 4))
  }
}

struct PushRegistration: Codable {
  var project: String
  var origin: String
  var vapid: String
  var device: String
  var securityToken: String
  var installation: String
  var refreshToken: String
  var installationToken: String
  var expires: Date
  var token: String
  var privateKey: Data
  var auth: Data
  var seen: [String]
  func subscription() throws -> [String: String] {
    let key = try P256.KeyAgreement.PrivateKey(rawRepresentation: privateKey)
    return [
      "endpoint": "https://fcm.googleapis.com/fcm/send/" + token,
      "p256dh": key.publicKey.x963Representation.pushBase64, "auth": auth.pushBase64,
    ]
  }
}

@MainActor final class PushRegistrationAPI {
  private let network = URLSession(
    configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)
  private let js: JSContext
  private let codec: JSValue
  init() throws {
    guard let js = JSContext() else { throw LabError("Web Push could not start.") }
    js.evaluateScript(try bundledText("push-wire", "js"))
    guard js.exception == nil, let codec = js.objectForKeyedSubscript("HangarPushWire"),
      codec.isObject
    else { throw LabError("Web Push codecs could not load.") }
    self.js = js
    self.codec = codec
  }
  func call(_ name: String, _ args: [Any]) throws -> JSValue {
    js.exception = nil
    guard let result = codec.invokeMethod(name, withArguments: args), js.exception == nil else {
      throw LabError("Invalid Web Push packet.")
    }
    return result
  }
  func bytes(_ name: String, _ args: [Any]) throws -> Data {
    guard let array = try call(name, args).toArray() as? [UInt8] else {
      throw LabError("Invalid Web Push request.")
    }
    return Data(array)
  }
  private func post(_ address: String, body: Data, headers: [String: String]) async throws -> Data {
    guard let url = URL(string: address), url.scheme == "https",
      [
        "android.clients.google.com", "firebaseinstallations.googleapis.com",
        "fcmregistrations.googleapis.com",
      ].contains(url.host)
    else { throw LabError("Unsupported Firebase endpoint.") }
    var request = URLRequest(url: url, timeoutInterval: 20)
    request.httpMethod = "POST"
    request.httpBody = body
    for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
    let (stream, response) = try await network.bytes(for: request)
    guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
      throw LabError("Firebase rejected Web Push registration. Check the project in Notifications.")
    }
    var data = Data()
    for try await byte in stream {
      guard data.count < 65536 else { throw LabError("Oversize Firebase response.") }
      data.append(byte)
    }
    return data
  }
  private func json(
    _ address: String, _ project: FirebaseProject, _ input: [String: Any],
    _ headers: [String: String] = [:]
  ) async throws -> [String: Any] {
    let data = try await post(
      address, body: JSONSerialization.data(withJSONObject: input),
      headers: headers.merging([
        "x-goog-api-key": project.apiKey, "Content-Type": "application/json",
      ]) { _, b in b })
    guard let response = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw LabError("Invalid Firebase reply.")
    }
    return response
  }
  private func expiry(_ response: [String: Any]) throws -> Date {
    guard let raw = response["expiresIn"] as? String, raw.hasSuffix("s"),
      let seconds = Double(raw.dropLast()), seconds.isFinite, seconds >= 60
    else { throw LabError("Invalid Firebase token lifetime.") }
    return Date().addingTimeInterval(seconds)
  }
  func refresh(_ registration: PushRegistration, _ project: FirebaseProject) async throws
    -> PushRegistration
  {
    let path =
      "https://firebaseinstallations.googleapis.com/v1/projects/" + project.projectId
      + "/installations/" + registration.installation + "/authTokens:generate"
    let response = try await json(
      path, project, ["installation": ["sdkVersion": "w:0.6.6", "appId": project.appId]],
      ["Authorization": "FIS_v2 " + registration.refreshToken])
    guard let token = response["token"] as? String, !token.isEmpty else {
      throw LabError("Firebase did not renew Web Push credentials.")
    }
    var next = registration
    next.installationToken = token
    next.expires = try expiry(response)
    return next
  }
  func register(_ project: FirebaseProject, vapid: String, origin: String) async throws
    -> PushRegistration
  {
    guard project.available, let serverKey = Data(pushBase64: vapid),
      (try? P256.KeyAgreement.PublicKey(x963Representation: serverKey)) != nil
    else { throw LabError("Invalid Web Push configuration.") }
    let raw = try await post(
      "https://android.clients.google.com/checkin",
      body: bytes("checkinRequest", [TimeZone.current.identifier]),
      headers: ["Content-Type": "application/x-protobuf"])
    let info = try call("checkinReply", [Array(raw)]).toDictionary() as? [String: Any]
    guard let device = info?["androidId"] as? String, UInt64(device) != nil,
      let secret = info?["securityToken"] as? String, UInt64(secret) != nil
    else { throw LabError("FCM did not identify the new receiver.") }
    let form =
      "app=org.chromium.linux&X-subtype=wp%3Adev.hangar.mac%23" + UUID().uuidString + "&device="
      + device + "&sender=" + serverKey.pushBase64
    let response = try await post(
      "https://android.clients.google.com/c2dm/register3", body: Data(form.utf8),
      headers: [
        "Content-Type": "application/x-www-form-urlencoded",
        "Authorization": "AidLogin " + device + ":" + secret,
      ])
    let reply = String(decoding: response, as: UTF8.self).trimmingCharacters(
      in: .whitespacesAndNewlines)
    guard reply.hasPrefix("token="), reply.count > 6 else {
      throw LabError("FCM did not accept the receiver registration.")
    }
    var seed = Data((0..<17).map { _ in UInt8.random(in: 0...255) })
    seed[0] = 0x70 | (seed[0] & 0x0f)
    let fis = try await json(
      "https://firebaseinstallations.googleapis.com/v1/projects/" + project.projectId
        + "/installations", project,
      [
        "appId": project.appId, "authVersion": "FIS_v2", "sdkVersion": "w:0.6.6",
        "fid": String(seed.pushBase64.prefix(22)),
      ])
    guard let fid = fis["fid"] as? String, fid.utf8.count == 22, Data(pushBase64: fid) != nil,
      !fid.contains("/"), let refresh = fis["refreshToken"] as? String,
      let access = fis["authToken"] as? [String: Any], let token = access["token"] as? String
    else { throw LabError("Firebase did not authorize this installation.") }
    let key = P256.KeyAgreement.PrivateKey()
    let auth = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
    let web = [
      "applicationPubKey": serverKey.pushBase64, "auth": auth.pushBase64,
      "p256dh": key.publicKey.x963Representation.pushBase64,
      "endpoint": "https://fcm.googleapis.com/fcm/send/" + String(reply.dropFirst(6)),
    ]
    let registration = try await json(
      "https://fcmregistrations.googleapis.com/v1/projects/" + project.projectId + "/registrations",
      project, ["web": web], ["x-goog-firebase-installations-auth": token])
    guard let endpoint = registration["token"] as? String, !endpoint.isEmpty else {
      throw LabError("Firebase did not return a subscription.")
    }
    return try PushRegistration(
      project: project.identifier, origin: origin, vapid: vapid, device: device,
      securityToken: secret, installation: fid, refreshToken: refresh, installationToken: token,
      expires: expiry(access), token: endpoint, privateKey: key.rawRepresentation, auth: auth,
      seen: [])
  }
}

enum PushVault {
  private static func query(_ id: String) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "dev.hangar.mac") + ".webpush",
      kSecAttrAccount as String: id,
    ]
  }
  static func load(_ id: String) throws -> PushRegistration? {
    var q = query(id)
    q[kSecReturnData as String] = true
    var result: CFTypeRef?
    let status = SecItemCopyMatching(q as CFDictionary, &result)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess, let data = result as? Data else {
      throw LabError("Web Push credentials are unavailable in Keychain.")
    }
    return try JSONDecoder().decode(PushRegistration.self, from: data)
  }
  static func save(_ item: PushRegistration?, _ id: String) throws {
    let q = query(id)
    guard let item else {
      let status = SecItemDelete(q as CFDictionary)
      guard status == errSecSuccess || status == errSecItemNotFound else {
        throw LabError("Web Push credentials could not be removed.")
      }
      return
    }
    let attrs: [String: Any] = [
      kSecValueData as String: try JSONEncoder().encode(item),
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    ]
    var status = SecItemUpdate(q as CFDictionary, attrs as CFDictionary)
    if status == errSecItemNotFound {
      status = SecItemAdd(q.merging(attrs) { _, b in b } as CFDictionary, nil)
    }
    guard status == errSecSuccess else {
      throw LabError("Web Push credentials could not be saved.")
    }
  }
}
