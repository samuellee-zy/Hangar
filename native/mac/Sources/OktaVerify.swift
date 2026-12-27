#if CEF_COMPARISON
import AppKit
import Security

/// A separate path from ordinary external links. Never give a verification
/// request to a generic URL handler, a pasteboard, a log or browser history.
enum OktaVerify {
  static let identifier = "com.okta.mobile"
  enum Failure: Error {
    case unavailable, untrusted, launch, unsupported
    var message: String {
      switch self {
      case .unavailable: "Okta Verify isn’t installed. Install it through your organization or choose another sign-in method."
      case .untrusted: "Hangar couldn’t verify the signature of Okta Verify. Check with your IT team or choose another sign-in method."
      case .launch: "Okta Verify couldn’t open. Start it from Applications, then try FastPass again on this page."
      case .unsupported: "Hangar couldn’t open that verification request. Open Okta Verify and try FastPass again on this page."
      }
    }
  }

  // Only the device challenge. In particular, never start enrollment or
  // accept a callback address. Keep the opaque value byte-for-byte intact.
  static func challenge(_ raw: String) -> URL? {
    guard raw.utf8.count <= 32_768, raw.utf8.allSatisfy({ (33...126).contains($0) }),
      let url = URL(string: raw, encodingInvalidCharacters: false), url.absoluteString == raw,
      let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
      parts.scheme?.lowercased() == "com-okta-authenticator",
      parts.user == nil, parts.password == nil, parts.port == nil, parts.fragment == nil,
      (parts.host == nil && parts.percentEncodedPath == "/deviceChallenge") ||
        (parts.percentEncodedHost?.lowercased() == "devicechallenge" && parts.path.isEmpty),
      let items = parts.queryItems, items.count == 1, let item = items.first,
      item.name == "challengeRequest", let value = item.value, !value.isEmpty,
      value.utf8.allSatisfy({ byte in
        (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte)
          || [43, 45, 46, 47, 61, 95].contains(byte)
      })
    else { return nil }
    return url
  }

  static func signedApp(_ path: URL) -> Bool {
    var code: SecStaticCode?
    var requirement: SecRequirement?
    let rule = #"anchor apple generic and identifier "com.okta.mobile" and certificate leaf[subject.OU] = "B7F62B65BN""#
    guard path.isFileURL, path.pathExtension == "app",
      SecStaticCodeCreateWithPath(path as CFURL, [], &code) == errSecSuccess, let code,
      SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess, let requirement,
      SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), requirement) == errSecSuccess,
      let info = Bundle(url: path)?.infoDictionary,
      info["CFBundleIdentifier"] as? String == identifier,
      let types = info["CFBundleURLTypes"] as? [[String: Any]]
    else { return false }
    return types.contains { ($0["CFBundleURLSchemes"] as? [String])?.contains("com-okta-authenticator") == true }
  }

  @MainActor static func application() async throws -> URL {
    let standard = URL(fileURLWithPath: "/Applications/Okta Verify.app", isDirectory: true)
    guard let selected = FileManager.default.fileExists(atPath: standard.path)
      ? standard : NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier)
    else { throw Failure.unavailable }
    let path = selected.resolvingSymlinksInPath()
    let valid = await Task.detached(priority: .userInitiated) { signedApp(path) }.value
    guard valid else { throw Failure.untrusted }
    return path
  }

  #if !HANGAR_FIXTURE
    @MainActor static func open(_ challenge: URL?, whileCurrent current: () -> Bool) async throws {
      let app = try await application()
      guard current() else { return }
      let configuration = NSWorkspace.OpenConfiguration()
      configuration.promptsUserIfNeeded = false
      do {
        if let challenge {
          _ = try await NSWorkspace.shared.open([challenge], withApplicationAt: app, configuration: configuration)
        } else {
          _ = try await NSWorkspace.shared.openApplication(at: app, configuration: configuration)
        }
      } catch { throw Failure.launch }
    }
  #endif
}

/// One foreground decision per requesting browser. The CEF side invalidates
/// both pending and accepted requests when that document goes away.
@MainActor
final class OktaVerification {
  private var sheets: [Int32: NSAlert] = [:]
  private var opening = Set<Int32>()
  private var nextPrompt: [Int32: ContinuousClock.Instant] = [:]
  var problem: ((String) -> Void)?
  #if HANGAR_FIXTURE
    var record: ((String) -> Void)?
    var cancelLoopback = false
    private var delayedAnswers: [Int32: () -> Void] = [:]
  #endif

  func dismiss(_ browser: Int32) {
    nextPrompt.removeValue(forKey: browser)
    guard let alert = sheets.removeValue(forKey: browser) else { return }
    #if HANGAR_FIXTURE
      // Deliver a late consent result only after the source document has
      // actually gone away. No wall-clock assumptions about navigation.
      if let answer = delayedAnswers.removeValue(forKey: browser) {
        record?("invalidated")
        answer()
      }
    #else
      alert.window.sheetParent?.endSheet(alert.window, returnCode: .cancel)
    #endif
  }

  static func prompt(site: String, service: String, loopback: Bool) -> NSAlert {
    let alert = NSAlert()
    if loopback {
      alert.messageText = "Allow \(site) to contact apps on this Mac?"
      alert.informativeText = "\(service) uses Okta FastPass to reach Okta Verify. This site could also contact other local services on your Mac. Your browser may remember this choice for this profile."
    } else {
      alert.messageText = "Open Okta Verify?"
      alert.informativeText = "\(site) requested verification for \(service). Continue only if you started this sign-in. Return to Hangar when verification is complete."
    }
    alert.addButton(withTitle: loopback ? "Allow" : "Open Okta Verify").keyEquivalent = ""
    alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
    return alert
  }

  func request(site: String, service: String, raw: String?, browser: Int32, window: NSWindow?,
               current: @escaping () -> Bool, reply: @escaping (Bool) -> Void) {
    let loopback = raw == nil
    let challenge = raw.flatMap(OktaVerify.challenge)
    guard current(), sheets[browser] == nil, !opening.contains(browser),
      nextPrompt[browser].map({ $0 <= .now }) ?? true else { reply(false); return }
    guard loopback || challenge != nil else {
      problem?(OktaVerify.Failure.unsupported.message)
      reply(false)
      return
    }
    let alert = Self.prompt(site: site, service: service, loopback: loopback)
    #if HANGAR_FIXTURE
      // Disposable profiles must never launch a real authenticator, even
      // when a public site sends a real request.
      guard site == "fictional-organization.okta.com", record != nil else { reply(false); return }
    #else
      guard let window, window.isKeyWindow, window.attachedSheet == nil else {
        problem?("Return to the sign-in page and choose FastPass again to verify on this Mac.")
        reply(false)
        return
      }
    #endif
    sheets[browser] = alert
    let finish: (NSApplication.ModalResponse) -> Void = { [weak self, weak alert] result in
      guard let self, let alert, self.sheets[browser] === alert else { reply(false); return }
      self.sheets.removeValue(forKey: browser)
      guard current(), result == .alertFirstButtonReturn else {
        self.nextPrompt[browser] = .now + .seconds(1)
        if current() { self.problem?("Verification cancelled. Try FastPass again or choose another method on this page.") }
        reply(false)
        return
      }
      reply(loopback)
      guard let challenge, current() else { return }
      self.nextPrompt[browser] = .now + .seconds(1)
      self.open(challenge, browser: browser, current: current)
    }
    #if HANGAR_FIXTURE
      let cancel = loopback ? cancelLoopback : challenge?.query == "challengeRequest=cancel"
      record?(cancel ? "cancel" : loopback ? "loopback" : "prompt")
      if challenge?.query == "challengeRequest=stale" {
        delayedAnswers[browser] = { finish(.alertFirstButtonReturn) }
      } else { finish(cancel ? .alertSecondButtonReturn : .alertFirstButtonReturn) }
    #else
      alert.beginSheetModal(for: window, completionHandler: finish)
      DispatchQueue.main.asyncAfter(deadline: .now() + 90) { [weak alert, weak window] in
        guard let alert, let window, window.attachedSheet === alert.window else { return }
        window.endSheet(alert.window, returnCode: .cancel)
      }
    #endif
  }

  func open(_ challenge: URL? = nil, browser: Int32, current: @escaping () -> Bool) {
    guard current(), opening.insert(browser).inserted else { return }
    Task { [weak self] in
      guard let self else { return }
      defer { self.opening.remove(browser) }
      #if HANGAR_FIXTURE
        if current() { self.record?(challenge == nil ? "start" : "open") }
      #else
        do {
          try await OktaVerify.open(challenge, whileCurrent: current)
        } catch {
          if current() { self.problem?(((error as? OktaVerify.Failure) ?? .launch).message) }
        }
      #endif
    }
  }
}
#endif
