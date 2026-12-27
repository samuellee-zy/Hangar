import CryptoKit
import Foundation
import Network

enum PushEncryption {
  static func open(_ envelope: [String: Any], registration: PushRegistration) throws -> String {
    let malformed = LabError("Unreadable encrypted Web Push message.")
    guard let encoded = envelope["rawData"] as? String, let raw = Data(base64Encoded: encoded),
      raw.count <= 65536
    else { throw malformed }
    let headers = Dictionary(
      (envelope["appData"] as? [[String: String]] ?? []).compactMap { item -> (String, String)? in
        guard let k = item["key"], let v = item["value"] else { return nil }
        return (k.lowercased(), v)
      }, uniquingKeysWith: { _, newer in newer })
    func param(_ header: String, _ name: String) -> String? {
      headers[header]?.split(separator: ";").compactMap { field -> String? in
        let parts = field.split(separator: "=", maxSplits: 1).map {
          $0.trimmingCharacters(in: .whitespaces)
        }
        return parts.count == 2 && parts[0] == name ? parts[1] : nil
      }.first
    }
    let legacy =
      headers["content-encoding"] == "aesgcm"
      || headers["content-encoding"] == nil && headers["crypto-key"] != nil
    let salt: Data
    let sender: Data
    let records: Data
    let recordSize: Int
    if legacy {
      guard let dh = param("crypto-key", "dh").flatMap(Data.init(pushBase64:)),
        let s = param("encryption", "salt").flatMap(Data.init(pushBase64:)), s.count == 16
      else { throw malformed }
      let size = param("encryption", "rs").flatMap(Int.init) ?? 4096
      guard (3...65536).contains(size) else { throw malformed }
      salt = s
      sender = dh
      recordSize = size + 16
      records = raw
    } else {
      guard raw.count >= 86, raw[20] == 65 else { throw malformed }
      salt = raw.subdata(in: 0..<16)
      recordSize = raw[16..<20].reduce(0) { ($0 << 8) | Int($1) }
      sender = raw.subdata(in: 21..<86)
      records = raw.subdata(in: 86..<raw.count)
      guard recordSize > 17, records.count <= recordSize else { throw malformed }
    }
    let privateKey = try P256.KeyAgreement.PrivateKey(rawRepresentation: registration.privateKey)
    let shared = try privateKey.sharedSecretFromKeyAgreement(
      with: P256.KeyAgreement.PublicKey(x963Representation: sender))
    let receiver = privateKey.publicKey.x963Representation
    let context =
      legacy ? Data("P-256\0".utf8) + Data([0, 65]) + receiver + Data([0, 65]) + sender : Data()
    let secretInfo =
      legacy
      ? Data("Content-Encoding: auth\0".utf8) : Data("WebPush: info\0".utf8) + receiver + sender
    let ikm = shared.hkdfDerivedSymmetricKey(
      using: SHA256.self, salt: registration.auth, sharedInfo: secretInfo, outputByteCount: 32)
    let key = HKDF<SHA256>.deriveKey(
      inputKeyMaterial: ikm, salt: salt,
      info: Data((legacy ? "Content-Encoding: aesgcm\0" : "Content-Encoding: aes128gcm\0").utf8)
        + context, outputByteCount: 16)
    let nonce = HKDF<SHA256>.deriveKey(
      inputKeyMaterial: ikm, salt: salt, info: Data("Content-Encoding: nonce\0".utf8) + context,
      outputByteCount: 12
    ).withUnsafeBytes { Data($0) }
    var output = Data()
    for start in stride(from: 0, to: records.count, by: recordSize) {
      let end = min(records.count, start + recordSize)
      let ciphertext = records[start..<end]
      guard ciphertext.count > 16,
        !(legacy && end == records.count && ciphertext.count == recordSize)
      else { throw malformed }
      var iv = nonce
      var number = UInt64(start / recordSize)
      for index in (4..<12).reversed() {
        iv[index] ^= UInt8(truncatingIfNeeded: number)
        number >>= 8
      }
      let box = try AES.GCM.SealedBox(
        nonce: AES.GCM.Nonce(data: iv), ciphertext: ciphertext.dropLast(16),
        tag: ciphertext.suffix(16))
      let clear = try AES.GCM.open(box, using: key)
      if legacy {
        guard clear.count >= 2 else { throw malformed }
        let skip = 2 + (Int(clear[0]) << 8) + Int(clear[1])
        guard skip <= clear.count, clear[2..<skip].allSatisfy({ $0 == 0 }) else { throw malformed }
        output.append(contentsOf: clear.dropFirst(skip))
      } else {
        guard let marker = clear.lastIndex(where: { $0 != 0 }), clear[marker] == 2 else {
          throw malformed
        }
        output.append(clear.prefix(upTo: marker))
      }
    }
    guard let text = String(data: output, encoding: .utf8) else { throw malformed }
    return text
  }
}

@MainActor final class PushReceiver {
  private let socket = NWConnection(host: "mtalk.google.com", port: 5228, using: .tls)
  private let api: PushRegistrationAPI
  private let registration: PushRegistration
  private let event: ([String: Any]) throws -> Void
  private let closed: () -> Void
  private var stopped = false
  private var initial = true
  private var loggedIn = false
  private var stream = 0
  private var buffer = Data()
  private var lastPacket = Date()
  private var heartbeat: Task<Void, Never>?

  init(
    _ registration: PushRegistration, _ api: PushRegistrationAPI,
    event: @escaping ([String: Any]) throws -> Void, closed: @escaping () -> Void
  ) {
    self.registration = registration
    self.api = api
    self.event = event
    self.closed = closed
  }
  func start() {
    socket.stateUpdateHandler = { [weak self] state in
      Task { @MainActor in
        guard let self, !self.stopped else { return }
        switch state {
        case .ready:
          do {
            self.send(
              try self.api.bytes(
                "login",
                [self.registration.device, self.registration.securityToken, self.registration.seen])
            )
            self.read()
          } catch { self.fail() }
        case .failed, .waiting: self.fail()
        default: break
        }
      }
    }
    socket.start(queue: .main)
    heartbeat = Task { [weak self] in
      while !Task.isCancelled {
        do { try await Task.sleep(for: .seconds(30)) } catch { return }
        guard let self, !self.stopped else { return }
        let age = Date().timeIntervalSince(self.lastPacket)
        if age > (self.loggedIn ? 600 : 30) {
          self.fail()
          return
        }
        if self.loggedIn && age >= 300,
          let data = try? self.api.bytes("heartbeat", [0, self.stream, 0])
        {
          self.send(data)
        }
      }
    }
  }
  func stop() {
    stopped = true
    heartbeat?.cancel()
    socket.stateUpdateHandler = nil
    socket.cancel()
  }
  private func fail() {
    guard !stopped else { return }
    stop()
    closed()
  }
  private func send(_ data: Data) {
    socket.send(
      content: data,
      completion: .contentProcessed { [weak self] error in
        if error != nil { Task { @MainActor in self?.fail() } }
      })
  }
  private func read() {
    socket.receive(minimumIncompleteLength: 1, maximumLength: 16384) {
      [weak self] bytes, _, eof, error in
      Task { @MainActor in
        guard let self, !self.stopped else { return }
        do {
          if let bytes {
            self.buffer.append(bytes)
            try self.consume()
          }
          if eof || error != nil { self.fail() } else { self.read() }
        } catch { self.fail() }
      }
    }
  }
  private func consume() throws {
    let invalid = LabError("Invalid Firebase stream.")
    guard buffer.count <= 96 * 1024 else { throw invalid }
    if initial, let first = buffer.first {
      guard first == 41 || first == 38 else { throw invalid }
      buffer = Data(buffer.dropFirst())
      initial = false
    }
    while buffer.count >= 2 {
      let tag = Int(buffer[0])
      var length = 0
      var pos = 1
      while true {
        guard pos < buffer.count else { return }
        guard pos <= 3 else { throw invalid }
        let b = Int(buffer[pos])
        length |= (b & 127) << (7 * (pos - 1))
        pos += 1
        if b < 128 { break }
      }
      guard length <= 65536 else { throw invalid }
      guard buffer.count >= pos + length else { return }
      let bytes = Array(buffer[pos..<(pos + length)])
      buffer = Data(buffer.dropFirst(pos + length))
      let row = try api.call("message", [tag, bytes]).toDictionary() as? [String: Any] ?? [:]
      lastPacket = Date()
      stream += 1
      switch tag {
      case 3:
        guard row["error"] == nil else { throw invalid }
        loggedIn = true
      case 0: send(try api.bytes("heartbeat", [1, stream, row["status"] ?? 0]))
      case 8:
        guard loggedIn else { throw invalid }
        try event(row)
      case 4, 10: throw invalid
      default: break
      }
    }
  }
}
