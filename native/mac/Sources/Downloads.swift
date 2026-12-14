#if CEF_COMPARISON
  import AppKit
  import UniformTypeIdentifiers
  import UserNotifications

  extension Lab {
    func downloadPath(_ id: UInt, name: String) -> String? {
      guard !profile.preference("downloads", "askWhereToSave", fallback: false) else { return nil }
      let fm = FileManager.default
      let folder = profile.preference("downloads", "folder", fallback: "")
      let directory =
        folder.isEmpty
        ? fm.urls(for: .downloadsDirectory, in: .userDomainMask).first
        : URL(fileURLWithPath: folder, isDirectory: true)
      guard let directory, fm.isWritableFile(atPath: directory.path) else { return nil }
      let filename = (name as NSString).lastPathComponent
      guard !filename.isEmpty, !filename.hasPrefix("."), !filename.contains(":"),
        !filename.contains("\0")
      else { return nil }
      let stem = (filename as NSString).deletingPathExtension
      let ext = (filename as NSString).pathExtension
      for n in 0..<10000 {
        let candidate = directory.appendingPathComponent(
          n == 0 ? filename : stem + " (" + String(n) + ")" + (ext.isEmpty ? "" : "." + ext))
        var st = stat()
        if lstat(candidate.path, &st) != 0 && errno == ENOENT
          && !reservedDownloads.values.contains(candidate)
        {
          reservedDownloads[id] = candidate
          return candidate.path
        }
      }
      return nil
    }
    func finishedDownload(_ item: BrowserPane.Download, connection: BrowserConnection) {
      reservedDownloads.removeValue(forKey: item.id)
      let complete = item.state == "Completed"
      guard complete || item.state == "Interrupted" else { return }
      let file = URL(fileURLWithPath: item.path)
      if complete, !item.path.isEmpty,
        profile.preference("downloads", "openOnComplete", fallback: false)
      {
        let type = UTType(filenameExtension: file.pathExtension)
        let safe =
          type.map { type in
            [UTType.image, .movie, .audio, .pdf, .plainText, .spreadsheet, .presentation].contains {
              type.conforms(to: $0)
            }
          } ?? false
        let attrs = try? file.resourceValues(forKeys: [
          .isRegularFileKey, .isSymbolicLinkKey, .isExecutableKey,
        ])
        if safe, attrs?.isRegularFile == true, attrs?.isSymbolicLink == false,
          attrs?.isExecutable == false, NSWorkspace.shared.open(file)
        {
          return
        }
        NSWorkspace.shared.activateFileViewerSelecting([file])
        return
      }
      guard profile.preference("downloads", "notify", fallback: true) else { return }
      let notice = UNMutableNotificationContent()
      notice.userInfo = complete && !item.path.isEmpty
        ? ["download": file.path] : connection.notificationTarget
      notice.title = complete ? "Download complete" : "Download interrupted"
      notice.body =
        connection.name + " · " + connection.accountLabel
        + (item.path.isEmpty ? "" : " · " + file.lastPathComponent)
      UNUserNotificationCenter.current().add(
        UNNotificationRequest(identifier: UUID().uuidString, content: notice, trigger: nil))
    }
  }
#endif
