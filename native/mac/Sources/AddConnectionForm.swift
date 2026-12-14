import SwiftUI

private struct CatalogChoice: Decodable, Identifiable {
  let id: String
  let name: String
  let provider: String
}

struct AddConnectionForm: View {
  @ObservedObject var lab: Lab
  @ObservedObject var profile: Profile
  @ViewState private var catalog = [CatalogChoice]()
  @ViewState private var service = "gmail"
  @ViewState private var existingID: String?
  @ViewState private var creating = false
  @ViewState private var label = ""
  @ViewState private var name = ""
  @ViewState private var website = ""
  @ViewState private var added = ""

  private var custom: Bool { service == "__custom" }
  private var accounts: [WorkspaceAccount] {
    guard let provider = catalog.first(where: { $0.id == service })?.provider else { return [] }
    return profile.state.accounts.filter { $0.provider == provider }
  }
  private var newLogin: Bool { accounts.isEmpty || creating }
  private var newLabel: String { (custom && label.isEmpty ? name : label).trimmingCharacters(in: .whitespacesAndNewlines) }
  private var ready: Bool {
    guard custom ? !name.isEmpty && !website.isEmpty : catalog.contains(where: { $0.id == service }) else { return false }
    return newLogin ? !newLabel.isEmpty : accounts.contains { $0.id == existingID }
  }
  private func description(_ account: WorkspaceAccount) -> String {
    let services = profile.state.connections.filter { $0.accountId == account.id }
    let names = Set(services.map(\.name)).sorted().joined(separator: ", ")
    let detail = names.isEmpty ? account.provider.capitalized : names
    // Imported profiles can have identical account and service names.
    let ambiguous = accounts.filter { $0.label == account.label }.count > 1
    return account.label + " · " + detail + (ambiguous ? " (" + account.id + ")" : "")
  }
  var body: some View {
    Picker("Service", selection: $service) {
      ForEach(catalog) { Text($0.name).tag($0.id) }
      Text("Custom website").tag("__custom")
    }.accessibilityIdentifier("add-service")
      .onChange(of: service) { existingID = nil; creating = false; label = "" }
      .onAppear {
        do { catalog = try JSONDecoder().decode([CatalogChoice].self, from: Data(try bundledText("catalog", "json").utf8)) }
        catch { lab.problem = error.localizedDescription }
      }
    if custom {
      TextField("Connection name", text: $name)
      TextField("Website address", text: $website)
    }
    if !accounts.isEmpty {
      Picker("Login", selection: Binding<String?>(
        get: { creating ? "new" : existingID.map { "account-" + $0 } },
        set: { value in
          creating = value == "new"
          existingID = value.flatMap { $0.hasPrefix("account-") ? String($0.dropFirst(8)) : nil }
        })) {
        Text("Choose a login…").tag(String?.none)
        Text("Use a new account").tag(Optional("new"))
        ForEach(accounts, id: \.id) { account in
          Text(description(account)).tag(Optional("account-" + account.id))
        }
      }.accessibilityIdentifier("add-login")
    }
    if newLogin {
      TextField(custom ? "Account name (defaults to connection name)" : "Account name, e.g. Work",
                text: $label).accessibilityIdentifier("add-account-name")
    }
    Button("Add to workspace") {
      let account: AccountChoice
      if newLogin { account = .create(label: newLabel) }
      else if let existingID { account = .share(id: existingID) }
      else { return }
      do {
        let first = profile.state.connections.isEmpty
        try lab.apply(.addService(catalogId: service, name: name, url: custom ? website : nil, account: account))
        added = profile.selected.map { "Added " + $0.paneLabel } ?? ""
        if first && service == "gmail" { service = "gcal" }
        existingID = nil
        creating = false
        label = ""
        website = ""
        name = ""
      } catch { lab.problem = error.localizedDescription }
    }.disabled(!ready).accessibilityIdentifier("add-to-workspace")
    if !added.isEmpty { Text(added).font(.callout).foregroundStyle(.secondary) }

  }
}
