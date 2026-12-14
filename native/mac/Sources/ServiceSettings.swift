import SwiftUI

struct ServiceSettings: View {
  let lab: Lab
  let c: BrowserConnection
  @Environment(\.dismiss) private var dismiss
  @ViewState private var name = ""
  @ViewState private var account = ""
  @ViewState private var hosts = ""
  @ViewState private var keys = ""
  @ViewState private var css = ""
  @ViewState private var js = ""
  @ViewState private var sleep = true
  @ViewState private var notify = true
  @ViewState private var media = false
  @ViewState private var defaults = true
  #if CEF_COMPARISON
    @ViewState private var captureURL = ""
    @ViewState private var captureFeedback = ""
    private var captureSite: String? {
      guard let site = HGCaptureSite(captureURL), mayRequestMedia(connection: c, origin: site)
      else { return nil }
      return site
    }
  #endif
  private func list(_ text: String) -> [String] {
    text.split(separator: ",").map {
      $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }.filter { !$0.isEmpty }
  }
  var body: some View {
    VStack(alignment: .leading) {
      HStack {
        Text(c.paneLabel).font(.headline)
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Save", action: save).keyboardShortcut(.defaultAction)
      }.padding(.vertical, 8).workspaceRule()
      Form {
        TextField("Connection name", text: $name)
        TextField("Account label", text: $account)
        Toggle("Allow background sleep", isOn: $sleep)
        Toggle("Receive notifications", isOn: $notify)
        if c.catalogId == "__custom" || c.catalogId == "custom" {
          Toggle("Allow camera and microphone requests", isOn: $media)
        }
        #if CEF_COMPARISON
          if c.catalogId == "slack" {
            Section("Site permissions · " + c.accountLabel) {
              TextField("Site", text: $captureURL).onChange(of: captureURL) { captureFeedback = "" }
              Button("Reset microphone and camera permissions") {
                guard let site = captureSite else { return }
                HGResetCapturePermissions(c.storeId, site) { ok in
                  captureFeedback = ok
                    ? "Permissions reset for " + site + " · " + c.accountLabel
                    : "Chromium could not reset permissions for " + site + "."
                }
              }.disabled(captureSite == nil)
              if !captureFeedback.isEmpty { Text(captureFeedback).font(.caption) }
            }
          }
        #endif
        TextField("Additional allowed hosts, separated by commas", text: $hosts)
        Toggle("Use catalog shortcut passthrough", isOn: $defaults)
        if !defaults { TextField("Shortcuts owned by this site, separated by commas", text: $keys) }
        TextField("Custom CSS", text: $css, axis: .vertical).lineLimit(2...6)
        TextField("Custom JavaScript", text: $js, axis: .vertical).lineLimit(2...6)
      }
    }.padding().frame(minWidth: 420, minHeight: 390).workspaceSheet()
      .onAppear {
        #if CEF_COMPARISON
          captureURL = HGCaptureSite(c.startUrl) ?? ""
        #endif
        name = c.name
        account = c.accountName
        css = c.customCss
        js = c.customJs
        sleep = c.hibernate
        notify = c.serviceNotifications
        media = c.mediaAllowed
        hosts = c.extraHosts.joined(separator: ", ")
        defaults = c.followsCatalogShortcuts
        keys = c.passthrough.joined(separator: ", ")
      }
  }
  private func save() {
    do {
      try lab.profile.updateService(
        c, name: name, account: account,
        settings: .serviceSettings(
          service: c.id, css: css, js: js, extraHosts: list(hosts),
          shortcuts: defaults ? nil : list(keys), hibernate: sleep, notifications: notify,
          allowMedia: media))
      for connection in lab.profile.state.connections {
        lab.sessions[connection.id]?.update(connection)
      }
      lab.sync.changed(lab)
      dismiss()
    } catch { lab.problem = error.localizedDescription }
  }
}
