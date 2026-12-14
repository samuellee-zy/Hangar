import AppKit
import Darwin
import Foundation
import Security

// Lives outside both app bundles. A journal survives interruption between the atomic swap and
// Launch Services, socket or launchd changes. Rollback can be retried after any of those steps.
struct InstallRecord: Codable {
  let previousID: String
  let previousHash: String
  var candidateHash: String
  var pendingHash: String?
  // Optional for journals created by the original Electron cutover installer.
  var priorNativeHash: String?
  let owners: [String: String]
  let oldJobExisted: Bool
  let oldJobLoaded: Bool
  let loginEnabled: Bool
}
struct InstallError: LocalizedError {
  let text: String
  init(_ text: String) { self.text = text }
  var errorDescription: String? { text }
}
private final class Rehearsal {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(
    "Hangar-rehearsal-" + UUID().uuidString)
  var owners = ["hangar": "com.hangar.desktop", "mailto": "com.apple.mail"]
  var jobs: Set<String> = ["com.hangar.desktop"]
}
@main struct Installer {
  private static var rehearsal: Rehearsal?
  static let fm = FileManager.default
  static let home = rehearsal?.root ?? fm.homeDirectoryForCurrentUser
  static let apps =
    rehearsal?.root.appendingPathComponent("Applications")
    ?? URL(fileURLWithPath: "/Applications", isDirectory: true)
  static let installed = apps.appendingPathComponent("Hangar.app")
  static let stage = apps.appendingPathComponent(".Hangar-native-stage.app")
  static let support = home.appendingPathComponent("Library/Application Support")
  static let state = support.appendingPathComponent("Hangar Cutover", isDirectory: true)
  static let priorNative = state.appendingPathComponent("Previous Native.app", isDirectory: true)
  static let backup = state.appendingPathComponent("Electron.app", isDirectory: true)
  static let preparing = state.appendingPathComponent("preparing.json")
  static let loginChoice = state.appendingPathComponent("login-choice.json")
  static let journal = state.appendingPathComponent("installation.json")
  static let oldJob = home.appendingPathComponent("Library/LaunchAgents/com.hangar.desktop.plist")
  static let newJob = home.appendingPathComponent("Library/LaunchAgents/dev.hangar.mac.plist")
  static let oldSocket = support.appendingPathComponent("Hangar/control.sock")
  static let nativeSocket = support.appendingPathComponent("Hangar Native/control.sock")
  static let domain = "gui/" + String(getuid())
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
  static func recoverPreparation() throws {
    guard !fm.fileExists(atPath: journal.path), fm.fileExists(atPath: preparing.path) else {
      return
    }
    let expected = try JSONDecoder().decode(String.self, from: Data(contentsOf: preparing))
    guard try id(installed) == "com.hangar.desktop", try hash(installed) == expected else {
      throw InstallError("The installed Electron bundle changed during preparation.")
    }
    for file in [
      stage, backup, state.appendingPathComponent("electron-login.plist"), loginChoice, preparing,
    ] where fm.fileExists(atPath: file.path) {
      try fm.removeItem(at: file)
    }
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
  static func quit(_ id: String) async throws {
    if rehearsal != nil { return }
    let apps = NSRunningApplication.runningApplications(withBundleIdentifier: id)
    for app in apps { if !app.isTerminated { _ = app.terminate() } }
    for _ in 0..<120 {
      if apps.allSatisfy({ app in
        // Launch Services can retain a stale running-application object after the process exits.
        app.isTerminated || (app.processIdentifier > 0
          && Darwin.kill(app.processIdentifier, 0) == -1 && errno == ESRCH)
      }) { return }
      try await Task.sleep(for: .milliseconds(250))
    }
    throw InstallError("Quit the running Hangar windows to finish the bundle exchange.")
  }
  static func setOwner(_ owner: String, scheme: String) async throws {
    if let rehearsal {
      rehearsal.owners[scheme] = owner
      return
    }
    guard
      let url = owner == "dev.hangar.mac" || owner == "com.hangar.desktop"
        ? installed : NSWorkspace.shared.urlForApplication(withBundleIdentifier: owner)
    else { throw InstallError("Previous URL handler unavailable for " + scheme) }
    try await NSWorkspace.shared.setDefaultApplication(at: url, toOpenURLsWithScheme: scheme)
  }
  static func isLoaded(_ label: String) throws -> Bool {
    if let rehearsal { return rehearsal.jobs.contains(label) }
    return try run("/bin/launchctl", ["print", domain + "/" + label], false).0
  }
  static func unload(_ label: String) throws {
    if let rehearsal {
      rehearsal.jobs.remove(label)
      return
    }
    if try isLoaded(label) { _ = try run("/bin/launchctl", ["bootout", domain + "/" + label]) }
  }
  static func bootstrap(_ file: URL) throws {
    if let rehearsal {
      rehearsal.jobs.insert(file.deletingPathExtension().lastPathComponent)
      return
    }
    _ = try run("/bin/launchctl", ["bootstrap", domain, file.path])
  }
  static func openInstalled() async throws {
    if rehearsal == nil {
      _ = try await NSWorkspace.shared.openApplication(at: installed, configuration: .init())
    }
  }
  static func socketOwner() throws -> String? {
    var st = stat()
    guard lstat(oldSocket.path, &st) == 0 else {
      if errno == ENOENT { return nil }
      throw InstallError("Cannot inspect compatibility socket.")
    }
    guard st.st_uid == getuid() else { throw InstallError("Unexpected socket owner.") }
    if st.st_mode & S_IFMT == S_IFLNK {
      return try fm.destinationOfSymbolicLink(atPath: oldSocket.path)
    }
    if st.st_mode & S_IFMT == S_IFSOCK { return "electron" }
    throw InstallError("Unexpected file at the compatibility socket path.")
  }
  static func install(_ source: URL, mail: Bool, login: Bool) async throws {
    guard !fm.fileExists(atPath: journal.path), !fm.fileExists(atPath: backup.path),
      !fm.fileExists(atPath: stage.path), !fm.fileExists(atPath: newJob.path)
    else {
      throw InstallError(
        "A previous installation or staging directory exists. Inspect it or resume rollback.")
    }
    guard try id(source) == "dev.hangar.mac", try id(installed) == "com.hangar.desktop" else {
      throw InstallError("Select the signed native release and the installed Electron application.")
    }
    let candidate = try hash(source)
    let previous = try hash(installed)
    guard let installer = Bundle.main.executableURL,
      try signingCertificate(source) == signingCertificate(installer)
    else {
      throw InstallError("The release and installer must use the same signing certificate.")
    }
    var owners = [String: String]()
    for scheme in mail ? ["hangar", "mailto"] : ["hangar"] {
      if let rehearsal {
        owners[scheme] = rehearsal.owners[scheme]
        continue
      }
      guard let url = NSWorkspace.shared.urlForApplication(toOpen: URL(string: scheme + ":")!),
        let owner = Bundle(url: url)?.bundleIdentifier
      else { throw InstallError("Cannot record the current handler for " + scheme) }
      owners[scheme] = owner
    }
    try fm.createDirectory(
      at: state, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try JSONEncoder().encode(previous).write(to: preparing, options: .atomic)
    _ = try run("/usr/bin/ditto", [source.path, stage.path])
    guard try hash(stage) == candidate else { throw InstallError("Staging verification failed.") }
    _ = try run("/usr/bin/ditto", [installed.path, backup.path])
    guard try hash(backup) == previous else {
      throw InstallError("Electron backup verification failed.")
    }
    let existed = fm.fileExists(atPath: oldJob.path)
    if existed {
      try fm.copyItem(at: oldJob, to: state.appendingPathComponent("electron-login.plist"))
    }
    let record = InstallRecord(
      previousID: "com.hangar.desktop", previousHash: previous, candidateHash: candidate,
      owners: owners, oldJobExisted: existed, oldJobLoaded: try isLoaded("com.hangar.desktop"),
      loginEnabled: login)
    try JSONEncoder().encode(record).write(to: journal, options: .atomic)
    try fm.removeItem(at: preparing)
    // The explicit installation entry point follows the working-day trial and graceful Quit.
    try requireClosed()
    try await quit("com.hangar.desktop")
    try unload("com.hangar.desktop")
    if existed { try fm.removeItem(at: oldJob) }
    try swap(installed, stage)
    let sock = try socketOwner()
    if sock == "electron" {
      try fm.removeItem(at: oldSocket)
    } else if sock != nil {
      throw InstallError("Compatibility socket is already redirected.")
    }
    try fm.createSymbolicLink(at: oldSocket, withDestinationURL: nativeSocket)
    for scheme in owners.keys { try await setOwner("dev.hangar.mac", scheme: scheme) }
    try JSONEncoder().encode(login).write(to: loginChoice, options: .atomic)
    if login {
      try fm.createDirectory(
        at: newJob.deletingLastPathComponent(), withIntermediateDirectories: true)
      let job: [String: Any] = [
        "Label": "dev.hangar.mac",
        "ProgramArguments": [installed.appendingPathComponent("Contents/MacOS/Hangar").path],
        "RunAtLoad": true,
      ]
      try PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0).write(
        to: newJob, options: .atomic)
      try bootstrap(newJob)
    } else {
      try await openInstalled()
    }
    guard try hash(installed) == candidate else {
      throw InstallError("Installed candidate signature changed.")
    }
  }
  static func rollback() async throws {
    let record = try JSONDecoder().decode(InstallRecord.self, from: Data(contentsOf: journal))
    guard try hash(backup) == record.previousHash else {
      throw InstallError("Preserved Electron bundle failed verification.")
    }
    let current = try hash(installed)
    guard current == record.candidateHash || current == record.pendingHash || current == record.previousHash else {
      throw InstallError("The installed bundle has changed since cutover.")
    }
    try requireClosed()
    try unload("dev.hangar.mac")
    if fm.fileExists(atPath: newJob.path) { try fm.removeItem(at: newJob) }
    if current != record.previousHash {
      guard try hash(stage) == record.previousHash else {
        throw InstallError("Preserved staging bundle failed verification.")
      }
      try swap(installed, stage)
    }
    if try socketOwner() == nativeSocket.path { try fm.removeItem(at: oldSocket) }
    for (scheme, owner) in record.owners { try await setOwner(owner, scheme: scheme) }
    if record.oldJobExisted {
      let data = try Data(contentsOf: state.appendingPathComponent("electron-login.plist"))
      try data.write(to: oldJob, options: .atomic)
    }
    if record.oldJobLoaded, try !isLoaded("com.hangar.desktop") {
      try bootstrap(oldJob)
    }
    try await openInstalled()
    guard try hash(installed) == record.previousHash else {
      throw InstallError("Restored Electron signature changed.")
    }
    // Archive this completed transaction so the next cutover gets its own backup.
    let archive = state.deletingLastPathComponent().appendingPathComponent(
      "Hangar Cutover " + UUID().uuidString)
    if fm.fileExists(atPath: stage.path) {
      try fm.moveItem(at: stage, to: state.appendingPathComponent("Staged.app"))
    }
    try fm.moveItem(at: state, to: archive)
  }
  static func requireClosed() throws {
    if rehearsal == nil && !NSRunningApplication.runningApplications(withBundleIdentifier: "dev.hangar.mac").isEmpty {
      throw InstallError("Save your drafts and quit Hangar before changing the installed version.")
    }
  }
  // An explicit migration is the only permitted transition from a local
  // signing certificate to a notarized Developer ID build. The existing
  // installation must also match the original cutover journal.
  static func verifyMigration(_ source: URL, installer: URL) throws {
    guard try signingInfo(installed)[kSecCodeInfoTeamIdentifier] == nil,
      let team = try signingInfo(source)[kSecCodeInfoTeamIdentifier] as? String,
      !team.isEmpty, team == (try signingInfo(installer)[kSecCodeInfoTeamIdentifier] as? String)
    else { throw InstallError("Migration requires a locally signed installation and a Developer ID release.") }
    _ = try run("/usr/sbin/spctl", ["--assess", "--type", "execute", source.path])
    _ = try run("/usr/sbin/spctl", ["--assess", "--type", "execute", installer.path])
    _ = try run("/usr/bin/xcrun", ["stapler", "validate", source.path])
  }
  static func restoreNative() async throws {
    try requireClosed()
    var record = try JSONDecoder().decode(InstallRecord.self, from: Data(contentsOf: journal))
    let current = try hash(installed)
    guard let previous = record.priorNativeHash, try hash(priorNative) == previous,
      current == record.candidateHash || current == record.pendingHash || current == previous
    else { throw InstallError("No verified previous native version is available.") }
    if current != previous {
      let dir = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: installed, create: true)
      defer { try? fm.removeItem(at: dir) }
      let next = dir.appendingPathComponent("Hangar.app")
      _ = try run("/usr/bin/ditto", [priorNative.path, next.path])
      guard try hash(next) == previous else { throw InstallError("Native rollback verification failed.") }
      record.pendingHash = previous
      try JSONEncoder().encode(record).write(to: journal, options: .atomic)
      try swap(installed, next)
    }
    guard try hash(installed) == previous else { throw InstallError("Native rollback failed.") }
    record.candidateHash = previous
    record.pendingHash = nil
    record.priorNativeHash = nil
    try JSONEncoder().encode(record).write(to: journal, options: .atomic)
    try await openInstalled()
  }
  static func update(_ source: URL, migrating: Bool = false) async throws {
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
      try JSONEncoder().encode(record).write(to: journal, options: .atomic)
      try swap(installed, next)
      guard try hash(installed) == candidate else { throw InstallError("Installed update failed verification.") }
    }
    record.candidateHash = candidate
    record.pendingHash = nil
    try JSONEncoder().encode(record).write(to: journal, options: .atomic)
    try await openInstalled()
  }
  private static func rehearse(source: URL, electron: URL, next: URL?) async throws {
    let simulated = Rehearsal()
    rehearsal = simulated
    try fm.createDirectory(
      at: simulated.root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
    )
    defer { try? fm.removeItem(at: simulated.root) }
    for dir in [apps, oldJob.deletingLastPathComponent(), oldSocket.deletingLastPathComponent()] {
      try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    let original = try hash(electron)
    let candidate = try hash(source)
    _ = try run("/usr/bin/ditto", [electron.path, installed.path])
    let initialJob = Data("rehearsal login item".utf8)
    try initialJob.write(to: oldJob, options: .atomic)
    let originalOwners = simulated.owners
    try await install(source, mail: true, login: true)
    guard try hash(installed) == candidate, try socketOwner() == nativeSocket.path,
      simulated.owners.values.allSatisfy({ $0 == "dev.hangar.mac" }),
      simulated.jobs == ["dev.hangar.mac"]
    else { throw InstallError("Rehearsal failed after installation.") }
    if let next {
      try await update(next)
      let record = try JSONDecoder().decode(InstallRecord.self, from: Data(contentsOf: journal))
      guard try hash(installed) == hash(next), try hash(backup) == original,
        record.candidateHash == (try hash(installed)), record.pendingHash == nil
      else { throw InstallError("Rehearsal failed after native update.") }
      if try hash(next) != candidate {
        try await restoreNative()
        guard try hash(installed) == candidate, simulated.jobs == ["dev.hangar.mac"],
          try socketOwner() == nativeSocket.path else { throw InstallError("Native rollback failed.") }
      }
    }
    try await rollback()
    guard try hash(installed) == original, try socketOwner() == nil,
      try Data(contentsOf: oldJob) == initialJob,
      simulated.owners == originalOwners, simulated.jobs == ["com.hangar.desktop"],
      !fm.fileExists(atPath: journal.path)
    else { throw InstallError("Rehearsal failed after rollback.") }
    print(
      "Passed signed bundle exchange, journal, socket redirect and rollback. Handler and launchd ownership used rehearsal records."
    )
  }
  private static func rehearseNative(current: URL, next: URL) async throws {
    let simulated = Rehearsal()
    rehearsal = simulated
    try fm.createDirectory(at: simulated.root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: simulated.root) }
    for dir in [apps, state, newJob.deletingLastPathComponent(), nativeSocket.deletingLastPathComponent()] {
      try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    let original = try hash(current)
    guard try hash(next) != original else { throw InstallError("Rehearsal requires two different releases.") }
    _ = try run("/usr/bin/ditto", [current.path, installed.path])
    simulated.jobs = ["dev.hangar.mac"]
    let profile = nativeSocket.deletingLastPathComponent()
    let sentinels = [newJob, profile.appendingPathComponent("workspace.json"),
      profile.appendingPathComponent("Chromium/store"), profile.appendingPathComponent("Messages/encrypted")]
    for url in sentinels {
      try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data(url.lastPathComponent.utf8).write(to: url)
    }
    let record = InstallRecord(previousID: "com.hangar.desktop", previousHash: "fixture", candidateHash: original,
      owners: [:], oldJobExisted: false, oldJobLoaded: false, loginEnabled: true)
    try JSONEncoder().encode(record).write(to: journal, options: .atomic)
    try await update(next)
    guard try hash(installed) == hash(next), try hash(priorNative) == original else {
      throw InstallError("Native upgrade failed.")
    }
    try await restoreNative()
    guard try hash(installed) == original, simulated.jobs == ["dev.hangar.mac"] else {
      throw InstallError("Native rollback failed.")
    }
    for url in sentinels where try Data(contentsOf: url) != Data(url.lastPathComponent.utf8) {
      throw InstallError("Native profile or login file changed.")
    }
    print("Passed native upgrade, backup and rollback on disposable copies with profile and login sentinels.")
  }
  static func main() async {
    let args = Array(CommandLine.arguments.dropFirst())
    do {
      if args.count == 3 && args[0] == "rehearse-native" {
        try await rehearseNative(current: URL(fileURLWithPath: args[1]), next: URL(fileURLWithPath: args[2]))
        return
      }
      if (3...4).contains(args.count), args[0] == "rehearse" {
        try await rehearse(
          source: URL(fileURLWithPath: args[1]), electron: URL(fileURLWithPath: args[2]),
          next: args.count == 4 ? URL(fileURLWithPath: args[3]) : nil)
        return
      }
      guard
        args == ["rollback"] || args == ["rollback-native"] || (args.count == 2 && ["update", "migrate"].contains(args[0]))
          || (args.count >= 2 && args[0] == "install"
            && Set(args.dropFirst(2)).isSubset(of: ["--mailto", "--login"]))
      else {
        throw InstallError(
          "Usage: hangar-install install <native.app> [--mailto] [--login] | update <native.app> | migrate <native.app> | rollback-native | rehearse-native <current.app> <next.app> | rollback | rehearse <native.app> <electron.app> [updated.app]"
        )
      }
      let lock = open(
        support.appendingPathComponent("Hangar Cutover.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW,
        0o600)
      guard lock >= 0 else { throw InstallError("Could not open the cutover lock.") }
      defer { close(lock) }
      guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
        throw InstallError("A cutover or rollback is already running.")
      }
      let interrupted =
        fm.fileExists(atPath: preparing.path) && !fm.fileExists(atPath: journal.path)
      try recoverPreparation()
      if args == ["rollback"], interrupted { return }
      if args == ["rollback"] {
        try await rollback()
      } else if args == ["rollback-native"] {
        try await restoreNative()
      } else if args.count == 2, ["update", "migrate"].contains(args[0]) {
        try await update(URL(fileURLWithPath: args[1]), migrating: args[0] == "migrate")
      } else if args.count >= 2, args[0] == "install",
        Set(args.dropFirst(2)).isSubset(of: ["--mailto", "--login"])
      {
        try await install(
          URL(fileURLWithPath: args[1]), mail: args.contains("--mailto"),
          login: args.contains("--login"))
      } else {
        throw InstallError(
          "Usage: hangar-install install <signed Hangar.app> [--mailto] [--login] | rollback | rehearse <native.app> <electron.app>"
        )
      }
    } catch {
      FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
      exit(1)
    }
  }
}
