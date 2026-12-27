import AppKit
#if HANGAR_FIXTURE
  import Security
#endif
import SwiftUI
import UserNotifications

extension BrowserConnection {
  var notificationTarget: [String: String] {
    ["service": id, "store": storeId, "catalog": catalogId]
  }
}

extension Lab {
  func followNotification(_ target: [String: String]) {
    if let path = target["download"], path.hasPrefix("/") {
      let file = URL(fileURLWithPath: path)
      if FileManager.default.fileExists(atPath: path) {
        NSWorkspace.shared.activateFileViewerSelecting([file])
        return
      }
      showWindow()
      problem = "The downloaded file has moved or was removed."
      return
    }
    guard let connection = profile.state.connections.first(where: {
      $0.id == target["service"] && $0.storeId == target["store"] && $0.catalogId == target["catalog"]
    }) else { return }
    showWindow()
    openService(connection.id)
    focusPage()
  }
}

private final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
  func applicationDidFinishLaunching(_ notification: Notification) {
    UNUserNotificationCenter.current().delegate = self
    #if HANGAR_FIXTURE
      if ProcessInfo.processInfo.environment["HANGAR_BACKGROUND_FIXTURE"] == "1" {
        NSApp.setActivationPolicy(.accessory)
        NSApp.hide(nil)
        return
      }
    #endif
    NSApp.activate(ignoringOtherApps: true)
  }
  func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    completionHandler([.banner, .list])
  }
  func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void) {
    guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
      let target = response.notification.request.content.userInfo as? [String: String]
    else { completionHandler(); return }
    Task { @MainActor in
      Lab.running?.followNotification(target)
      completionHandler()
    }
  }
  #if CEF_COMPARISON
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
      if let lab = Lab.running,
        lab.profile.preference("behaviour", "confirmQuit", fallback: false)
          || lab.sessions.values.contains(where: {
            $0.hasCall || $0.playing || $0.downloads.contains(where: { $0.state == "Downloading" })
          })
      {
        let alert = NSAlert()
        alert.messageText = "Quit Hangar?"
        alert.informativeText =
          "Quitting closes all connections, including active calls, playback and downloads."
        alert.addButton(withTitle: "Keep Hangar open")
        alert.addButton(withTitle: "Quit")
        if alert.runModal() != .alertSecondButtonReturn { return .terminateCancel }
      }
      Lab.running?.prepareToQuit()
      HGStopChromium {
        sender.reply(toApplicationShouldTerminate: true)
      }
      return .terminateLater
    }
  #endif
  func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
    Lab.running?.lifecycle.actionsMenu()
  }
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    !(Lab.running?.profile.preference("behaviour", "closeToTray", fallback: false) ?? false)
  }
}

@main
struct HangarEntry {
  @MainActor static func main() {
    #if HANGAR_FIXTURE
      // An ad hoc binary has a new signature after every edit. Never let its
      // synthetic Chromium stores prompt for access to the user's Keychain.
      guard let home = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"],
        home.hasPrefix("/private/tmp/hg-"),
        URL(fileURLWithPath: home).deletingLastPathComponent().path == "/private/tmp",
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
        let directory = realpath(support.path, nil)
      else { exit(2) }
      let temporary = String(cString: directory) == home + "/Library/Application Support"
      free(directory)
      guard temporary, SecKeychainSetUserInteractionAllowed(false) == errSecSuccess else { exit(2) }
    #endif
    #if NATIVE_RELEASE
      let urls = linksFromArguments(arguments: Array(CommandLine.arguments.dropFirst())).compactMap(
        URL.init(string:))
      if !urls.isEmpty, let id = Bundle.main.bundleIdentifier,
        NSRunningApplication.runningApplications(withBundleIdentifier: id).contains(where: {
          $0.processIdentifier != getpid() && !$0.isTerminated
        })
      {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.createsNewApplicationInstance = false
        NSWorkspace.shared.open(
          urls, withApplicationAt: Bundle.main.bundleURL, configuration: config
        ) { _, error in exit(error == nil ? 0 : 1) }
        RunLoop.main.run()
        return
      }
    #endif
    #if CEF_COMPARISON
      HGPrepareApplication()
    #endif
    HangarApp.main()
  }
}
struct HangarApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
  private let startup: Result<Lab, Error>
  init() {
    let args = CommandLine.arguments
    if args.count == 3 && args[1] == "--export-layouts" {
      do {
        try exportLayoutStudies(to: URL(fileURLWithPath: args[2], isDirectory: true))
        exit(0)
      } catch {
        FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
        exit(1)
      }
    }
    startup = Result { try Lab() }
  }
  var body: some Scene {
    Window(labName, id: "workspace") {
      switch startup {
      case .success(let lab): LabView(lab: lab, profile: lab.profile)
      case .failure(let error):
        ContentUnavailableView(
          "Workspace could not open", systemImage: "exclamationmark.triangle",
          description: Text(error.localizedDescription)
        ).padding()
      }
    }.defaultSize(width: 1100, height: 760)
      .windowToolbarStyle(.unifiedCompact(showsTitle: false))
      .windowToolbarLabelStyle(fixed: .iconOnly)
      #if NATIVE_RELEASE
        .commands {
          if case .success(let lab) = startup { WorkspaceMenus(lab: lab) }
        }
      #endif
  }
}
