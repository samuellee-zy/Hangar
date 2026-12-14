import Darwin
// The native profile lock covers the socket lifetime. Only same-user clients may issue lab commands.
import Foundation

@MainActor
final class ControlSocket {
  private final class Client {
    let source: DispatchSourceRead
    var buffer = Data()
    var commands: [TimeInterval] = []
    var pending: Task<Void, Never>?
    init(_ source: DispatchSourceRead) { self.source = source }
  }
  private let listener: DispatchSourceRead
  private var clients: [Int32: Client] = [:]
  private let state: () -> [String: Any]
  private let command: ([String: Any]) async throws -> Void
  private var last: Data?
  private static let maxLine = 16 * 1024

  init(
    directory: URL, state: @escaping () -> [String: Any],
    command: @escaping ([String: Any]) async throws -> Void
  ) throws {
    self.state = state
    self.command = command
    let path = directory.appendingPathComponent("control.sock").path
    var address = sockaddr_un()
    let pathSize = MemoryLayout.size(ofValue: address.sun_path)
    guard path.utf8.count < pathSize else {
      throw LabError("The native control socket path is too long.")
    }
    var old = stat()
    if lstat(path, &old) == 0 {
      guard old.st_mode & S_IFMT == S_IFSOCK, old.st_uid == getuid(), unlink(path) == 0 else {
        throw LabError("Unexpected file at the native socket path.")
      }
    }
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw LabError("Cannot create the native control socket.") }
    address.sun_family = sa_family_t(AF_UNIX)
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    withUnsafeMutableBytes(of: &address.sun_path) { bytes in
      bytes.copyBytes(from: path.utf8CString.map { UInt8(bitPattern: $0) })
    }
    let bound = withUnsafePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    guard bound == 0, chmod(path, 0o600) == 0, listen(fd, 8) == 0,
      fcntl(fd, F_SETFL, O_NONBLOCK) == 0
    else {
      close(fd)
      throw LabError("Cannot listen on the private control socket.")
    }
    _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
    listener = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
    listener.setEventHandler { [weak self] in self?.acceptClient(fd) }
    listener.setCancelHandler { close(fd) }
    listener.resume()
  }
  private func acceptClient(_ server: Int32) {
    let fd = accept(server, nil, nil)
    guard fd >= 0 else { return }
    var uid = uid_t()
    var gid = gid_t()
    var yes: Int32 = 1
    guard clients.count < 8, getpeereid(fd, &uid, &gid) == 0, uid == getuid(),
      fcntl(fd, F_SETFL, O_NONBLOCK) == 0,
      setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout.size(ofValue: yes)))
        == 0
    else {
      close(fd)
      return
    }
    _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
    let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
    clients[fd] = Client(source)
    source.setEventHandler { [weak self] in self?.receive(fd) }
    source.setCancelHandler { close(fd) }
    source.resume()
    if let initial = encode(["type": "state", "state": state()]) { send(initial, fd) }
  }
  private func receive(_ fd: Int32) {
    guard let client = clients[fd] else { return }
    var bytes = [UInt8](repeating: 0, count: 4096)
    let n = read(fd, &bytes, bytes.count)
    guard n > 0 else {
      if n == 0 || errno != EAGAIN { drop(fd) }
      return
    }
    client.buffer.append(contentsOf: bytes.prefix(n))
    while let eol = client.buffer.firstIndex(of: 10) {
      let line = client.buffer.prefix(upTo: eol)
      guard line.count <= Self.maxLine else {
        drop(fd)
        return
      }
      client.buffer.removeSubrange(...eol)
      let now = ProcessInfo.processInfo.systemUptime
      client.commands.removeAll { now - $0 >= 10 }
      guard client.commands.count < 20 else {
        drop(fd)
        return
      }
      client.commands.append(now)
      do {
        guard let packet = try JSONSerialization.jsonObject(with: line) as? [String: Any],
          packet["type"] as? String == "command", let payload = packet["command"] as? [String: Any]
        else { throw LabError("Invalid control message.") }
        let previous = client.pending
        client.pending = Task { @MainActor [weak self] in
          await previous?.value
          // A Shortcut may write one complete command and immediately close its socket.
          guard let self else { return }
          do {
            try await self.command(payload)
            self.publish()
          } catch {
            if self.clients[fd] === client,
              let message = self.encode(["type": "error", "error": error.localizedDescription])
            {
              self.send(message, fd)
            }
          }
        }
      } catch {
        if let data = encode(["type": "error", "error": error.localizedDescription]) {
          send(data, fd)
        }
      }
      if clients[fd] == nil { return }
    }
    if client.buffer.count > Self.maxLine { drop(fd) }
  }
  private func encode(_ object: [String: Any]) -> Data? {
    guard var data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    else { return nil }
    data.append(10)
    return data
  }
  func publish() {
    guard !clients.isEmpty, let data = encode(["type": "state", "state": state()]), last != data
    else { return }
    last = data
    for fd in Array(clients.keys) { send(data, fd) }
  }
  private func send(_ data: Data, _ fd: Int32) {
    let sent = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
    if sent != data.count { drop(fd) }
  }
  private func drop(_ fd: Int32) { clients.removeValue(forKey: fd)?.source.cancel() }
  deinit {
    listener.cancel()
    for client in clients.values { client.source.cancel() }
  }
}
