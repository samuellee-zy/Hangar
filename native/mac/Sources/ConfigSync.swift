import AppKit
import Foundation

private func git(_ repo: URL, _ args: [String], optional: Bool = false) async throws -> String? {
  try await Task.detached(priority: .utility) {
    let task = Process()
    let pipe = Pipe()
    task.currentDirectoryURL = repo
    task.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    task.arguments = ["-c", "core.hooksPath=/dev/null"] + args
    var env = ProcessInfo.processInfo.environment
    env["GIT_TERMINAL_PROMPT"] = "0"
    env["GIT_SSH_COMMAND"] = "ssh -o BatchMode=yes"
    env["GIT_MERGE_AUTOEDIT"] = "no"
    task.environment = env
    task.standardOutput = pipe
    task.standardError = FileHandle.nullDevice
    try task.run()
    let timeout = DispatchWorkItem { if task.isRunning { task.terminate() } }
    DispatchQueue.global().asyncAfter(deadline: .now() + 30, execute: timeout)
    let output = pipe.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit()
    timeout.cancel()
    guard task.terminationStatus == 0 else {
      if optional { return nil }
      throw LabError(
        "Git could not complete " + (args.first ?? "sync")
          + ". Check the clone, credentials and tracking branch.")
    }
    return String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
  }.value
}
@MainActor final class ConfigSync: ObservableObject {
  @Published private(set) var status = ""
  @Published private(set) var working = false
  @Published private(set) var conflict = false
  private var schedule: Task<Void, Never>?
  private var needsSync = false
  private var conflictPair: [String]?
  func changed(_ lab: Lab) {
    if working {
      needsSync = true
      return
    }
    schedule?.cancel()
    guard !conflict, !lab.profile.preference("sync", "repoPath", fallback: "").isEmpty
    else { return }
    schedule = Task {
      try? await Task.sleep(for: .seconds(3))
      if !Task.isCancelled { await reconcile(lab) }
    }
  }
  func reconcile(_ lab: Lab, winner: String? = nil) async {
    guard !working else { return }
    working = true
    defer {
      working = false
      if needsSync {
        needsSync = false
        changed(lab)
      }
    }
    do {
      let path = lab.profile.preference("sync", "repoPath", fallback: "")
      guard !path.isEmpty else {
        status = "Sync disabled"
        return
      }
      let repo = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
      let canonical = try await git(repo, ["rev-parse", "--show-toplevel"])
      guard canonical == repo.path else {
        throw LabError("Choose the root of your configuration clone.")
      }
      let branch = try await git(repo, ["symbolic-ref", "--short", "HEAD"]) ?? ""
      let origin = try await git(repo, ["remote", "get-url", "origin"]) ?? ""
      let baseURL = lab.profile.directory.appendingPathComponent(
        "sync-" + digest(Data((repo.path + "\n" + origin + "\n" + branch).utf8)) + ".base")
      let firstPush = baseURL.appendingPathExtension("first-push")
      try await checkVisibility(
        origin, allow: lab.profile.preference("sync", "allowPublicRepo", fallback: false))
      _ = try await git(repo, ["fetch", "origin"])
      if let ref = try await git(
        repo, ["rev-parse", "--verify", "@{upstream}^{commit}"], optional: true)
      {
        _ = try await git(repo, ["merge", "--ff-only", ref])
      }
      let filename = "hangar.config.json"
      let file = repo.appendingPathComponent(filename)
      let upstream = try await git(
        repo, ["rev-parse", "--verify", "@{upstream}^{commit}"], optional: true)
      if let upstream {
        let unpublished =
          try await git(repo, ["log", "--format=", "--name-only", upstream + "..HEAD"]) ?? ""
        guard unpublished.split(separator: "\n").allSatisfy({ $0 == filename }) else {
          throw LabError("Push the clone’s other local commits before syncing Hangar.")
        }
      } else if let head = try await git(repo, ["rev-parse", "--verify", "HEAD"], optional: true) {
        // A first push may have failed after Hangar created the root commit. Retry only
        // the single-file root tree prepared locally for this repository and branch.
        let parents = try await git(repo, ["rev-list", "--parents", "-n", "1", head])
        let tree = try await git(repo, ["ls-tree", "--name-only", "-r", head])
        let blob = try await git(repo, ["rev-parse", head + ":" + filename], optional: true)
        guard let expected = try? String(contentsOf: firstPush, encoding: .utf8),
          parents == head, tree == filename, blob == expected
        else {
          throw LabError("Configure the clone’s tracking branch before syncing Hangar.")
        }
        _ = try await git(repo, ["push", "--set-upstream", "origin", "HEAD:refs/heads/" + branch])
      }
      // Preserve edits made directly in the clone and never follow a tracked symlink.
      if let modified = try await git(repo, ["status", "--porcelain", "--", filename]),
        !modified.isEmpty
      {
        throw LabError("Commit or move the existing edits to hangar.config.json before syncing.")
      }
      let local = try canonicalJSON(lab.profile.core.exportConfig(portable: true))
      let remote: String?
      if FileManager.default.fileExists(atPath: file.path) {
        let info = try file.resourceValues(forKeys: [
          .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
        ])
        guard info.isRegularFile == true, info.isSymbolicLink != true,
          (info.fileSize ?? .max) <= 32 * 1024 * 1024
        else { throw LabError("Invalid configuration file in clone.") }
        let data = try String(contentsOf: file, encoding: .utf8)
        // Apply the same portable-field projection before comparing with an Electron export.
        remote = try canonicalJSON(
          lab.profile.core.importConfig(configJson: data).exportConfig(portable: true))
      } else {
        remote = nil
      }
      let base = try? String(contentsOf: baseURL, encoding: .utf8)
      let pair = [digest(Data(local.utf8)), digest(Data((remote ?? "").utf8))]
      let choice = conflictPair == pair ? winner : nil
      guard path == lab.profile.preference("sync", "repoPath", fallback: "") else {
        throw LabError("Sync destination changed.")
      }
      var agreed = local
      if local != remote {
        if let remote, choice == "remote" || choice == nil && local == base {
          try await lab.applySynced(remote)
          agreed = remote
        } else if remote == nil || choice == "local" || base != nil && remote == base {
          try Data((local + "\n").utf8).write(to: file, options: .atomic)
          if upstream == nil {
            guard let blob = try await git(repo, ["hash-object", "--", filename]) else {
              throw LabError("Cannot identify the configuration file.")
            }
            try Data(blob.utf8).write(to: firstPush, options: .atomic)
          }
          _ = try await git(repo, ["add", "--", filename])
          _ = try await git(
            repo, ["commit", "--only", "-m", "Update Hangar workspace", "--", filename])
          _ = try await git(
            repo, ["push", "--set-upstream", "origin", "HEAD:refs/heads/" + branch])
        } else {
          conflict = true
          conflictPair = pair
          status = "Both copies differ. Choose which workspace to keep."
          return
        }
      } else if try await git(repo, ["rev-list", "--count", "@{upstream}..HEAD"], optional: true)
        != "0"
      {
        // Retry a previously interrupted push only if the outstanding commits affect our file.
        if let changed = try await git(
          repo, ["diff", "--name-only", "@{upstream}..HEAD"], optional: true), changed == filename
        {
          _ = try await git(
            repo, ["push", "--set-upstream", "origin", "HEAD:refs/heads/" + branch])
        }
      }
      try Data(agreed.utf8).write(to: baseURL, options: .atomic)
      if FileManager.default.fileExists(atPath: firstPush.path) {
        try FileManager.default.removeItem(at: firstPush)
      }
      conflict = false
      conflictPair = nil
      status = "Synced " + Date().formatted()
    } catch { status = error.localizedDescription }
  }
  private func canonicalJSON(_ s: String) throws -> String {
    let value = try JSONSerialization.jsonObject(with: Data(s.utf8))
    return String(
      decoding: try JSONSerialization.data(
        withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
      as: UTF8.self)
  }
  private func checkVisibility(_ remote: String, allow: Bool) async throws {
    guard !allow else { return }
    var target = remote
    if !remote.contains("://"), let at = remote.firstIndex(of: "@"),
      let colon = remote[at...].firstIndex(of: ":")
    {
      target =
        "https://" + remote[remote.index(after: at)..<colon] + "/"
        + remote[remote.index(after: colon)...]
    }
    guard let raw = URLComponents(string: target), let host = raw.host,
      ["github.com", "gitlab.com", "bitbucket.org", "codeberg.org"].contains(host)
    else { return }
    var url = URLComponents()
    url.scheme = "https"
    url.host = host
    url.path = raw.path.hasSuffix(".git") ? String(raw.path.dropLast(4)) : raw.path
    guard let address = url.url else { throw LabError("Invalid remote repository.") }
    let session = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    var request = URLRequest(url: address, timeoutInterval: 5)
    request.httpMethod = "HEAD"
    if let (_, reply) = try? await session.data(for: request),
      (reply as? HTTPURLResponse)?.statusCode == 200
    {
      throw LabError(
        "The repository is publicly readable. Choose a private clone or allow public sync in Settings."
      )
    }
  }
}
