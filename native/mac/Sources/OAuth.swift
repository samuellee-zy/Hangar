// Desktop PKCE uses the system browser. The callback only consumes the pending, state-matched request.
import AppKit
import AuthenticationServices
import CryptoKit
import Network

private func base64URL(_ data: Data) -> String {
  data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(
    of: "/", with: "_"
  ).replacingOccurrences(of: "=", with: "")
}
private func nonce() -> String { base64URL(Data((0..<48).map { _ in UInt8.random(in: 0...255) })) }

@MainActor
final class OAuth: NSObject, ASWebAuthenticationPresentationContextProviding {
  private var session: ASWebAuthenticationSession?
  private var listener: NWListener?
  private var sockets: [ObjectIdentifier: NWConnection] = [:]
  private var result: CheckedContinuation<(String, String), Error>?
  private var timeout: Task<Void, Never>?
  private let state = nonce()
  let verifier = nonce()
  var requestWriting = false
  var needsConsent = false

  func authorize(slack: Bool, clientId: String) async throws -> (String, String) {
    try Task.checkCancellation()
    return try await withCheckedThrowingContinuation { pending in
      result = pending
      timeout = Task { [weak self] in
        try? await Task.sleep(for: .seconds(180))
        if !Task.isCancelled { self?.finish(.failure(LabError("Sign-in timed out."))) }
      }
      if slack {
        let redirect = "hangar://oauth/slack"
        let login = loginURL(slack: true, clientId: clientId, redirect: redirect)
        let browser = ASWebAuthenticationSession(url: login, callback: .customScheme("hangar")) {
          [weak self] url, _ in
          Task { @MainActor in
            guard let self else { return }
            guard let url, let reply = self.code(url: url, redirect: redirect) else {
              self.cancel()
              return
            }
            self.finish(reply)
          }
        }
        session = browser
        browser.presentationContextProvider = self
        if !browser.start() {
          finish(.failure(LabError("Could not start system browser sign-in.")))
        }
      } else {
        do {
          let parameters = NWParameters.tcp
          parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
          let server = try NWListener(using: parameters)
          listener = server
          server.stateUpdateHandler = { [weak self, weak server] status in
            MainActor.assumeIsolated {
              guard let self, let server, self.listener === server else { return }
              switch status {
              case .ready:
                guard let port = server.port else {
                  self.cancel()
                  return
                }
                let redirect = "http://127.0.0.1:" + String(port.rawValue) + "/oauth/callback"
                if !NSWorkspace.shared.open(
                  self.loginURL(slack: false, clientId: clientId, redirect: redirect))
                {
                  self.cancel()
                }
              case .failed: self.finish(.failure(LabError("Could not open the loopback callback.")))
              default: break
              }
            }
          }
          server.newConnectionHandler = { [weak self, weak server] connection in
            MainActor.assumeIsolated {
              guard let self, self.result != nil, let port = server?.port, self.sockets.count < 8
              else {
                connection.cancel()
                return
              }
              self.sockets[ObjectIdentifier(connection)] = connection
              connection.start(queue: .main)
              self.receive(connection, port: port.rawValue, buffer: Data())
            }
          }
          server.start(queue: .main)
        } catch { finish(.failure(error)) }
      }
    }
  }

  func loginURL(slack: Bool, clientId: String, redirect: String) -> URL {
    var url = URLComponents(
      string: slack
        ? "https://slack.com/oauth/v2/authorize" : "https://accounts.google.com/o/oauth2/v2/auth")!
    var params = [
      "client_id": clientId, "response_type": "code", "state": state, "redirect_uri": redirect,
      "code_challenge": base64URL(Data(SHA256.hash(data: Data(verifier.utf8)))),
      "code_challenge_method": "S256",
    ]
    if slack {
      params["user_scope"] =
        "im:read,im:history,mpim:read,mpim:history,users:read,search:read"
        + (requestWriting ? ",im:write,mpim:write,chat:write" : "")
    } else {
      params["scope"] = "https://www.googleapis.com/auth/gmail.readonly"
      params["access_type"] = "offline"
      params["prompt"] = needsConsent ? "select_account consent" : "select_account"
    }
    url.queryItems = params.map { URLQueryItem(name: $0.key, value: $0.value) }
    return url.url!
  }
  func code(url: URL, redirect: String) -> Result<(String, String), Error>? {
    guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
    let items = parts.queryItems ?? []
    parts.query = nil
    guard parts.string == redirect,
      items.filter({ $0.name == "state" }).map(\.value) == [state]
    else { return nil }
    let codes = items.filter { $0.name == "code" }
    guard !items.contains(where: { $0.name == "error" }), codes.count == 1,
      let code = codes[0].value, !code.isEmpty, code.utf8.count <= 4096
    else { return .failure(LabError("Sign-in was declined.")) }
    return .success((code, redirect))
  }
  private func receive(_ socket: NWConnection, port: UInt16, buffer: Data) {
    socket.receive(minimumIncompleteLength: 1, maximumLength: 8192) {
      [weak self] chunk, _, end, error in
      MainActor.assumeIsolated {
        guard let self, self.result != nil else {
          socket.cancel()
          return
        }
        let bytes = buffer + (chunk ?? Data())
        guard error == nil, !bytes.isEmpty, bytes.count <= 16384 else {
          self.close(socket)
          return
        }
        guard bytes.range(of: Data([13, 10, 13, 10])) != nil else {
          if end { self.close(socket) } else { self.receive(socket, port: port, buffer: bytes) }
          return
        }
        let line = String(decoding: bytes, as: UTF8.self).components(separatedBy: "\r\n")[0].split(
          separator: " ")
        let origin = "http://127.0.0.1:" + String(port)
        let redirect = origin + "/oauth/callback"
        var reply: Result<(String, String), Error>?
        if line.count == 3, line[0] == "GET", line[1].hasPrefix("/oauth/callback?"),
          let url = URL(string: origin + String(line[1]))
        {
          reply = self.code(url: url, redirect: redirect)
        }
        let status = reply == nil ? "400 Bad Request" : "200 OK"
        let response =
          "HTTP/1.1 " + status
          + "\r\nContent-Type: text/plain\r\nCache-Control: no-store\r\nConnection: close\r\n\r\nReturn to Hangar."
        socket.send(
          content: Data(response.utf8),
          completion: .contentProcessed { _ in
            MainActor.assumeIsolated {
              self.close(socket)
              if let reply { self.finish(reply) }
            }
          })
      }
    }
  }
  private func close(_ socket: NWConnection) {
    sockets.removeValue(forKey: ObjectIdentifier(socket))
    socket.cancel()
  }
  func cancel() { finish(.failure(CancellationError())) }
  private func finish(_ value: Result<(String, String), Error>) {
    let pending = result
    result = nil
    timeout?.cancel()
    session?.cancel()
    session = nil
    listener?.cancel()
    listener = nil
    for socket in sockets.values { socket.cancel() }
    sockets.removeAll()
    pending?.resume(with: value)
  }
  func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
    NSApp.keyWindow ?? NSApp.mainWindow ?? NSWindow()
  }
}
