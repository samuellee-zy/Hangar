import CryptoKit
import Darwin
import Foundation

// An app-only rollback cannot undo changes made by a newer Chromium. Keep the
// recovery point on the same APFS volume, outside the active profile and repo.
struct ProfileRecovery: Codable {
  let id: UUID
  let inventory: String

  static var live: URL { Installer.nativeSocket.deletingLastPathComponent() }
  static var root: URL { Installer.support.appendingPathComponent("Hangar Recovery", isDirectory: true) }
  var directory: URL { Self.root.appendingPathComponent(id.uuidString, isDirectory: true) }

  private static func checkDirectory(_ folder: URL) throws {
    var info = stat()
    guard lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
      info.st_uid == getuid(), info.st_mode & 0o077 == 0
    else { throw InstallError("Expected a private profile directory owned by this user.") }
  }

  static func lock(_ folder: URL) throws -> Int32 {
    try checkDirectory(folder)
    let fd = open(folder.appendingPathComponent("workspace.lock").path, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { throw InstallError("Could not open the profile lock.") }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
      flock(fd, LOCK_EX | LOCK_NB) == 0 else {
      close(fd)
      throw InstallError("Quit Hangar before copying or restoring its profile.")
    }
    return fd
  }

  // Clone only ordinary files. Never dereference an account directory symlink,
  // capture a running socket or recreate a stale Chromium instance lock.
  private static func copy(_ source: URL, to target: URL, hash: inout SHA256, top: Bool) throws {
    guard mkdir(target.path, 0o700) == 0 else { throw InstallError("Cannot create recovery directory.") }
    let names = try FileManager.default.contentsOfDirectory(atPath: source.path).sorted()
    if top && !Set(["workspace.json", "workspace.lock"]).isSubset(of: names) {
      throw InstallError("The workspace is incomplete.")
    }
    for name in names {
      let from = source.appendingPathComponent(name)
      let to = target.appendingPathComponent(name)
      var info = stat()
      guard lstat(from.path, &info) == 0, info.st_uid == getuid() else {
        throw InstallError("Unexpected profile file owner or missing file.")
      }
      switch info.st_mode & S_IFMT {
      case S_IFSOCK where top && name == "control.sock":
        continue
      case S_IFLNK where ["RunningChromeVersion", "SingletonLock", "SingletonSocket", "SingletonCookie"].contains(name):
        continue
      case S_IFDIR:
        hash.update(data: Data("dir\0\(name)\0".utf8))
        try copy(from, to: to, hash: &hash, top: false)
        hash.update(data: Data("end\0".utf8))
      case S_IFREG:
        var copied = stat()
        guard clonefile(from.path, to.path, UInt32(CLONE_NOFOLLOW)) == 0,
          lstat(to.path, &copied) == 0, copied.st_mode & S_IFMT == S_IFREG,
          copied.st_size == info.st_size, copied.st_ino != info.st_ino
        else { throw InstallError("Could not make an independent APFS clone of the profile.") }
        // Check the inventory without reading any page data or credentials.
        hash.update(data: Data("file\0\(name)\0\(copied.st_size)\0".utf8))
      default:
        throw InstallError("Refusing to copy an unexpected link or special file in the profile.")
      }
    }
  }

  static func snapshot(of source: URL = live) throws -> ProfileRecovery {
    if mkdir(root.path, 0o700) != 0 && errno != EEXIST {
      throw InstallError("Cannot create the local recovery folder.")
    }
    try checkDirectory(root)
    try checkDirectory(source)
    let id = UUID()
    let path = root.appendingPathComponent(id.uuidString, isDirectory: true)
    var hash = SHA256()
    do {
      try copy(source, to: path, hash: &hash, top: true)
    } catch {
      try? FileManager.default.removeItem(at: path)
      throw InstallError("Profile recovery failed. Check the profile, permissions and available APFS space.")
    }
    return ProfileRecovery(id: id, inventory: Data(hash.finalize()).base64EncodedString())
  }

  // Preserve both the original backup and all newer data. After an atomic
  // swap, the staging directory contains the profile from the newer build.
  func prepareRestore() throws -> URL {
    let clone = try Self.snapshot(of: directory)
    guard inventory == clone.inventory else {
      try? FileManager.default.removeItem(at: clone.directory)
      throw InstallError("Recovery inventory changed. The profile has not been restored.")
    }
    return clone.directory
  }
}
