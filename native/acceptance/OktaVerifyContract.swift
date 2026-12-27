import AppKit

/// Only verifies code identity and presentation. Never starts an app or
/// submits a verification request, even with --installed.
@main struct OktaVerifyContract {
  @MainActor static func main() async throws {
    let path = "com-okta-authenticator:/deviceChallenge?challengeRequest=synthetic.part.test"
    let authority = "com-okta-authenticator://deviceChallenge?challengeRequest=synthetic.payload-test_2"
    for raw in [path, authority, path + "%3D", path + "+/="] {
      precondition(OktaVerify.challenge(raw)?.absoluteString == raw, "Rejected a device request")
    }
    for raw in [
      "com-okta-authenticator:/", "com-okta-authenticator:/enroll?challengeRequest=synthetic",
      path + "#fragment", path + "&callback=https://example.org", path + "&challengeRequest=second",
      path + "%0A", path + "%00", path + " ", path + ";", path + String(repeating: "x", count: 32_768),
      "com-okta-authenticator:/deviceChallenge?challengeRequest=",
      "com-okta-authenticator:/deviceChallenge?request=synthetic",
      "com-okta-authenticator:deviceChallenge?challengeRequest=synthetic",
      authority.replacingOccurrences(of: "deviceChallenge", with: "deviceChallenge.example.org"),
      authority.replacingOccurrences(of: "deviceChallenge", with: "a@deviceChallenge"),
      authority.replacingOccurrences(of: "deviceChallenge", with: "deviceChallenge:443"),
      path.replacingOccurrences(of: "com-okta-authenticator", with: "com-okta-authenticator-other"),
      path.replacingOccurrences(of: "com-okta-authenticator", with: "https"),
      "file:///Applications/Okta%20Verify.app", "javascript:void(0)"
    ] {
      precondition(OktaVerify.challenge(raw) == nil, "Accepted a non-verification link")
    }
    precondition(!OktaVerify.signedApp(URL(fileURLWithPath: "/System/Applications/Calculator.app")))
    precondition(!OktaVerify.signedApp(URL(fileURLWithPath: "/missing-app.app")))
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.prohibited)
    for local in [true, false] {
      let alert = OktaVerification.prompt(site: "tenant.okta.com", service: "Gmail", loopback: local)
      precondition(alert.buttons.count == 2 && alert.buttons.last?.keyEquivalent == "\u{1b}")
      precondition(alert.buttons.first?.title == (local ? "Allow" : "Open Okta Verify"))
      precondition((alert.messageText + alert.informativeText).contains("tenant.okta.com"))
      precondition(alert.informativeText.contains("Gmail"))
    }
    // Exercise the shipping guard with no presentation window. Neither
    // branch is allowed to launch, and errors must not echo the request.
    let verifier = OktaVerification()
    var errors = [String]()
    verifier.problem = { errors.append($0) }
    for (raw, active) in [(Optional(path), false), (path, true), (nil, true), (path + "&other=bad", true)] {
      var replies = [Bool]()
      verifier.request(site: "tenant.okta.com", service: "Gmail", raw: raw, browser: 9, window: nil,
        current: { active }, reply: { replies.append($0) })
      precondition(replies == [false])
    }
    precondition(errors.count == 3 && errors.allSatisfy { !$0.contains("synthetic") && !$0.contains("challengeRequest") })
    verifyConsentDecisions()
    if CommandLine.arguments.contains("--installed") {
      _ = try await OktaVerify.application()
      print("Verified installed app signature, identity and scheme registration without launching.")
    }
    print("Passed scoped verification links, invalid inputs, missing and unrelated apps, and both consent prompts.")
  }
}

// The parent is never ordered on screen. Capture AppKit's actual sheet
// presentation without activating the app or contacting a local service.
@MainActor private final class VerificationWindow: NSWindow {
  var foreground = true
  private var presented: NSWindow?
  private var complete: ((NSApplication.ModalResponse) -> Void)?
  override var isKeyWindow: Bool { foreground }
  override var attachedSheet: NSWindow? { presented }

  override func beginSheet(_ sheetWindow: NSWindow, completionHandler handler: ((NSApplication.ModalResponse) -> Void)? = nil) {
    precondition(presented == nil && handler != nil)
    presented = sheetWindow
    complete = handler
  }

  func finish(_ answer: NSApplication.ModalResponse) {
    precondition(presented != nil && complete != nil)
    let callback = complete
    presented = nil
    complete = nil
    callback?(answer)
  }
}

@MainActor private func verifyConsentDecisions() {
  let parent = VerificationWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 520),
                                  styleMask: [.titled], backing: .buffered, defer: true)
  let verifier = OktaVerification()
  var current = true
  var replies = [Bool]()
  func ask(_ id: Int32) {
    // No challenge link is ever provided. Only the mock permission
    // callback receives the result of the AppKit decision.
    verifier.request(site: "tenant.okta.com", service: "Gmail", raw: nil, browser: id,
                     window: parent, current: { current }, reply: { replies.append($0) })
  }
  parent.foreground = false
  ask(1)
  precondition(replies == [false] && parent.attachedSheet == nil)
  parent.foreground = true
  ask(2)
  precondition(parent.attachedSheet != nil)
  ask(2)
  ask(3)
  precondition(replies == [false, false, false])
  parent.finish(.alertFirstButtonReturn)
  precondition(replies == [false, false, false, true])
  ask(4)
  parent.finish(.alertSecondButtonReturn)
  precondition(replies.last == false && parent.attachedSheet == nil)
  ask(5)
  current = false
  parent.finish(.alertFirstButtonReturn)
  precondition(replies == [false, false, false, true, false, false])
  print("Passed AppKit consent, cancel, background, duplicate, occupied window and stale document.")
}
