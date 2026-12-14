import AppKit
import CoreImage
import Foundation
import Security
import SwiftUI

@MainActor final class WhatsAppHelper {
  let account: String
  let process = Process()
  private let input = Pipe()
  private let output = Pipe()
  private var pending: [String: CheckedContinuation<[String: Any], Error>] = [:]
  private var stopped = false
  private(set) var remote: String?
  let events: ([String: Any]) throws -> Void

  init(
    account: String, remote: String?, key: Data, path: URL, pair: Bool,
    events: @escaping ([String: Any]) throws -> Void
  ) throws {
    self.account = account
    self.remote = remote
    self.events = events
    guard key.count == 32,
      let tool = Bundle.main.privateFrameworksURL?.appendingPathComponent("Hangar WhatsApp Helper"),
      FileManager.default.isExecutableFile(atPath: tool.path)
    else { throw LabError("The signed WhatsApp helper is unavailable. Open the provider pane.") }
    process.executableURL = tool
    process.arguments = [path.path]
    process.environment = ["PATH": "/usr/bin:/bin"]
    process.standardInput = input
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
    try process.run()
    try? input.fileHandleForReading.close()
    try? output.fileHandleForWriting.close()
    let handle = output.fileHandleForReading
    let stream = AsyncStream<Data>(bufferingPolicy: .bufferingOldest(40)) { continuation in
      DispatchQueue.global(qos: .utility).async {
        defer { continuation.finish() }
        var buffer = Data()
        while true {
          let data = handle.availableData
          if data.isEmpty { break }
          buffer.append(data)
          while let end = buffer.firstIndex(of: 10) {
            guard end - buffer.startIndex <= 2_100_000 else { return }
            let row = Data(buffer[..<end])
            buffer.removeSubrange(...end)
            if case .dropped = continuation.yield(row) { return }
          }
          if buffer.count > 2_100_000 { return }
        }
      }
    }
    Task { [weak self] in
      for await row in stream {
        guard let self, !self.stopped else { break }
        do { try self.accept(row) } catch {
          self.stop()
          break
        }
      }
      self?.stop()
    }
    do {
      try write([
        "version": 1, "op": "start", "account": account,
        "key": key.map { String(format: "%02x", $0) }.joined(), "remote": remote ?? "",
        "pair": pair,
      ])
    } catch {
      stop()
      throw error
    }
  }
  private func write(_ message: [String: Any]) throws {
    guard !stopped, process.isRunning else {
      throw LabError("The WhatsApp helper stopped. Reconnect to continue.")
    }
    var bytes = try JSONSerialization.data(withJSONObject: message)
    guard bytes.count <= 120000 else { throw LabError("The WhatsApp request was too large.") }
    bytes.append(10)
    try input.fileHandleForWriting.write(contentsOf: bytes)
  }
  private func accept(_ bytes: Data) throws {
    guard let value = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
      value["version"] as? Int == 1, value["account"] as? String == account
    else { throw LabError("Unexpected WhatsApp helper reply.") }
    if let id = value["id"] as? String {
      guard let call = pending.removeValue(forKey: id) else { return }
      if let result = value["result"] as? [String: Any], remote != nil,
        value["remote"] as? String == remote
      {
        call.resume(returning: result)
      } else {
        call.resume(throwing: LabError("WhatsApp could not confirm this request."))
      }
    } else {
      if let identity = value["remote"] as? String {
        guard !identity.isEmpty, identity.utf8.count < 160, remote == nil || remote == identity
        else { throw LabError("The linked WhatsApp account changed.") }
        remote = identity
      }
      try events(value)
    }
  }
  var available: Bool { !stopped && process.isRunning }
  func stop() {
    guard !stopped else { return }
    stopped = true
    try? input.fileHandleForWriting.close()
    if process.isRunning { process.terminate() }
    let calls = pending
    pending.removeAll()
    for call in calls.values {
      call.resume(throwing: LabError("WhatsApp disconnected before confirming the request."))
    }
  }
  func request(_ op: String, input: [String: Any]) async throws -> [String: Any] {
    guard let remote, available else {
      throw LabError("Pair or reconnect the WhatsApp account first.")
    }
    let id = UUID().uuidString
    var packet = input
    packet.merge([
      "op": op, "id": id, "account": account, "remote": remote, "version": 1,
      "deadline": epochMs + 25000,
    ]) { _, b in b }
    let timeout = Task {
      do { try await Task.sleep(for: .seconds(26)) } catch { return }
      pending.removeValue(forKey: id)?.resume(
        throwing: LabError("WhatsApp did not confirm this request before the deadline."))
    }
    defer { timeout.cancel() }
    return try await withTaskCancellationHandler {
      try Task.checkCancellation()
      return try await withCheckedThrowingContinuation { continuation in
        do {
          try write(packet)
          pending[id] = continuation
        } catch { continuation.resume(throwing: error) }
      }
    } onCancel: {
      Task { @MainActor in
        self.pending.removeValue(forKey: id)?.resume(throwing: CancellationError())
      }
    }
  }
}

extension ConnectorProbe {
  func protocolFile(_ c: BrowserConnection, root: URL) -> URL {
    root.appendingPathComponent("Messages", isDirectory: true).appendingPathComponent(
      digest(Data(key(c).utf8)) + ".whatsapp.sqlite")
  }
  func whatsapp(_ c: BrowserConnection, root: URL, pair: Bool = false) throws -> WhatsAppHelper {
    let id = key(c)
    guard c.catalogId == "whatsapp", isConfigured(c) else {
      throw LabError("The WhatsApp connection is unavailable.")
    }
    if let helper = helpers[id], helper.available { return helper }
    let prior = try Vault.get(id)
    guard pair || prior?.remoteID != nil else {
      throw LabError("Pair message access with WhatsApp in Connections.")
    }
    let dbKey: Data
    if let saved = prior?.databaseKey {
      dbKey = saved
    } else {
      var bytes = Data(count: 32)
      guard
        bytes.withUnsafeMutableBytes({ SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) })
          == errSecSuccess
      else { throw LabError("Cannot create an encryption key.") }
      dbKey = bytes
      try Vault.put(
        Credential(
          remoteID: nil, databaseKey: bytes, token: "", identity: "Awaiting pairing",
          generation: UInt64.random(in: 1 ... .max), provider: "whatsapp", capabilities: []), id: id
      )
    }
    let file = protocolFile(c, root: root)
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    let generation = UUID()
    helperRuns[id] = generation
    let helper = try WhatsAppHelper(
      account: id, remote: prior?.remoteID, key: dbKey, path: file, pair: pair
    ) { [weak self] row in
      guard let self, self.helperRuns[id] == generation, self.isConfigured(c),
        let saved = try Vault.get(id), saved.databaseKey == dbKey
      else { throw LabError("WhatsApp access changed.") }
      switch row["event"] as? String {
      case "qr":
        guard pair, let code = row["code"] as? String, code.utf8.count < 4096 else {
          throw LabError("Invalid pairing code.")
        }
        self.pairingCodes[id] = code
        self.status = "Scan with WhatsApp → Linked devices."
      case "connected", "bound":
        guard let verified = row["remote"] as? String,
          saved.remoteID == nil || saved.remoteID == verified
        else { throw LabError("The linked account changed.") }
        if saved.remoteID == nil {
          guard pair else { throw LabError("Pair WhatsApp first.") }
          try Vault.put(
            Credential(
              remoteID: verified, databaseKey: dbKey, token: "", identity: verified,
              generation: UInt64.random(in: 1 ... .max), provider: "whatsapp",
              capabilities: [
                "contacts.list", "messaging.list", "messaging.groups", "messaging.history",
                "messaging.groupHistory", "search.query",
              ]), id: id)
        }
        self.pairingCodes[id] = nil
        self.status = "Linked to " + verified
      case "revoked":
        self.pairingCodes[id] = nil
        try self.disconnect(c, root: root)
        self.status = "WhatsApp revoked this linked device."
      case "offline":
        self.status = "WhatsApp is offline. Previously synchronized history is available."
      case "pairing-ended":
        self.pairingCodes[id] = nil
        self.helpers.removeValue(forKey: id)?.stop()
        self.status = "Pairing ended. Choose Pair to retry."
      default: break
      }
    }
    helpers[id] = helper
    return helper
  }
  func allowWhatsAppSending(_ c: BrowserConnection) throws {
    let id = key(c)
    guard isConfigured(c), let saved = try Vault.get(id), saved.provider == "whatsapp",
      saved.remoteID != nil
    else { throw LabError("Pair WhatsApp first.") }
    let caps = Array(
      Set(saved.capabilities + ["messaging.send", "messaging.open", "messaging.openGroup"]))
    try Vault.put(
      Credential(
        remoteID: saved.remoteID, databaseKey: saved.databaseKey, token: "",
        identity: saved.identity, generation: UInt64.random(in: 1 ... .max),
        provider: saved.provider, capabilities: caps), id: id)
  }
  func stopHelpers() {
    for helper in helpers.values { helper.stop() }
    helpers.removeAll()
    helperRuns.removeAll()
    pairingCodes.removeAll()
  }
}

struct WhatsAppPairing: View {
  @ObservedObject var probe: ConnectorProbe
  let connection: BrowserConnection
  private func image(_ code: String) -> NSImage? {
    guard
      let filter = CIFilter(
        name: "CIQRCodeGenerator",
        parameters: ["inputMessage": Data(code.utf8), "inputCorrectionLevel": "M"]),
      let qr = filter.outputImage,
      let cg = CIContext().createCGImage(qr, from: qr.extent)
    else { return nil }
    return NSImage(cgImage: cg, size: qr.extent.size)
  }
  var body: some View {
    Text(
      "Link this account from WhatsApp on your phone. Its message access is separate from the website login."
    )
    Button("Pair or reconnect WhatsApp") {
      guard let root = probe.profileDirectory else { return }
      do { _ = try probe.whatsapp(connection, root: root, pair: true) } catch {
        probe.status = error.localizedDescription
      }
    }
    if let code = probe.pairingCodes[probe.key(connection)], let qr = image(code) {
      Image(nsImage: qr).interpolation(.none).resizable().frame(width: 210, height: 210).padding(14)
        .background(.white).accessibilityLabel("WhatsApp linked-device pairing code")
    }
    Button("Allow conversation creation and sending") {
      do {
        try probe.allowWhatsAppSending(connection)
        probe.status = "Sending is enabled for this linked account."
      } catch { probe.status = error.localizedDescription }
    }
  }
}
