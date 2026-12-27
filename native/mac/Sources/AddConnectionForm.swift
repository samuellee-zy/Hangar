import SwiftUI

private enum ProfileSelection: Hashable {
  case active(String)
  case saved(String)
  case fresh

  var identifier: String {
    switch self {
    case .active: "add-login"
    case .saved: "add-saved-login"
    case .fresh: "add-new-login"
    }
  }
}

private struct LoginOption: Identifiable {
  let id: ProfileSelection
  let title: String
  let detail: String
  var duplicate: BrowserConnection?
  var recovery = false
}

struct AddConnectionForm: View {
  @ObservedObject var lab: Lab
  @ObservedObject var profile: Profile
  let request: ConnectionRequest
  var onAdded: () -> Void = {}
  @Environment(\.dismiss) private var dismiss
  @ViewState private var catalog = [CatalogChoice]()
  @ViewState private var query = ""
  @ViewState private var highlight: String?
  @ViewState private var choice: ProfileSelection?
  @ViewState private var label = ""
  @ViewState private var name = ""
  @ViewState private var website = ""
  @ViewState private var issue: String?
  @ViewState private var loaded = false
  @FocusState private var focusedOption: ProfileSelection?
  @FocusState private var addressFocused: Bool

  private var selections: [CatalogChoice] {
    let list = CatalogChoice.results(catalog, query: query)
    return request.login == nil ? list + [.website] : list
  }
  private func options(for service: CatalogChoice) -> [LoginOption] {
    guard !service.custom else { return [] }
    let members = Set(profile.state.rail.flatMap(\.services))
    let sites = Dictionary(grouping: profile.state.connections, by: \.accountId)
    let active = profile.state.accounts.filter { $0.provider == service.provider }
    var options = active.compactMap { account -> LoginOption? in
      let connections = sites[account.id] ?? []
      let names = Set(connections.map(\.name)).sorted().joined(separator: ", ")
      let duplicate = connections.first { members.contains($0.id) && $0.catalogId == service.id }
      // An imported site can still be opened even when its address or group
      // makes it ineligible for sharing with a new product.
      guard duplicate != nil || account.canReuse else { return nil }
      return LoginOption(id: .active(account.id), title: account.label,
        detail: duplicate != nil ? "Already in this workspace" : names.isEmpty ? "In your workspace" : names,
        duplicate: duplicate)
    }
    for option in profile.savedLoginOptions where option.login.provider == service.provider {
      let login = option.login
      options.append(LoginOption(id: .saved(login.storeId), title: option.title,
        detail: login.recovery ? "Previous profile · Review before opening" : "Saved on this Mac",
        recovery: login.recovery))
    }
    if let chosen = request.login,
      let index = options.firstIndex(where: { $0.id == .saved(chosen.storeId) }) {
      let requested = options.remove(at: index)
      options.insert(requested, at: 0)
    }
    return options
  }

  private func suggestedLabel(_ service: CatalogChoice, _ options: [LoginOption]) -> String {
    if service.custom { return CatalogChoice.address(website)?.host() ?? "" }
    let base = service.provider == "google" ? "Google" : service.name
    let taken = Set(options.map { $0.title.lowercased() })
    var number = options.count + 1
    while taken.contains("\(base) account \(number)".lowercased()) { number += 1 }
    return "\(base) account \(number)"
  }

  private func prepare(_ service: CatalogChoice) {
    issue = nil
    let logins = options(for: service)
    if let login = request.login { choice = .saved(login.storeId) }
    else if logins.count == 1, let only = logins.first, only.duplicate != nil { choice = only.id }
    else { choice = logins.isEmpty ? .fresh : nil }
    name = ""
    label = service.custom ? "" : suggestedLabel(service, logins)
  }

  private func submit(_ service: CatalogChoice, options: [LoginOption]) {
    issue = nil
    let selected = options.first { $0.id == choice }
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    let address = service.custom ? CatalogChoice.address(website) : nil
    let title = !trimmed.isEmpty ? trimmed : (service.custom ? address?.host() ?? "" : service.name)
    if service.custom && address == nil {
      fail("Enter a website such as example.com. Leave out passwords and spaces.")
      addressFocused = true
      return
    }
    let account: AccountChoice
    switch choice {
    case .active(let id) where selected != nil: account = .share(id: id)
    case .saved(let store) where selected != nil:
      if selected?.recovery == true {
        let alert = NSAlert()
        alert.messageText = "Open the previous profile in " + service.name + "?"
        alert.informativeText = "Hangar found local browser data for " + (selected?.title ?? "this profile")
          + ". Check which Google account opens before using it. Google may ask you to sign in again."
        alert.addButton(withTitle: "Open profile")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
      }
      account = .saved(storeId: store)
    case .fresh:
      let value = label.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !value.isEmpty || service.custom else {
        fail("Give this login a profile name, such as Work.")
        return
      }
      account = .create(label: value.isEmpty ? title : value)
    default:
      focusedOption = options.first?.id ?? .fresh
      fail("Choose a login or create a new profile.")
      return
    }
    let previous = profile.core
    do {
      if let existing = selected?.duplicate {
        try lab.apply(.select(service: existing.id))
      } else {
        try lab.apply(.addService(catalogId: service.id, name: title, url: address?.absoluteString, account: account))
      }
      #if NATIVE_RELEASE
        lab.muse.wantsFocus = false
      #endif
      dismiss()
      onAdded()
    } catch {
      // Activation may fail after the atomic workspace write. Never add the same service twice.
      if previous !== profile.core {
        dismiss()
        onAdded()
        lab.problem = "The connection was saved but could not open. " + error.localizedDescription
      } else { fail(error.localizedDescription) }
    }
  }

  private func fail(_ message: String) {
    issue = message
    if let window = NSApp.keyWindow {
      NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [
        .announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
  }

  var body: some View {
    let items = selections
    let service = items.first { $0.id == highlight } ?? items.first
    let logins = service.map(options) ?? []
    let chosen = logins.first { $0.id == choice }
    let members = Set(profile.state.rail.flatMap(\.services))
    let workspace = profile.state.workspaces.first { $0.id == profile.state.activeId }?.name ?? ""
    VStack(spacing: 0) {
      HStack(spacing: 12) {
        Text("Add connection").font(WorkspaceStyle.titleFont).accessibilityAddTraits(.isHeader)
        Spacer()
        Label(workspace, systemImage: "rectangle.3.group").lineLimit(1)
          .font(.callout).foregroundStyle(WorkspaceStyle.detail)
      }.padding(.horizontal, 20).padding(.vertical, 15).background(WorkspaceStyle.panel).workspaceRule()
      HStack(spacing: 0) {
        VStack(spacing: 0) {
          SwitcherSearch(text: $query, move: { delta in
            guard !items.isEmpty else { return }
            let index = items.firstIndex { $0.id == service?.id } ?? 0
            let next = items[min(max(0, index + delta), items.count - 1)]
            highlight = next.id
            if NSWorkspace.shared.isVoiceOverEnabled, let window = NSApp.keyWindow {
              NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [
                .announcement: next.name, .priority: NSAccessibilityPriorityLevel.high.rawValue])
            }
          }, submit: { if let service { submit(service, options: logins) } },
            cancel: { dismiss() }, placeholder: "Search apps or paste a URL",
            label: "Search apps or paste a website address", identifier: "add-search")
            .accessibilityIdentifier("add-search")
            .controlSize(.large).padding(12)
          CatalogList(items: items, selected: service?.id, highlight: $highlight,
            connections: Set(profile.state.connections.lazy.filter { members.contains($0.id) }.map(\.catalogId)))
        }.frame(width: 258)
        Divider()
        ScrollView {
          if let service {
            details(service, logins: logins, chosen: chosen)
              .padding(20).frame(maxWidth: .infinity, alignment: .leading)
          } else if loaded {
            ContentUnavailableView("No matching apps", systemImage: "magnifyingglass",
              description: Text("Try another app for this login."))
          }
        }.frame(maxWidth: .infinity, maxHeight: .infinity).background(WorkspaceStyle.panel)
      }
      Divider()
      HStack(spacing: 12) {
        if let issue {
          Label(issue, systemImage: "exclamationmark.triangle").font(.callout)
            .foregroundStyle(WorkspaceStyle.detail).fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("add-error")
        } else if let service, !service.custom, let url = URL(string: service.url) {
          Button("Open in Browser", systemImage: "arrow.up.forward.app") {
            if !NSWorkspace.shared.open(url) { fail("Your default browser could not open this site.") }
          }.buttonStyle(.borderless).help("Uses your default browser’s separate login")
            .accessibilityIdentifier("add-open-browser")
        }
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button(chosen?.duplicate != nil ? "Open connection" : chosen?.recovery == true ? "Review profile…" : "Add connection") {
          if let service { submit(service, options: logins) }
        }.keyboardShortcut(.defaultAction)
          .disabled(!loaded || service == nil || choice == nil || (choice != .fresh && chosen == nil))
          .accessibilityIdentifier("add-to-workspace")
      }.padding(.horizontal, 18).padding(.vertical, 13)
    }
    .frame(minWidth: 650, idealWidth: 700, maxWidth: 900, minHeight: 420, idealHeight: 532, maxHeight: 740)
    .workspaceSheet()
    .onAppear {
      guard !loaded else { return }
      guard let all = profile.connectionCatalog?.apps else {
        fail("The app list could not load. Reopen Hangar and try again.")
        return
      }
      catalog = all.filter { request.login == nil || $0.provider == request.login?.provider }
      query = request.query
      if let login = request.login { highlight = catalog.first { $0.provider == login.provider }?.id }
      loaded = true
    }
    .onChange(of: query) {
      highlight = nil
      issue = nil
      if CatalogChoice.address(query) != nil || query.contains("://") { website = query }
      else { website = "" }
    }
    .onChange(of: service?.id, initial: true) {
      if let service { prepare(service) }
    }
    .onChange(of: loaded) { if let service { prepare(service) } }
    .onChange(of: choice) { issue = nil }
  }

  private func details(_ service: CatalogChoice, logins: [LoginOption], chosen: LoginOption?) -> some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack(spacing: 12) {
        ServiceIcon(slug: service.icon ?? "", size: 34)
        VStack(alignment: .leading, spacing: 3) {
          Text(service.name).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
          Text(service.custom ? "Opens in its own profile" : service.host)
            .foregroundStyle(WorkspaceStyle.detail).font(.callout)
        }
      }
      if service.custom {
        field("Website address", prompt: "example.com", value: $website, id: "add-website")
          .focused($addressFocused).onChange(of: website) { issue = nil }
        field("Connection name", prompt: CatalogChoice.address(website)?.host() ?? "Defaults to the website",
          value: $name, id: "add-connection-name")
        if CatalogChoice.address(website)?.scheme?.lowercased() == "http" {
          Label("HTTP is unencrypted. Use HTTPS before signing in.", systemImage: "lock.open")
            .foregroundStyle(WorkspaceStyle.detail).font(.callout)
        }
        if website.contains("?") || website.contains("#") {
          Text("Hangar saves the full address. Remove sign-in codes or private links before adding it.")
            .font(.callout).foregroundStyle(WorkspaceStyle.detail).fixedSize(horizontal: false, vertical: true)
        }
        Text("Only this site opens inside Hangar. Choose a built-in app for supported sign-in redirects.")
          .font(.callout).foregroundStyle(WorkspaceStyle.detail)
      } else {
        if let caveat = service.caveat {
          Label(caveat, systemImage: "info.circle").foregroundStyle(WorkspaceStyle.detail)
            .font(.callout).fixedSize(horizontal: false, vertical: true)
        }
        if !logins.isEmpty {
          VStack(alignment: .leading, spacing: 4) {
            Text("Choose a login").font(.headline).padding(.bottom, 4).accessibilityAddTraits(.isHeader)
            ForEach(logins) { option in optionRow(option) }
            optionRow(LoginOption(id: .fresh, title: "New profile", detail: "Sign in separately"))
          }
        }
        if choice == .fresh {
          field("Profile name", prompt: "Work or Personal", value: $label, id: "add-account-name")
            .onChange(of: label) { issue = nil }
        }
        if choice != nil && chosen?.duplicate == nil {
          field("Connection name", prompt: service.name, value: $name, id: "add-connection-name")
        }
        Text(hint(service, option: chosen)).font(.callout).foregroundStyle(WorkspaceStyle.detail)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  private func hint(_ service: CatalogChoice, option: LoginOption?) -> String {
    if option?.duplicate != nil { return "Open this connection or choose another profile to add a separate account." }
    if service.id == "x" {
      return "Sign in on X with your username or email. If X declines sign-in here, open it in your browser. Browser logins stay separate."
    }
    if service.provider == "google" {
      return "Google apps share a login within this profile. Google may ask you to sign in again."
    }
    return "Hangar keeps website data on this Mac. Your browser and other profiles stay separate."
  }

  private func field(_ title: String, prompt: String, value: Binding<String>, id: String) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(title).font(.headline).accessibilityHidden(true)
      TextField(title, text: value, prompt: Text(prompt)).labelsHidden().accessibilityLabel(title)
        .accessibilityIdentifier(id).textFieldStyle(.roundedBorder).controlSize(.large)
    }
  }

  private func optionRow(_ option: LoginOption) -> some View {
    let selected = choice == option.id
    return Button { choice = option.id } label: {
      HStack(spacing: 10) {
        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
          .foregroundStyle(selected ? WorkspaceStyle.selection : WorkspaceStyle.detail)
        VStack(alignment: .leading, spacing: 2) {
          Text(option.title).font(.body.weight(.medium)).lineLimit(2)
          Text(option.detail).font(.caption).foregroundStyle(WorkspaceStyle.detail).lineLimit(2)
        }
        Spacer()
      }.padding(.vertical, 5).padding(.horizontal, 8).contentShape(Rectangle())
    }.buttonStyle(.plain).focused($focusedOption, equals: option.id)
      .background(selected ? WorkspaceStyle.selection.opacity(0.12) : .clear, in: .rect(cornerRadius: 5))
      .accessibilityLabel(option.title + ", " + option.detail)
      .accessibilityIdentifier(option.id.identifier)
      .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

private struct CatalogList: View {
  let items: [CatalogChoice]
  let selected: String?
  @Binding var highlight: String?
  let connections: Set<String>
  @ViewState private var hovered: String?

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(spacing: 2) {
          ForEach(items.filter { !$0.custom }) { item in row(item) }
          if !items.contains(where: { !$0.custom }) {
            Text("No matching apps").font(.callout).foregroundStyle(WorkspaceStyle.detail).padding(.vertical)
          }
        }.padding(.horizontal, 8).padding(.bottom, 8)
      }
      .onChange(of: selected) { if let selected { proxy.scrollTo(selected) } }
      if let last = items.last, last.custom {
        Divider()
        row(last).padding(8)
      }
    }
  }

  private func row(_ item: CatalogChoice) -> some View {
    let active = selected == item.id
    let added = connections.contains(item.id)
    return Button { highlight = item.id } label: {
      HStack(spacing: 10) {
        ServiceIcon(slug: item.icon ?? "")
        Text(item.name).font(.body.weight(active ? .semibold : .regular)).lineLimit(1)
        Spacer(minLength: 4)
        if added {
          Text("Added").font(.caption).foregroundStyle(WorkspaceStyle.detail)
        }
        if active {
          Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(WorkspaceStyle.selection)
        }
      }.padding(.horizontal, 10).frame(minHeight: 36).contentShape(Rectangle())
    }.buttonStyle(.plain)
      .background(WorkspaceStyle.selection.opacity(active ? 0.14 : hovered == item.id ? 0.07 : 0),
        in: .rect(cornerRadius: 5))
      .onHover { hovered = $0 ? item.id : nil }.id(item.id)
      .accessibilityLabel(item.name + (added ? ", added" : ""))
      .accessibilityIdentifier("add-service-" + item.id)
      .accessibilityAddTraits(active ? .isSelected : [])
  }
}
