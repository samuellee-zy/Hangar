import SwiftUI
import UserNotifications

#if CEF_COMPARISON
  private struct WebsiteStatus: View {
    @ObservedObject var pane: BrowserPane

    var body: some View {
      let status = pane.pageStatus
      Text(status.summary)
        .help(status.message ?? "Website state only. Open the website to verify the signed-in account.")
        .accessibilityIdentifier("settings-website-" + pane.connection.id)
    }
  }
#endif

struct WorkspaceSettings: View {
  @ObservedObject var lab: Lab
  @ObservedObject var profile: Profile
  @Environment(\.dismiss) private var dismiss
  @ViewState private var search = ""
  @ViewState private var name = ""
  @ViewState private var shortcut = ""
  @ViewState private var proxyMode = "system"
  @ViewState private var proxyHost = ""
  @ViewState private var proxyPort = 8080
  @ViewState private var add: ConnectionRequest?
  @ViewState private var added = false
  @ViewState private var accountSheet: BrowserConnection?
  @ViewState private var serviceSheet: BrowserConnection?
  @ViewState private var reset = false
  private let sections = [
    "Appearance", "Workspaces", "Connections", "Notifications", "Shortcuts", "Advanced",
  ]
  private func matches(_ section: String, _ words: String) -> Bool {
    search.isEmpty
      ? lab.settingsSection == section
      : search.split(whereSeparator: \.isWhitespace).allSatisfy {
        (section + " " + words).localizedStandardContains(String($0))
      }
  }
  private var connectionResults: (connections: [BrowserConnection], logins: [SavedLoginOption])? {
    let all = matches("Connections",
      "service account login saved profiles recover previous forget website status sign-in message access add icon rename blocking playback keep running sleep microphone camera permissions")
    if all { return (profile.state.connections, profile.savedLoginOptions) }
    let words = search.split(whereSeparator: \.isWhitespace)
    guard !words.isEmpty else { return nil }
    func matchesName(_ values: [String]) -> Bool {
      words.allSatisfy { word in values.contains { $0.localizedStandardContains(String(word)) } }
    }
    let connections = profile.state.connections.filter { c in
      let terms = profile.connectionCatalog?.terms(for: c) ?? [c.catalogId]
      return matchesName([c.name, c.accountLabel] + terms)
    }
    let logins = profile.savedLoginOptions.filter { matchesName([$0.title, $0.login.provider]) }
    return connections.isEmpty && logins.isEmpty ? nil : (connections, logins)
  }
  private func pref<T: Codable>(_ section: String, _ key: String, _ fallback: T) -> Binding<T> {
    Binding(
      get: { profile.preference(section, key, fallback: fallback) },
      set: { v in
        if let data = try? JSONEncoder().encode(v) {
          lab.edit(
            .setPreference(
              section: section, key: key, valueJson: String(decoding: data, as: UTF8.self)))
        }
      })
  }
  var body: some View {
    VStack {
      HStack {
        Text("Settings").font(WorkspaceStyle.titleFont)
        HStack {
          Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
          TextField("Search settings", text: $search).workspaceSearchField()
          Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
        }.padding(8)
      }.padding(.horizontal).padding(.vertical, 4).background(WorkspaceStyle.panel).workspaceRule()
      HStack(alignment: .top) {
        VStack(alignment: .leading, spacing: 10) {
          ForEach(sections, id: \.self) { s in
            Button {
              lab.settingsSection = s
              search = ""
            } label: {
              Text(s).font(.callout.weight(lab.settingsSection == s ? .semibold : .regular))
                .selectionTick(lab.settingsSection == s)
            }.buttonStyle(.plain).accessibilityAddTraits(lab.settingsSection == s ? .isSelected : [])
          }
        }.padding(.horizontal)
        Divider()
        Form {
          if matches(
            "Appearance", "rail position compact headers theme menu bar")
          {
            Section("Appearance") {
              Picker("Rail position", selection: pref("appearance", "railPosition", "left")) {
                ForEach(["left", "right", "top", "bottom"], id: \.self) { Text($0.capitalized) }
              }
              Picker("Density", selection: pref("appearance", "density", "comfortable")) {
                Text("Comfortable").tag("comfortable")
                Text("Compact").tag("compact")
              }
              Stepper(
                "Rail size · " + String(profile.preference("appearance", "railSize", fallback: 72)),
                value: pref("appearance", "railSize", 72), in: 56...120, step: 4)
              Stepper(
                "Pane gutter · " + String(profile.preference("appearance", "gutter", fallback: 6)),
                value: pref("appearance", "gutter", 6), in: 2...20)
              Toggle("Show labels in compact rail", isOn: pref("appearance", "showLabels", false))
              Toggle("Compact rail", isOn: pref("appearance", "compactRail", false))
              Toggle("Always show detailed pane headers", isOn: pref("appearance", "paneHeaders", false))
              Picker("Theme", selection: pref("appearance", "theme", "system")) {
                ForEach(["system", "light", "dark"], id: \.self) { Text($0.capitalized) }
              }
              Toggle("Show menu bar item", isOn: pref("appearance", "showTrayIcon", false))
            }
          }
          if matches("Workspaces", "folders import export active rename create") {
            Section("Workspaces") {
              Picker(
                "Active workspace",
                selection: Binding(
                  get: { profile.state.activeId }, set: { lab.command(.switch(workspace: $0)) })
              ) {
                ForEach(profile.state.workspaces, id: \.id) { Text($0.name).tag($0.id) }
              }
              TextField("Workspace or folder name", text: $name)
              HStack {
                Button("Create workspace") {
                  lab.edit(.newWorkspace(name: name))
                  name = ""
                }
                Button("Rename workspace") {
                  lab.edit(.renameWorkspace(id: profile.state.activeId, name: name))
                  name = ""
                }
                Button("Create folder") {
                  lab.edit(.newFolder(name: name))
                  name = ""
                }
              }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
              ForEach(profile.state.rail.filter { $0.name != nil }, id: \.id) { folder in
                HStack {
                  Text(folder.name ?? "Folder")
                  Spacer()
                  Button("Rename") { lab.edit(.renameFolder(id: folder.id, name: name)) }.disabled(
                    name.isEmpty)
                  Button("Ungroup") { lab.edit(.ungroup(id: folder.id)) }
                }
              }
              Button("Import workspace copy…", action: lab.importWorkspace)
              HStack {
                Button("Move workspace earlier") {
                  lab.edit(.moveWorkspace(id: profile.state.activeId, delta: -1))
                }
                Button("Move workspace later") {
                  lab.edit(.moveWorkspace(id: profile.state.activeId, delta: 1))
                }
                Button("Delete workspace…") {
                  if confirm(
                    "Delete this workspace?",
                    "Connections used only here will move to the first remaining workspace.")
                  {
                    lab.edit(.deleteWorkspace(id: profile.state.activeId))
                  }
                }.disabled(profile.state.workspaces.count < 2)
              }
              Button("Export workspace…") {
                do { try profile.export() } catch { lab.problem = error.localizedDescription }
              }
            }
          }
          if let results = connectionResults {
            Section("Connections") {
              Button("Add connection…", systemImage: "plus") { add = ConnectionRequest() }
                .accessibilityIdentifier("settings-add-connection")
            }
            if !results.logins.isEmpty {
              Section("Saved logins on this Mac") {
                ForEach(results.logins) { option in
                  let login = option.login
                  HStack {
                    VStack(alignment: .leading, spacing: 3) {
                      Text(option.title).font(.body.weight(.medium))
                      Text(login.provider.capitalized + (login.recovery ? " · Previous profile" : " · Saved"))
                        .font(.caption).foregroundStyle(WorkspaceStyle.detail)
                    }
                    Spacer()
                    Button("Use…") { add = ConnectionRequest(login: login) }
                      .accessibilityLabel("Use " + option.title + ", " + login.provider.capitalized)
                    Button("Forget…") {
                      if confirm("Forget " + option.title + "?",
                        "Its local website data will be removed when Hangar restarts. Message access is separate.") {
                        do { try profile.forgetLogin(login) } catch { lab.problem = error.localizedDescription }
                      }
                    }.accessibilityLabel("Forget " + option.title + ", " + login.provider.capitalized)
                  }
                }
              }
            }
            ForEach(results.connections, id: \.id) { c in
              Section {
                HStack(spacing: 10) {
                  ServiceIcon(slug: c.icon, size: 24)
                  VStack(alignment: .leading, spacing: 3) {
                    Text(c.paneLabel).font(.body.weight(.medium)).accessibilityAddTraits(.isHeader)
                    #if CEF_COMPARISON
                      Group {
                        if let pane = lab.sessions[c.id] {
                          WebsiteStatus(pane: pane)
                        } else {
                          Text(ConnectionHealth.sleeping.summary)
                            .accessibilityIdentifier("settings-website-" + c.id)
                        }
                      }.font(.callout).foregroundStyle(WorkspaceStyle.detail)
                    #endif
                  }
                  Spacer(minLength: 4)
                  Button("Open website") { dismiss(); lab.openService(c.id) }
                    .accessibilityLabel("Open website for " + c.paneLabel)
                    .accessibilityIdentifier("settings-open-" + c.id)
                }
                HStack {
                  Button("Edit…") { serviceSheet = c }
                    .accessibilityLabel("Edit " + c.paneLabel)
                    .accessibilityIdentifier("edit-connection-" + c.id)
                  if ["slack", "gmail", "whatsapp"].contains(c.catalogId) {
                    Button("Message access…") { accountSheet = c }
                      .accessibilityLabel("Message access for " + c.paneLabel)
                      .help("Optional access to messages. Website sign-in is separate.")
                  }
                }
                DisclosureGroup("Options") {
                  if ["slack", "gmail", "whatsapp"].contains(c.catalogId) {
                    Button("Disconnect message access and erase local messages…") {
                      let alert = NSAlert()
                      alert.messageText = "Disconnect " + c.paneLabel + "?"
                      alert.informativeText =
                        "Hangar will erase connector credentials, cached messages, pending sends and drafts for this account."
                      alert.addButton(withTitle: "Cancel")
                      alert.addButton(withTitle: "Disconnect")
                      if alert.runModal() == .alertSecondButtonReturn {
                        do { try lab.connector.disconnect(c, root: profile.directory) } catch {
                          lab.problem = error.localizedDescription
                        }
                      }
                    }
                  }
                  Toggle(
                    "Keep running",
                    isOn: Binding(
                      get: { c.keepRunning },
                      set: { lab.edit(.keepRunning(service: c.id, enabled: $0)) }))
                  Toggle(
                    "Block ads for this account",
                    isOn: Binding(
                      get: { c.blockAds },
                      set: { lab.command(.setBlocking(account: c.accountId, enabled: $0)) }))
                  Toggle(
                    "Mute playback",
                    isOn: Binding(
                      get: { c.muted }, set: { lab.command(.setMute(service: c.id, muted: $0)) }))
                  Button("Choose icon…") {
                    do { try profile.chooseIcon(c.id) } catch {
                      lab.problem = error.localizedDescription
                    }
                  }
                  Button("Reset chosen icon") {
                    do { try profile.resetIcon(c.id) } catch {
                      lab.problem = error.localizedDescription
                    }
                  }
                  #if CEF_COMPARISON
                    Button("Clear this account’s web cache") { HGClearAccountCache(c.storeId) }
                    Button("Sign out websites on next restart…") {
                      if let id = UUID(uuidString: c.storeId),
                        confirm(
                          "Sign out " + c.paneLabel + " on restart?",
                          "All websites sharing this account will lose their locally stored website data."
                        )
                      {
                        do { try profile.scheduleStoreReset([id]) } catch {
                          lab.problem = error.localizedDescription
                        }
                      }
                    }
                  #endif
                  Button("Remove connection…") { remove(c) }
                    .accessibilityIdentifier("remove-connection-" + c.id)
                }
              } header: {
                if c.id == results.connections.first?.id && !results.logins.isEmpty { Text("Websites") }
              }
            }
          }
          if matches("Notifications", "badges banner mute quiet do not disturb sound activity firebase project web push sender id api key") {
            Section("Notifications") {
              Toggle("Enable notifications", isOn: pref("notifications", "enabled", true))
              #if CEF_COMPARISON
                Toggle(
                  "Receive Web Push while connections sleep",
                  isOn: pref("notifications", "push", false))
                PushSettings(lab: lab, manager: lab.webPush)
              #endif
              Button("Enable macOS banners…") {
                Task {
                  do {
                    let allowed = try await UNUserNotificationCenter.current().requestAuthorization(
                      options: [.alert, .sound, .badge])
                    if !allowed {
                      lab.problem = "Enable Hangar in System Settings → Notifications."
                    }
                  } catch { lab.problem = error.localizedDescription }
                }
              }
              Toggle("Scheduled Do Not Disturb", isOn: pref("notifications", "scheduledDnd", false))
              if profile.preference("notifications", "scheduledDnd", fallback: false) {
                ForEach(["quietStart", "quietEnd"], id: \.self) { key in
                  DatePicker(
                    key == "quietStart" ? "From" : "Until",
                    selection: Binding(
                      get: {
                        let m = profile.preference("notifications", key, fallback: 0)
                        return Calendar.current.date(
                          bySettingHour: m / 60, minute: m % 60, second: 0, of: Date()) ?? Date()
                      },
                      set: { date in
                        let time = Calendar.current.dateComponents([.hour, .minute], from: date)
                        lab.edit(
                          .setPreference(
                            section: "notifications", key: key,
                            valueJson: String((time.hour ?? 0) * 60 + (time.minute ?? 0))))
                      }), displayedComponents: .hourAndMinute)
                }
              }
              Toggle("Play sound", isOn: pref("notifications", "sound", true))
              Toggle(
                "Do Not Disturb",
                isOn: Binding(
                  get: { profile.quiet },
                  set: { lab.edit(.setQuiet(enabled: $0, untilMs: nil)) }))
              Button("Do Not Disturb for one hour") {
                lab.edit(.setQuiet(enabled: true, untilMs: epochMs + 3_600_000))
              }
              ForEach(profile.state.connections, id: \.id) { c in
                Picker(
                  c.name + " · " + c.accountLabel,
                  selection: Binding(
                    get: { c.notificationLevel },
                    set: { lab.edit(.setNotifications(service: c.id, level: $0, untilMs: nil)) })
                ) {
                  Text("Banners and badge").tag("all")
                  Text("Badge only").tag("badge")
                  Text("Muted").tag("muted")
                }
              }
            }
          }
          if matches("Shortcuts", "keyboard rebind keys") {
            Section("Shortcuts") {
              TextField(
                "Global summon shortcut", text: $shortcut, prompt: Text("Control+Option+Space")
              ).onSubmit {
                if let data = try? JSONEncoder().encode(shortcut) {
                  lab.edit(
                    .setPreference(
                      section: "behaviour", key: "globalShortcut",
                      valueJson: String(decoding: data, as: UTF8.self)))
                }
              }
              Text(lab.integration.shortcutStatus).font(.caption)
              ForEach(lab.commands) { action in
                ShortcutField(lab: lab, action: action, chord: lab.chord(for: action))
              }
            }
          }
          if matches(
            "Advanced",
            "resources background cache limit hibernate sleep after minutes blocking rules adblock block ads reset preferences storage location route links configured services downloads save folder spellcheck default page zoom language proxy host port apply git sync clone repository launch at login relaunch after crash keep running workspace window closes compose mail confirm quitting reveal native profile"
          ) {
            Section("Advanced") {
              Stepper(
                "Background cache limit · "
                  + String(profile.preference("behaviour", "maxCachedServices", fallback: WorkspaceLifecycle.defaultLimit)),
                value: pref("behaviour", "maxCachedServices", WorkspaceLifecycle.defaultLimit), in: 0...100)
              Stepper(
                "Sleep after minutes · "
                  + String(profile.preference("behaviour", "hibernateAfterMinutes", fallback: WorkspaceLifecycle.defaultMinutes)),
                value: pref("behaviour", "hibernateAfterMinutes", WorkspaceLifecycle.defaultMinutes), in: 0...1440)
              Text("0 turns off a limit. Active panes, calls, playback, downloads and unsaved work stay awake.")
                .font(.caption).foregroundStyle(WorkspaceStyle.detail)
              Toggle(
                "Keep all connections running", isOn: pref("behaviour", "keepAllRunning", false))
              Toggle("Confirm before quitting", isOn: pref("behaviour", "confirmQuit", false))
              Toggle(
                "Route links to configured services", isOn: pref("behaviour", "routeLinks", false))
              Text("Direct links between Google mail, Calendar and Chat, or Outlook and Teams, can use a connection in this workspace. Files, forms, new tabs and external sites open in your default browser.")
                .font(.caption).foregroundStyle(.secondary)
              Toggle("Launch at login", isOn: pref("behaviour", "launchAtLogin", false))
              Toggle(
                "Keep running when the workspace window closes",
                isOn: pref("behaviour", "closeToTray", false))
              Toggle("Relaunch after crash", isOn: pref("behaviour", "relaunchOnCrash", false))
                .disabled(!profile.preference("behaviour", "launchAtLogin", fallback: false))
              Text("Crash recovery requires Launch at login. Changes take effect at your next login.")
                .font(.callout).foregroundStyle(.secondary)
              Picker("Compose mail in", selection: pref("behaviour", "mailtoServiceId", "")) {
                Text("System default").tag("")
                ForEach(
                  profile.state.connections.filter {
                    ["gmail", "outlook", "yahoomail"].contains($0.catalogId)
                  }, id: \.id
                ) { c in Text(c.name + " · " + c.accountLabel).tag(c.id) }
              }
              Picker("Proxy", selection: $proxyMode) {
                ForEach(["system", "none", "http", "socks4", "socks5"], id: \.self) { Text($0) }
              }
              if !["system", "none"].contains(proxyMode) {
                TextField("Proxy host", text: $proxyHost)
                TextField("Port", value: $proxyPort, format: .number.grouping(.never))
              }
              Button("Apply proxy") {
                if let raw = try? JSONSerialization.data(withJSONObject: [
                  "mode": proxyMode, "host": proxyHost, "port": proxyPort,
                ]) {
                  lab.edit(
                    .setPreference(
                      section: "network", key: "proxy",
                      valueJson: String(decoding: raw, as: UTF8.self)))
                }
              }
              Stepper(
                "Default page zoom · "
                  + profile.preference("behaviour", "defaultZoom", fallback: 1.0).formatted(
                    .percent), value: pref("behaviour", "defaultZoom", 1.0), in: 0.25...5.0,
                step: 0.05)
              Toggle("Block ads by default", isOn: pref("network", "blockAds", true))
              DownloadSettings(lab: lab, profile: profile)
              SyncControls(lab: lab, sync: lab.sync)
              Button("Reveal native profile") {
                NSWorkspace.shared.activateFileViewerSelecting([profile.directory])
              }
              #if CEF_COMPARISON
                Button("Clean unused website stores…") {
                  do {
                    let ids = try profile.orphanStores()
                    if ids.isEmpty {
                      lab.problem = "There are no unused website stores."
                    } else if confirm(
                      "Remove " + String(ids.count) + " unused website stores on restart?",
                      "This removes unused website data. Active connections and saved logins stay on this Mac.")
                    {
                      try profile.scheduleStoreReset(ids, onlyIfUnused: true)
                    }
                  } catch { lab.problem = error.localizedDescription }
                }
              #endif
              Button("Import blocking rules…", action: lab.importRules)
              Button("Reset preferences…") { reset = true }
            }
          }
        }.formStyle(.grouped).scrollContentBackground(.hidden)
      }
    }.frame(minWidth: 550, idealWidth: 720, minHeight: 400, idealHeight: 570).workspaceSheet()
      .confirmationDialog("Reset native preferences?", isPresented: $reset) {
        Button("Reset preferences", role: .destructive) {
          lab.edit(.resetPreferences(section: nil))
        }
      }
      .sheet(
        isPresented: Binding(get: { accountSheet != nil }, set: { if !$0 { accountSheet = nil } }),
        onDismiss: lab.connector.cancel
      ) {
        if let c = accountSheet { ConnectorView(probe: lab.connector, connection: c) }
      }
      .sheet(
        isPresented: Binding(get: { serviceSheet != nil }, set: { if !$0 { serviceSheet = nil } })
      ) {
        if let c = serviceSheet { ServiceSettings(lab: lab, c: c) }
      }
      .sheet(item: $add, onDismiss: {
        if added { dismiss() }
      }) { request in
        AddConnectionForm(lab: lab, profile: profile, request: request) { added = true }
      }
      .onAppear {
        shortcut = profile.preference("behaviour", "globalShortcut", fallback: "")
        if let proxy = try? JSONSerialization.jsonObject(
          with: Data(profile.core.preference(section: "network", key: "proxy").utf8))
          as? [String: Any]
        {
          proxyMode = proxy["mode"] as? String ?? "system"
          proxyHost = proxy["host"] as? String ?? ""
          proxyPort = proxy["port"] as? Int ?? 8080
        }

      }
  }
  private func remove(_ c: BrowserConnection) {
    let last = !profile.state.connections.contains { $0.id != c.id && $0.storeId == c.storeId }
    let canKeep = profile.state.accounts.contains { $0.id == c.accountId && $0.canReuse }
    let alert = NSAlert()
    alert.messageText = "Remove " + c.paneLabel + "?"
    alert.informativeText = last
      ? (canKeep
         ? "Keep the login to use it with compatible apps later. Forgetting removes website data on restart. Disconnect message access separately before removing this connection."
         : "This website cannot share a login. Remove only leaves its data on this Mac. Forgetting deletes its website data on restart.")
      : "Other connections still use this login. Their website data will stay on this Mac."
    alert.addButton(withTitle: "Cancel")
    alert.addButton(withTitle: last ? (canKeep ? "Remove and keep login" : "Remove only") : "Remove")
    if last { alert.addButton(withTitle: "Remove and forget website data") }
    let answer = alert.runModal()
    guard answer == .alertSecondButtonReturn || answer == .alertThirdButtonReturn else { return }
    lab.command(.edit(change: .removeService(service: c.id)), forgetWebsite: answer == .alertThirdButtonReturn)
  }

  private func confirm(_ title: String, _ detail: String) -> Bool {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = detail
    alert.addButton(withTitle: "Cancel")
    alert.addButton(withTitle: "Continue")
    return alert.runModal() == .alertSecondButtonReturn
  }
}
private struct ShortcutField: View {
  let lab: Lab
  let action: NativeAction
  let chord: String
  @ViewState private var monitor: Any?
  private func stop() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
  }
  var body: some View {
    HStack {
      Text(action.label)
      Spacer()
      Button(monitor != nil ? "Press shortcut…" : chord.isEmpty ? "Unbound" : chord) {
        if monitor != nil {
          stop()
          return
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
          if event.keyCode == 53 {
            stop()
            return nil
          }
          guard let key = Lab.key(event),
            !["meta+q", "meta+tab", "meta+h", "meta+c", "meta+v", "meta+x", "meta+a", "meta+z"]
              .contains(key)
          else { return nil }
          lab.edit(
            .rebind(
              action: action.id, chord: key,
              previous: lab.action(forChord: key)?.id))
          stop()
          return nil
        }
      }
      Button("Clear") {
        stop()
        lab.edit(.rebind(action: action.id, chord: "", previous: nil))
      }
    }.onDisappear(perform: stop)
  }
}
struct ActivityView: View {
  private var hasDownloads: Bool {
    #if CEF_COMPARISON
      return lab.sessions.values.contains { !$0.downloads.isEmpty }
    #else
      return false
    #endif
  }
  @ObservedObject var lab: Lab
  @ObservedObject var connector: ConnectorProbe
  @Environment(\.dismiss) private var dismiss
  var body: some View {
    VStack(alignment: .leading) {
      HStack {
        Text("Activity").font(WorkspaceStyle.titleFont)
        Spacer()
        Button("Done") { dismiss() }.buttonStyle(.borderless).keyboardShortcut(.cancelAction)
      }
      List {
        if connector.activity.isEmpty && !hasDownloads {
          ContentUnavailableView("No activity yet", systemImage: "bell",
            description: Text("New unread activity and downloads will appear here while Hangar is open."))
        }
        ForEach(connector.activity, id: \.id) { row in
          VStack(alignment: .leading, spacing: 2) {
            Text(row.title).font(.body)
            Text(row.time.formatted()).font(.caption).foregroundStyle(.secondary)
          }
        }
        #if CEF_COMPARISON
          ForEach(lab.sessions.keys.sorted(), id: \.self) { id in
            if let pane = lab.sessions[id] { DownloadRows(pane: pane) }
          }
        #endif
      }.listStyle(.plain)
    }.padding().frame(minWidth: 400, minHeight: 320).workspaceSheet()
  }
}
#if CEF_COMPARISON
  private struct DownloadRows: View {
    @ObservedObject var pane: BrowserPane
    var body: some View {
      ForEach(pane.downloads) { item in
        VStack(alignment: .leading) {
          Text(pane.connection.paneLabel + " · " + URL(fileURLWithPath: item.path).lastPathComponent)
          Text(item.state).font(.caption)
          if item.state == "Downloading", item.total > 0 {
            ProgressView(value: Double(item.received), total: Double(item.total))
          }
          if item.state == "Completed", !item.path.isEmpty {
            Button("Reveal in Finder") {
              NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)])
            }
          }
        }
      }
    }
  }
#endif

private struct SyncControls: View {
  @ObservedObject var lab: Lab
  @ObservedObject var sync: ConfigSync
  var body: some View {
    Button("Choose Git sync clone…") {
      let panel = NSOpenPanel()
      panel.canChooseDirectories = true
      panel.canChooseFiles = false
      if panel.runModal() == .OK, let url = panel.url, let raw = try? JSONEncoder().encode(url.path)
      {
        lab.edit(
          .setPreference(
            section: "sync", key: "repoPath", valueJson: String(decoding: raw, as: UTF8.self)))
      }
    }
    Toggle(
      "Allow public config repository",
      isOn: Binding(
        get: { lab.profile.preference("sync", "allowPublicRepo", fallback: false) },
        set: {
          lab.edit(
            .setPreference(
              section: "sync", key: "allowPublicRepo", valueJson: $0 ? "true" : "false"))
        }))
    Button("Sync now") { Task { await sync.reconcile(lab) } }.disabled(sync.working)
    if sync.conflict {
      Button("Keep this Mac’s workspace") { Task { await sync.reconcile(lab, winner: "local") } }
      Button("Keep repository workspace") { Task { await sync.reconcile(lab, winner: "remote") } }
    }
    if !sync.status.isEmpty { Text(sync.status).font(.caption) }
  }
}

private struct DownloadSettings: View {
  let lab: Lab
  @ObservedObject var profile: Profile
  @ViewState private var languages = ""
  private func set<T: Encodable>(_ section: String, _ key: String, _ value: T) {
    guard let data = try? JSONEncoder().encode(value) else { return }
    lab.edit(
      .setPreference(section: section, key: key, valueJson: String(decoding: data, as: UTF8.self)))
  }
  var body: some View {
    TextField("Spelling languages, separated by commas", text: $languages).onSubmit {
      set(
        "behaviour", "spellcheckLanguages",
        languages.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) })
    }.onAppear {
      languages = profile.preference("behaviour", "spellcheckLanguages", fallback: ["en-US"])
        .joined(separator: ", ")
    }
    LabeledContent("Download folder") {
      Text(profile.preference("downloads", "folder", fallback: "Downloads")).lineLimit(1)
        .truncationMode(.middle)
      Button("Choose…") {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        if panel.runModal() == .OK, let url = panel.url { set("downloads", "folder", url.path) }
      }
      Button("Default") { set("downloads", "folder", Optional<String>.none) }
    }
    ForEach(["askWhereToSave", "openOnComplete", "notify"], id: \.self) { key in
      Toggle(
        key == "askWhereToSave"
          ? "Ask where to save"
          : key == "openOnComplete" ? "Open completed downloads" : "Show download notifications",
        isOn: Binding(
          get: { profile.preference("downloads", key, fallback: key == "notify") },
          set: { set("downloads", key, $0) }))
    }
  }
}
