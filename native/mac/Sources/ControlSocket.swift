import Darwin
// The native profile lock covers the socket lifetime. Only same-user clients may issue lab commands.
import Foundation

@MainActor
final class ControlSocket {
  private final class Client {
    let source: DispatchSourceRead
    let writer: DispatchSourceWrite
    var writing = false
    var outputClosed = false
    var stalled: DispatchWorkItem?
    var output: [(bytes: Data, state: Bool)] = []
    var offset = 0
    var lastState: Data?
    var buffer = Data()
    var commands: [TimeInterval] = []
    var pending: Task<Void, Never>?
    init(fd: Int32) {
      source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
      writer = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: .main)
      // The descriptor must stay open until both dispatch sources have stopped.
      let stopped = DispatchGroup()
      stopped.enter()
      stopped.enter()
      source.setCancelHandler { stopped.leave() }
      writer.setCancelHandler { stopped.leave() }
      stopped.notify(queue: .main) { close(fd) }
    }
    func cancel() {
      stalled?.cancel()
      source.cancel()
      writer.cancel()
      if !writing { writer.resume() }
    }
  }
  private let listener: DispatchSourceRead
  private var clients: [Int32: Client] = [:]
  private let state: () -> [String: Any]
  private let command: ([String: Any]) async throws -> Void
  private static let maxLine = 16 * 1024
  private static let maxOutput = 4 * 1024 * 1024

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
    let client = Client(fd: fd)
    clients[fd] = client
    client.source.setEventHandler { [weak self] in self?.receive(fd) }
    client.writer.setEventHandler { [weak self] in self?.flush(fd) }
    client.source.resume()
    if let initial = encode(["type": "state", "state": state()]) { send(initial, fd, state: true) }
  }
  private func receive(_ fd: Int32) {
    guard let client = clients[fd] else { return }
    var bytes = [UInt8](repeating: 0, count: 4096)
    while clients[fd] === client {
      let n = read(fd, &bytes, bytes.count)
      if n < 0 && errno == EINTR { continue }
      guard n > 0 else {
        if n == 0 || errno != EAGAIN { drop(fd) }
        return
      }
      client.buffer.append(contentsOf: bytes.prefix(n))
      parseCommands(client, fd)
      if !client.outputClosed { return }
    }
  }
  private func parseCommands(_ client: Client, _ fd: Int32) {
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
    guard !clients.isEmpty, let data = encode(["type": "state", "state": state()])
    else { return }
    for fd in Array(clients.keys) { send(data, fd, state: true) }
  }
  private func send(_ data: Data, _ fd: Int32, state: Bool = false) {
    guard let client = clients[fd], !client.outputClosed else { return }
    if state {
      guard client.lastState != data else { return }
      client.lastState = data
      // Keep a partially sent line intact. Replace only a waiting snapshot, never a reply.
      if client.output.last?.state == true, client.output.count > 1 || client.offset == 0 {
        client.output.removeLast()
      }
    }
    guard client.output.reduce(data.count, { $0 + $1.bytes.count }) <= Self.maxOutput else {
      drop(fd)
      return
    }
    client.output.append((data, state))
    if !client.writing { flush(fd) }
  }
  private func flush(_ fd: Int32) {
    guard let client = clients[fd], !client.outputClosed else { return }
    while let first = client.output.first {
      let sent = first.bytes.withUnsafeBytes {
        Darwin.write(fd, $0.baseAddress!.advanced(by: client.offset), $0.count - client.offset)
      }
      if sent < 0 && errno == EINTR { continue }
      if sent < 0 && errno == EAGAIN {
        if !client.writing {
          client.writing = true
          let timeout = DispatchWorkItem { [weak self, weak client] in
            guard let self, let client, self.clients[fd] === client, client.writing else { return }
            self.drop(fd)
          }
          client.stalled = timeout
          DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: timeout)
          client.writer.resume()
        }
        return
      }
      guard sent > 0 else {
        // A shortcut can send its last command and close before our initial
        // snapshot or a concurrent state change is written. Drain complete
        // lines with the usual limits, outside any current parsing callback.
        client.outputClosed = true
        DispatchQueue.main.async { [weak self] in
          guard let self, self.clients[fd] === client else { return }
          self.receive(fd)
          self.drop(fd)
        }
        return
      }
      client.offset += sent
      if client.offset == first.bytes.count {
        client.output.removeFirst()
        client.offset = 0
      }
    }
    if client.writing {
      client.stalled?.cancel()
      client.stalled = nil
      client.writing = false
      client.writer.suspend()
    }
  }
  private func drop(_ fd: Int32) { clients.removeValue(forKey: fd)?.cancel() }
  deinit {
    listener.cancel()
    for client in clients.values { client.cancel() }
  }
}
