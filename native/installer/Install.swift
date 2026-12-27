import AppKit
import Darwin
import Foundation
import Security

// Retain the existing journal location and unknown fields for recovery with earlier installers.
struct InstallRecord: Codable {
  var candidateHash: String
  var pendingHash: String?
  var priorNativeHash: String?
  var priorProfile: ProfileRecovery?

  func save(to url: URL) throws {
    var data = try JSONEncoder().encode(self)
    if FileManager.default.fileExists(atPath: url.path) {
      guard var existing = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any],
        let current = try JSONSerialization.jsonObject(with: data) as? [String: Any]
      else { throw InstallError("Invalid installation record.") }
      for key in ["candidateHash", "pendingHash", "priorNativeHash", "priorProfile"] {
        existing[key] = current[key]
      }
      data = try JSONSerialization.data(withJSONObject: existing)
    }
    try data.write(to: url, options: .atomic)
  }
}
struct InstallError: LocalizedError {
  let text: String
  init(_ text: String) { self.text = text }
  var errorDescription: String? { text }
}
private final class Rehearsal {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(
    "Hangar-rehearsal-" + UUID().uuidString)
}
@main struct Installer {
  private static var rehearsal: Rehearsal?
  static let fm = FileManager.default
  static let home = rehearsal?.root ?? fm.homeDirectoryForCurrentUser
  static let apps =
    rehearsal?.root.appendingPathComponent("Applications")
    ?? URL(fileURLWithPath: "/Applications", isDirectory: true)
  static let installed = apps.appendingPathComponent("Hangar.app")
  static let support = home.appendingPathComponent("Library/Application Support")
  static let state = support.appendingPathComponent("Hangar Cutover", isDirectory: true)
  static let priorNative = state.appendingPathComponent("Previous Native.app", isDirectory: true)
  static let journal = state.appendingPathComponent("installation.json")
  static let nativeSocket = support.appendingPathComponent("Hangar Native/control.sock")
  static func run(_ path: String, _ args: [String], _ check: Bool = true) throws -> (Bool, String) {
    let task = Process()
    let pipe = Pipe()
    task.executableURL = URL(fileURLWithPath: path)
    task.arguments = args
    task.standardOutput = pipe
    task.standardError = pipe
    try task.run()
    let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit()
    if check && task.terminationStatus != 0 {
      throw InstallError(
        URL(fileURLWithPath: path).lastPathComponent + " failed. "
          + String(decoding: bytes.prefix(1500), as: UTF8.self))
    }
    return (task.terminationStatus == 0, String(decoding: bytes, as: UTF8.self))
  }
  static func hash(_ app: URL) throws -> String {
    _ = try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path])
    let info = try signingInfo(app)
    guard let hash = info[kSecCodeInfoUnique] as? Data, !hash.isEmpty else {
      throw InstallError("Missing code directory hash.")
    }
    return hash.map { String(format: "%02x", $0) }.joined()
  }
  static func signingInfo(_ url: URL) throws -> NSDictionary {
    var code: SecStaticCode?
    var info: CFDictionary?
    guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
      SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
        == errSecSuccess,
      let info
    else { throw InstallError("Cannot read signing information.") }
    return info as NSDictionary
  }
  static func signingCertificate(_ url: URL) throws -> Data {
    let information = try signingInfo(url)
    guard
      let certificate = information[kSecCodeInfoCertificates]
        as? [SecCertificate],
      let leaf = certificate.first
    else { throw InstallError("A certificate-signed installer and native release are required.") }
    return SecCertificateCopyData(leaf) as Data
  }
  static func id(_ app: URL) throws -> String {
    let url = app.appendingPathComponent("Contents/Info.plist")
    guard
      let info = try PropertyListSerialization.propertyList(
        from: Data(contentsOf: url), format: nil) as? [String: Any],
      let id = info["CFBundleIdentifier"] as? String
    else { throw InstallError("Invalid application bundle.") }
    return id
  }
  static func swap(_ first: URL, _ second: URL) throws {
    guard renameatx_np(AT_FDCWD, first.path, AT_FDCWD, second.path, UInt32(RENAME_SWAP)) == 0 else {
      throw InstallError("Could not atomically exchange the two applications.")
    }
  }
  static func openInstalled() async throws {
    if rehearsal == nil {
      _ = try await NSWorkspace.shared.openApplication(at: installed, configuration: .init())
    }
  }
  // First installation only. Existing apps require a journal-verified update.
  // Leave URL handlers and the login item under the user's control in Settings.
  static func install(_ source: URL) async throws {
    try requireClosed()
    guard !fm.fileExists(atPath: installed.path) else {
      throw InstallError("Hangar is already installed. Use update to preserve the previous app.")
    }
    guard try id(source) == "dev.hangar.mac", let installer = Bundle.main.executableURL,
      try signingCertificate(source) == signingCertificate(installer)
    else { throw InstallError("Use the signed installer supplied with this Mac release.") }
    let candidate = try hash(source)
    let directory = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
      appropriateFor: installed, create: true)
    defer { try? fm.removeItem(at: directory) }
    let staged = directory.appendingPathComponent("Hangar.app")
    _ = try run("/usr/bin/ditto", [source.path, staged.path])
    guard try hash(staged) == candidate else { throw InstallError("Staging verification failed.") }

    try fm.createDirectory(at: state, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    // Write ahead of publication. An interrupted install can be retried with exactly the same app.
    if fm.fileExists(atPath: journal.path) {
      let record = try JSONDecoder().decode(InstallRecord.self, from: Data(contentsOf: journal))
      guard record.candidateHash == candidate, record.pendingHash == nil else {
        throw InstallError("A different installation is already recorded. Restore it before continuing.")
      }
    } else {
      try InstallRecord(candidateHash: candidate).save(to: journal)
    }
    try requireClosed()
    guard renameatx_np(AT_FDCWD, staged.path, AT_FDCWD, installed.path, UInt32(RENAME_EXCL)) == 0 else {
      throw InstallError("Could not install Hangar without replacing an existing app.")
    }
    try await openInstalled()
  }
  static func requireClosed() throws {
    if rehearsal == nil && !NSRunningApplication.runningApplications(withBundleIdentifier: "dev.hangar.mac").isEmpty {
      throw InstallError("Save your drafts and quit Hangar before changing the installed version.")
    }
  }
  // An explicit migration is the only permitted transition from a local
  // signing certificate to a notarized Developer ID build. The existing
  // installation must also match the existing installation record.
  static func verifyMigration(_ source: URL, installer: URL) throws {
    guard try signingInfo(installed)[kSecCodeInfoTeamIdentifier] == nil,
      let team = try signingInfo(source)[kSecCodeInfoTeamIdentifier] as? String,
      !team.isEmpty, team == (try signingInfo(installer)[kSecCodeInfoTeamIdentifier] as? String)
    else { throw InstallError("Migration requires a locally signed installation and a Developer ID release.") }
    _ = try run("/usr/sbin/spctl", ["--assess", "--type", "execute", source.path])
    _ = try run("/usr/sbin/spctl", ["--assess", "--type", "execute", installer.path])
    _ = try run("/usr/bin/xcrun", ["stapler", "validate", source.path])
  }
  static func restoreNative(restoreProfile: Bool = false) async throws {
    try restoreClosedInstallation(restoreProfile: restoreProfile)
    try await openInstalled()
  }
  private static func restoreClosedInstallation(restoreProfile: Bool) throws {
    try requireClosed()
    var record = try JSONDecoder().decode(InstallRecord.self, from: Data(contentsOf: journal))
    let current = try hash(installed)
    guard let previous = record.priorNativeHash, try hash(priorNative) == previous,
      current == record.candidateHash || current == record.pendingHash || current == previous
    else { throw InstallError("No verified previous native version is available.") }
    guard restoreProfile == (record.priorProfile != nil) else {
      throw InstallError(restoreProfile
        ? "There is no profile snapshot for this update."
        : "This update has a profile snapshot. Use rollback-native --restore-profile to keep both versions of your data.")
    }
    let activeLock = try record.priorProfile.map { _ in try ProfileRecovery.lock(ProfileRecovery.live) }
    defer { if let activeLock { close(activeLock) } }
    let staged = try record.priorProfile?.prepareRestore()
    var swapped = false
    defer { if !swapped, let staged { try? fm.removeItem(at: staged) } }
    let stagedLock = try staged.map(ProfileRecovery.lock)
    defer { if let stagedLock { close(stagedLock) } }
    if current != previous {
      let dir = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: installed, create: true)
      defer { try? fm.removeItem(at: dir) }
      let next = dir.appendingPathComponent("Hangar.app")
      _ = try run("/usr/bin/ditto", [priorNative.path, next.path])
      guard try hash(next) == previous else { throw InstallError("Native rollback verification failed.") }
      record.pendingHash = previous
      try record.save(to: journal)
      try requireClosed()
      try swap(installed, next)
      if let staged {
        do {
          try swap(ProfileRecovery.live, staged)
          swapped = true
        } catch {
          try swap(installed, next)
          throw InstallError("Could not restore the profile. The installed app is unchanged.")
        }
      }
    } else if let staged {
      // A previous attempt may have stopped just after the bundle exchange.
      try swap(ProfileRecovery.live, staged)
      swapped = true
    }
    if let staged { print("Preserved the newer profile at " + staged.path) }
    guard try hash(installed) == previous else { throw InstallError("Native rollback failed.") }
    record.candidateHash = previous
    record.pendingHash = nil
    record.priorNativeHash = nil
    record.priorProfile = nil
    try record.save(to: journal)
  }
  static func update(_ source: URL, migrating: Bool = false, backupProfile: Bool = false) async throws {
    try requireClosed()
    var record = try JSONDecoder().decode(InstallRecord.self, from: Data(contentsOf: journal))
    guard try id(installed) == "dev.hangar.mac", try id(source) == "dev.hangar.mac",
      let installer = Bundle.main.executableURL,
      try signingCertificate(source) == signingCertificate(installer)
    else { throw InstallError("Use the signed installer supplied with this native release.") }
    if migrating {
      try verifyMigration(source, installer: installer)
    } else if try signingCertificate(installed) != signingCertificate(installer) {
      throw InstallError("Signing certificate changed. For the first Developer ID release use migrate.")
    }
    let current = try hash(installed)
    let candidate = try hash(source)
    guard current == record.candidateHash || current == record.pendingHash else {
      throw InstallError("The installed release differs from the recorded version.")
    }
    if current != candidate {
      let temporary = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
        appropriateFor: installed, create: true)
      defer { try? fm.removeItem(at: temporary) }
      let next = temporary.appendingPathComponent("Hangar.app")
      _ = try run("/usr/bin/ditto", [source.path, next.path])
      guard try hash(next) == candidate else { throw InstallError("Update verification failed.") }
      let preserved = state.appendingPathComponent("Native-" + UUID().uuidString + ".app")
      defer { try? fm.removeItem(at: preserved) }
      _ = try run("/usr/bin/ditto", [installed.path, preserved.path])
      guard try hash(preserved) == current else { throw InstallError("Native backup verification failed.") }
      let activeLock = backupProfile ? try ProfileRecovery.lock(ProfileRecovery.live) : nil
      defer { if let activeLock { close(activeLock) } }
      record.priorProfile = backupProfile ? try ProfileRecovery.snapshot() : nil
      if let copy = record.priorProfile { print("Private pre-update profile at " + copy.directory.path) }
      if fm.fileExists(atPath: priorNative.path) {
        try swap(priorNative, preserved)
      } else {
        try fm.moveItem(at: preserved, to: priorNative)
      }
      record.priorNativeHash = current
      try requireClosed()
      // Either hash remains recoverable if the process stops between the swap and journal write.
      record.candidateHash = current
      record.pendingHash = candidate
      try record.save(to: journal)
      try swap(installed, next)
      guard try hash(installed) == candidate else { throw InstallError("Installed update failed verification.") }
    }
    record.candidateHash = candidate
    record.pendingHash = nil
    try record.save(to: journal)
    try await openInstalled()
  }
  private static func rehearseNative(current: URL, next: URL) async throws {
    let simulated = Rehearsal()
    rehearsal = simulated
    try fm.createDirectory(at: simulated.root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: simulated.root) }
    let newJob = simulated.root.appendingPathComponent("Library/LaunchAgents/dev.hangar.mac.plist")
    for dir in [apps, newJob.deletingLastPathComponent(), nativeSocket.deletingLastPathComponent()] {
      try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    let original = try hash(current)
    guard try hash(next) != original else { throw InstallError("Rehearsal requires two different releases.") }
    try await install(current)
    guard try hash(installed) == original, !fm.fileExists(atPath: newJob.path) else {
      throw InstallError("First installation failed or created a login item.")
    }
    do {
      try await install(next)
      throw InstallError("A fresh installation replaced an existing app.")
    } catch let error as InstallError where error.text.hasPrefix("Hangar is already installed") {}
    // Simulate an older installation journal containing extra fields.
    guard var record = try JSONSerialization.jsonObject(with: Data(contentsOf: journal)) as? [String: Any] else {
      throw InstallError("First installation did not create a valid record.")
    }
    record["extraField"] = "preserve"
    try JSONSerialization.data(withJSONObject: record).write(to: journal, options: .atomic)
    let profile = nativeSocket.deletingLastPathComponent()
    let sentinels = [newJob, profile.appendingPathComponent("workspace.json"),
      profile.appendingPathComponent("Chromium/store"), profile.appendingPathComponent("Messages/encrypted")]
    for url in sentinels {
      try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data(url.lastPathComponent.utf8).write(to: url)
    }
    try await update(next)
    guard try hash(installed) == hash(next), try hash(priorNative) == original else {
      throw InstallError("Native upgrade failed.")
    }
    try await restoreNative()
    guard try hash(installed) == original,
      let restored = try JSONSerialization.jsonObject(with: Data(contentsOf: journal)) as? [String: Any],
      restored["extraField"] as? String == "preserve", restored["priorNativeHash"] == nil
    else {
      throw InstallError("Native rollback failed.")
    }
    for url in sentinels where try Data(contentsOf: url) != Data(url.lastPathComponent.utf8) {
      throw InstallError("Native profile or login file changed.")
    }
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: profile.path)
    try Data().write(to: profile.appendingPathComponent("workspace.lock"))
    let link = profile.appendingPathComponent("Chromium/SingletonLock")
    try fm.createSymbolicLink(atPath: link.path, withDestinationPath: "stale")
    let unexpected = profile.appendingPathComponent("unexpected")
    try fm.createSymbolicLink(at: unexpected, withDestinationURL: state)
    guard (try? ProfileRecovery.snapshot()) == nil else {
      throw InstallError("An unexpected profile link was accepted.")
    }
    try fm.removeItem(at: unexpected)
    let held = try ProfileRecovery.lock(profile)
    let busy = try? ProfileRecovery.lock(profile)
    close(held)
    if let busy {
      close(busy)
      throw InstallError("The profile lock was ignored.")
    }
    try await update(next, backupProfile: true)
    let saved = try JSONDecoder().decode(InstallRecord.self, from: Data(contentsOf: journal))
    guard let copy = saved.priorProfile,
      (try? fm.destinationOfSymbolicLink(atPath: copy.directory.appendingPathComponent("Chromium/SingletonLock").path)) == nil
    else { throw InstallError("Expected an independent recovery point without process locks.") }
    let changed = Data("New browser data".utf8)
    try changed.write(to: sentinels[2])
    guard (try? restoreClosedInstallation(restoreProfile: false)) == nil, try hash(installed) == hash(next) else {
      throw InstallError("An app-only rollback left the newer profile at risk.")
    }
    let savedFile = copy.directory.appendingPathComponent("Messages/encrypted")
    try Data().write(to: savedFile)
    guard (try? copy.prepareRestore()) == nil else { throw InstallError("An incomplete recovery point was accepted.") }
    try Data("encrypted".utf8).write(to: savedFile)
    try await restoreNative(restoreProfile: true)
    let snapshots = try fm.contentsOfDirectory(at: ProfileRecovery.root, includingPropertiesForKeys: nil)
    guard try hash(installed) == original, snapshots.count == 2,
      let newer = snapshots.first(where: { $0.lastPathComponent != copy.id.uuidString }),
      try Data(contentsOf: newer.appendingPathComponent("Chromium/store")) == changed,
      try Data(contentsOf: copy.directory.appendingPathComponent("Chromium/store")) == Data("store".utf8)
    else { throw InstallError("The newer or original profile was not preserved.") }
    for url in sentinels where try Data(contentsOf: url) != Data(url.lastPathComponent.utf8) {
      throw InstallError("Profile recovery did not restore the original data.")
    }
    print("Passed fresh install, replacement refusal, signed native update and rollback, active lock and link refusal, inventory checks and two-profile recovery.")
  }
  static func main() async {
    let args = Array(CommandLine.arguments.dropFirst())
    do {
      if args.count == 3 && args[0] == "rehearse-native" {
        try await rehearseNative(current: URL(fileURLWithPath: args[1]), next: URL(fileURLWithPath: args[2]))
        return
      }
      guard args == ["rollback-native"] || args == ["rollback-native", "--restore-profile"]
          || (args.count == 2 && ["install", "update", "migrate"].contains(args[0]))
          || (args.count == 3 && args[0] == "update" && args[2] == "--backup-profile")
      else {
        throw InstallError(
          "Usage: hangar-install install <signed.app> | update <signed.app> [--backup-profile] | migrate <signed.app> | rollback-native [--restore-profile] | rehearse-native <current.app> <next.app>"
        )
      }
      let lock = open(
        support.appendingPathComponent("Hangar Cutover.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW,
        0o600)
      guard lock >= 0 else { throw InstallError("Could not open the installation lock.") }
      defer { close(lock) }
      guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
        throw InstallError("An installation or rollback is already running.")
      }
      switch args[0] {
      case "rollback-native":
        try await restoreNative(restoreProfile: args.count == 2)
      case "install":
        try await install(URL(fileURLWithPath: args[1]))
      default:
        try await update(URL(fileURLWithPath: args[1]), migrating: args[0] == "migrate", backupProfile: args.count == 3)
      }
    } catch {
      FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
      exit(1)
    }
  }
}
