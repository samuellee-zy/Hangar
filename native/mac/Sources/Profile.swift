// A single writer commits the Rust snapshot and its imported icon references in one atomic file.
import AppKit
import CryptoKit
import UniformTypeIdentifiers

#if NATIVE_RELEASE
  let labName = "Hangar"
  let profileName = "Hangar Native"
#elseif CEF_COMPARISON
  let labName = "Hangar Chromium Lab"
#else
  let labName = "Hangar Native Lab"
#endif

#if !NATIVE_RELEASE
  let profileName = labName
#endif

struct LabError: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}

struct StoredWorkspace: Codable {
  let workspace: String
  var icons: [String: String]
}

@MainActor
final class Profile: ObservableObject {
  let directory: URL
  let connectionCatalog: ConnectionCatalog?
  private let file: URL
  private let lock: Int32
  private(set) var core: Workspace
  @Published private(set) var state: WorkspaceSnapshot
  private var icons: [String: String]

  init() throws {
    let fm = FileManager.default
    directory = try fm.url(
      for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
    )
    .appendingPathComponent(profileName, isDirectory: true)
    try fm.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    file = directory.appendingPathComponent("workspace.json")
    let fd = Darwin.open(
      directory.appendingPathComponent("workspace.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { throw LabError("Cannot open the native workspace lock.") }
    guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
      close(fd)
      throw LabError("This native workspace is already open.")
    }
    lock = fd
    let catalog = try bundledText("catalog", "json")
    connectionCatalog = try? ConnectionCatalog(catalog)
    var savedWorkspace: String?
    if fm.fileExists(atPath: file.path) {
      let stored = try JSONDecoder().decode(StoredWorkspace.self, from: Data(contentsOf: file))
      savedWorkspace = stored.workspace
      core = try Workspace.restore(encoded: stored.workspace, catalogJson: catalog)
      icons = stored.icons
    } else {
      #if NATIVE_RELEASE
        core = try Workspace.emptyWorkspace(catalogJson: catalog)
      #else
        core = try Workspace.dailyServices(catalogJson: catalog)
      #endif
      icons = [:]
    }
    state = try core.snapshot()
    if savedWorkspace != core.encoded() { try commit(core, icons: icons) }
    try expireQuiet()
    try clearScheduledStores()
  }

  deinit { close(lock) }
  var quiet: Bool {
    state.dnd && (state.dndUntil.map { $0 > epochMs } ?? true)
  }
  func expireQuiet() throws {
    if let until = state.dndUntil, until <= epochMs {
      try apply(.edit(change: .setQuiet(enabled: false, untilMs: nil)))
    }
  }
  var selected: BrowserConnection? {
    let service =
      state.panes.first { $0.id == state.focused }?.serviceId
      ?? state.rail.flatMap(\.services).first
    return state.connections.first { $0.id == service }
  }
  func icon(for c: BrowserConnection) -> NSImage? {
    if let key = icons[c.id], key.count == 64, key.allSatisfy(\.isHexDigit),
      let image = NSImage(contentsOf: directory.appendingPathComponent("icons/" + key + ".png"))
    {
      return image
    }
    guard c.icon.isEmpty else { return nil }
    return NSImage(contentsOf: faviconURL(c))
  }
  private func faviconURL(_ c: BrowserConnection) -> URL {
    directory.appendingPathComponent(
      "favicons/" + digest(Data((c.storeId + "\n" + c.startUrl).utf8)) + ".png")
  }
  func receiveIcon(_ data: Data, for c: BrowserConnection) {
    guard c.icon.isEmpty, data.count <= 131072, !data.isEmpty else { return }
    let file = faviconURL(c)
    guard (try? Data(contentsOf: file)) != data else { return }
    do {
      try FileManager.default.createDirectory(
        at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try data.write(to: file, options: .atomic)
      objectWillChange.send()
    } catch {}
  }
  func apply(_ command: WorkspaceCommand, prepared: Workspace? = nil) throws {
    let next = try prepared ?? core.applying(command: command)
    var copiedIcons = icons
    if case .edit(.removeService(let id)) = command { copiedIcons.removeValue(forKey: id) }
    if case .duplicate(let source, _) = command, let icon = icons[source] {
      let old = Set(state.connections.map(\.id))
      if let copy = try next.snapshot().connections.first(where: { !old.contains($0.id) }) {
        copiedIcons[copy.id] = icon
      }
    }
    try commit(next, icons: copiedIcons)
  }
  func updateService(_ c: BrowserConnection, name: String, account: String, settings: WorkspaceEdit)
    throws
  {
    let next = try core.applying(command: .edit(change: .renameService(id: c.id, name: name)))
      .applying(command: .edit(change: .renameAccount(id: c.accountId, name: account)))
      .applying(command: .edit(change: settings))
    try commit(next, icons: icons)
  }
  private var pendingStores: URL { directory.appendingPathComponent("website-storage-reset.json") }
  private var pendingOrphans: URL { directory.appendingPathComponent("unused-website-stores.json") }
  private func scheduledStores(at file: URL) throws -> [UUID] {
    guard FileManager.default.fileExists(atPath: file.path) else { return [] }
    return try JSONDecoder().decode([UUID].self, from: Data(contentsOf: file))
  }
  func scheduleStoreReset(_ ids: [UUID], onlyIfUnused: Bool = false) throws {
    let file = onlyIfUnused ? pendingOrphans : pendingStores
    try JSONEncoder().encode(Array(Set(try scheduledStores(at: file)).union(ids))).write(
      to: file, options: .atomic)
  }
  var savedLogins: [SavedLogin] {
    core.savedLogins().filter { !$0.recovery || existingStore($0.storeId) }
  }
  var savedLoginOptions: [SavedLoginOption] {
    SavedLoginOption.options(savedLogins, alongside: state.accounts)
  }
  private func existingStore(_ store: String) -> Bool {
    guard let id = UUID(uuidString: store) else { return false }
    let url = directory.appendingPathComponent("Chromium").appendingPathComponent(id.uuidString.lowercased())
    let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
    return values?.isDirectory == true && values?.isSymbolicLink == false
      && url.standardizedFileURL.path == url.resolvingSymlinksInPath().standardizedFileURL.path
  }
  func forgetLogin(_ login: SavedLogin) throws {
    guard let id = UUID(uuidString: login.storeId) else { throw LabError("Invalid website profile.") }
    let command = WorkspaceCommand.forgetLogin(storeId: login.storeId)
    let next = try core.applying(command: command)
    // A failed commit leaves the profile protected at startup.
    try scheduleStoreReset([id], onlyIfUnused: true)
    try apply(command, prepared: next)
  }
  func orphanStores() throws -> [UUID] {
    let fm = FileManager.default
    let root = directory.appendingPathComponent("Chromium")
    guard fm.fileExists(atPath: root.path) else { return [] }
    let live = Set(core.protectedStores().compactMap(UUID.init(uuidString:)))
    return try fm.contentsOfDirectory(atPath: root.path).compactMap(UUID.init(uuidString:)).filter {
      !live.contains($0)
    }
  }
  private func clearScheduledStores() throws {
    let fm = FileManager.default
    let root = directory.appendingPathComponent("Chromium")
    let pending = [pendingStores, pendingOrphans].filter { fm.fileExists(atPath: $0.path) }
    guard !pending.isEmpty else { return }
    guard root.standardizedFileURL.path == root.resolvingSymlinksInPath().standardizedFileURL.path
    else { throw LabError("Unexpected browser storage location.") }
    let explicit = try Set(scheduledStores(at: pendingStores))
    let unused = try Set(scheduledStores(at: pendingOrphans)).intersection(orphanStores())
    for id in explicit.union(unused) {
      let store = root.appendingPathComponent(id.uuidString.lowercased())
      if fm.fileExists(atPath: store.path) { try fm.removeItem(at: store) }
    }
    for file in pending { try fm.removeItem(at: file) }
  }

  func preference<T: Decodable>(_ section: String, _ key: String, fallback: T) -> T {
    let raw = core.preference(section: section, key: key)
    return (try? JSONDecoder().decode(T.self, from: Data(raw.utf8))) ?? fallback
  }

  func prepareImport(from source: URL) throws -> (Workspace, [String: String])? {
    // Read one immutable copy before migration. Never open a source database or a Chromium partition.
    let handle = try FileHandle(forReadingFrom: source)
    defer { try? handle.close() }
    let copy = try handle.read(upToCount: 32 * 1024 * 1024 + 1) ?? Data()
    guard copy.count <= 32 * 1024 * 1024, let json = String(data: copy, encoding: .utf8) else {
      throw LabError("Choose a Hangar workspace JSON file under 32 MB.")
    }
    let next = try core.importConfig(configJson: json)
    let importedState = try next.snapshot()
    let count = Set(importedState.connections.map(\.storeId))
    let existing = Set(state.connections.map(\.storeId))
    let alert = NSAlert()
    alert.messageText = "Import this workspace copy?"
    alert.informativeText =
      "\(importedState.workspaces.count) workspaces · \(count.count) accounts · \(importedState.connections.count) connections. \(count.subtracting(existing).count) new account stores need website sign-in. Message access is set up separately."
    alert.addButton(withTitle: "Import")
    alert.addButton(withTitle: "Cancel")
    guard alert.runModal() == .alertFirstButtonReturn else { return nil }
    let fm = FileManager.default
    let sourceIcons = source.deletingLastPathComponent().appendingPathComponent(
      "icons/chosen", isDirectory: true)
    let dest = directory.appendingPathComponent("icons", isDirectory: true)
    try fm.createDirectory(at: dest, withIntermediateDirectories: true)
    var imported: [String: String] = [:]
    for connection in try next.snapshot().connections {
      let path = sourceIcons.appendingPathComponent(digest(Data(connection.id.utf8)) + ".png")
      guard fm.fileExists(atPath: path.path) else { continue }
      let values = try path.resourceValues(forKeys: [
        .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
      ])
      guard values.isRegularFile == true, values.isSymbolicLink != true,
        (values.fileSize ?? .max) <= 8 * 1024 * 1024
      else { throw LabError("Invalid local connection icon.") }
      let bytes = try Data(contentsOf: path)
      guard bytes.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]), NSImage(data: bytes) != nil
      else { throw LabError("Unreadable local connection icon.") }
      let hash = digest(bytes)
      try bytes.write(to: dest.appendingPathComponent(hash + ".png"), options: .atomic)
      imported[connection.id] = hash
    }
    return (next, imported)
  }

  func install(_ candidate: Workspace, imported: [String: String]?) throws {
    let ids = Set(try candidate.snapshot().connections.map(\.id))
    try commit(candidate, icons: imported ?? icons.filter { ids.contains($0.key) })
  }
  func export() throws {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = "hangar.config.json"
    panel.allowedContentTypes = [.json]
    guard panel.runModal() == .OK, let url = panel.url else { return }
    try Data(core.exportConfig(portable: false).utf8).write(to: url, options: .atomic)
  }
  func chooseIcon(_ service: String) throws {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.png, .jpeg, .tiff]
    guard panel.runModal() == .OK, let url = panel.url else { return }
    let values = try url.resourceValues(forKeys: [.fileSizeKey])
    guard values.fileSize ?? Int.max <= 8 * 1024 * 1024, let image = NSImage(contentsOf: url),
      let rep = image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)),
      let bytes = rep.representation(using: .png, properties: [:])
    else { throw LabError("Choose an image under 8 MB.") }
    let directory = self.directory.appendingPathComponent("icons", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let hash = digest(bytes)
    try bytes.write(to: directory.appendingPathComponent(hash + ".png"), options: .atomic)
    var next = icons
    next[service] = hash
    try commit(core, icons: next)
  }
  func resetIcon(_ service: String) throws {
    var next = icons
    next.removeValue(forKey: service)
    try commit(core, icons: next)
  }
  private func commit(_ next: Workspace, icons newIcons: [String: String]) throws {
    let snapshot = try next.snapshot()
    let bytes = try JSONEncoder().encode(
      StoredWorkspace(workspace: next.encoded(), icons: newIcons))
    try bytes.write(to: file, options: .atomic)
    core = next
    icons = newIcons
    state = snapshot
  }
}

func digest(_ bytes: Data) -> String {
  SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
}

func bundledText(_ name: String, _ ext: String) throws -> String {
  guard let url = Bundle.main.url(forResource: name, withExtension: ext) else {
    throw LabError("Missing bundled resource " + name)
  }
  return try String(contentsOf: url, encoding: .utf8)
}
