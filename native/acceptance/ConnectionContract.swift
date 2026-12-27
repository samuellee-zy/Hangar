import Foundation

typealias LabError = Failure

extension Contract {
  // Exercise all ordered pairs, including aliases, multi-product providers
  // and same-product reactivation. A saved profile grants no cross-provider access.
  static func checkAccountPairs(_ json: String) throws {
    let catalog = try JSONDecoder().decode([CatalogChoice].self, from: Data(json.utf8))
    let empty = try Workspace.emptyWorkspace(catalogJson: json)
    var allowed = 0
    var denied = 0
    for source in catalog {
      let active = try empty.applying(command: .addService(catalogId: source.id, name: "", url: nil,
        account: .create(label: "Test")))
      let current = try active.snapshot().connections[0]
      let saved = try active.applying(command: .edit(change: .removeService(service: current.id)))
      for target in catalog {
        let same = source.provider == target.provider
        for (workspace, account) in [(active, AccountChoice.share(id: current.accountId)),
                                     (saved, AccountChoice.saved(storeId: current.storeId))] {
          let command = WorkspaceCommand.addService(catalogId: target.id, name: "", url: nil, account: account)
          let label = source.name + " to " + target.name
          if same {
            let next = try workspace.applying(command: command)
            let result = try next.snapshot().connections.last
            try require(result?.storeId == current.storeId && result?.catalogId == target.id
              && next.savedLogins().isEmpty, "Lost profile between " + label)
            allowed += 1
          } else {
            try require((try? workspace.applying(command: command)) == nil, "Crossed provider boundary " + label)
            denied += 1
          }
        }
      }
    }
    try require(allowed + denied == 2 * catalog.count * catalog.count, "Missed profile combinations")
    print("\(catalog.count * catalog.count) app pairs · \(allowed) compatible and \(denied) incompatible profile choices passed")
  }

  @MainActor static func checkConnections(_ json: String) throws {
    let index = try ConnectionCatalog(json)
    let choices = index.apps
    try require(!choices.isEmpty && Set(choices.map(\.id)).count == choices.count, "Duplicate catalog ID")
    let labels = ["Work", "work", "Work (1)", "Personal"]
    let logins = labels.enumerated().map { i, name in
      SavedLogin(accountId: String(i), storeId: String(i), label: name, provider: "google",
                 blockAds: nil, recovery: false)
    }
    let display = SavedLoginOption.options(logins,
      alongside: [WorkspaceAccount(id: "active", label: "Work (2)", provider: "google", canReuse: true)])
    try require(display.map(\.title) == ["Work (3)", "work (4)", "Work (1)", "Personal"]
      && display.map { $0.login.label } == labels, "Ambiguous labels in saved logins")
    func search(_ query: String) -> [String] { CatalogChoice.results(choices, query: query).map(\.id) }
    for word in ["X", "twitter", "X.com", "www.x.com/", "https://x.com/home", "twitter.com"] {
      try require(search(word).first == "x", "Could not find X by " + word)
      try require(index.exactChoice(word)?.id == "x", "Missing keyboard route to X for " + word)
    }
    try require(index.exactChoice("google") == nil && index.exactChoice("start.atlassian.com") == nil
      && index.exactChoice("qzxnomatch") == nil && index.exactChoice("file:///tmp/file") == nil,
      "Ambiguous or invalid search offered a specific site")
    try require(index.exactChoice("x.com/account/123")?.custom == true
      && index.exactChoice("https://x.com?code=fixture")?.custom == true
      && index.exactChoice("example.org/team")?.custom == true, "Deep link lost in keyboard Add")
    try require(search("google cal").contains("gcal"), "Provider and app search")
    try require(search("dev.azure.com").first == "azuredevops"
      && search("onedrive.live.com").first == "onedrive"
      && search("drive.google.com").first == "gdrive", "Product root search")
    try require(Set(search("start.atlassian.com")) == ["jira", "confluence"], "Shared host")
    for address in ["https://x.com.example.org", "https://x.com@evil.test", "http://x.com",
                    "https://x.com/account/123", "https://x.com?code=abc", "https://x.com:8888",
                    "https://notx.com", "javascript:alert(1)"] {
      try require(!search(address).contains("x"), "Incorrectly trusted " + address)
    }
    for bad in ["", "work", "example .org", "https://", "mailto:me@example.com", "//example.com",
                "https://test:password@example.com", "file:///tmp/test", "https://foo..org",
                "https://example.com:65536", "http://example.com\n.test", "ftp://example.com",
                "example.com:", "https://[x.com]", "123.456.789.123", "https://example.com:987654321234567890123456",
                "https://www.-example.com", "https://example-.org", "https://example.org:0",
                "javascript://example.org", "https://example.com\\@other.org/"] {
      try require(CatalogChoice.address(bad) == nil, "Invalid website accepted " + bad)
    }
    try require(CatalogChoice.address(" example.org/work?team=a#start ")?.absoluteString ==
      "https://example.org/work?team=a#start", "Lost website path")
    try require(CatalogChoice.address("localhost:8273")?.port == 8273, "Local site")
    try require(CatalogChoice.address("http://[::1]:8090/")?.port == 8090 &&
      CatalogChoice.address("127.0.0.1:8090")?.port == 8090, "Loopback site")
    try require(CatalogChoice.address("café.fr")?.absoluteString == "https://xn--caf-dma.fr",
      "International website")
    try require(CatalogChoice.address("example.org/?target=https://example.net")?.host() == "example.org",
      "URL in a query parameter")
    try require(ConnectionHealth.browserHome("https://x.com/home?token=sample#secret")?.absoluteString ==
      "https://x.com/home", "Sensitive URL forwarded")
    try require(ConnectionHealth.browserHome("mailto:a@example.org") == nil &&
      ConnectionHealth.browserHome("https://user:password@example.org") == nil, "Unsafe browser URL")
    try require(ConnectionHealth.page("https://x.com/i/flow/login") == .signIn &&
      ConnectionHealth.page("https://accounts.google.com/ServiceLogin") == .signIn &&
      ConnectionHealth.page("https://accounts.google.co.uk/ServiceLogin") == .signIn &&
      ConnectionHealth.page("https://accounts.google.com.example.com/") == .loaded &&
      ConnectionHealth.page("https://example.okta.com/idp/idx/challenge") == .signIn &&
      ConnectionHealth.page("https://example.okta-emea.com/app/google/") == .signIn &&
      ConnectionHealth.page("https://example.oktapreview.com/") == .signIn &&
      ConnectionHealth.page("https://example.okta.com.example.test/") == .loaded &&
      ConnectionHealth.page("https://x.com/home") == .loaded, "Sign-in and page state")
    for code in [-7, -20, -100, -101, -102, -105, -106, -107, -111, -118, -130, -202,
                 -324, -354, -355, 401, 403, 404, 429, 503] {
      try require(ConnectionHealth.failed(code).message != nil &&
        ConnectionHealth.failed(code).summary.contains(String(code)), "Missing connection guidance")
    }

    let empty = try Workspace.emptyWorkspace(catalogJson: json)
    let custom = try empty.applying(command: .addService(catalogId: "__custom", name: "Notes",
      url: "https://notes.example.test/private/path?code=fixture#secret", account: .create(label: "New")))
    let site = try custom.snapshot().connections[0]
    try require(index.terms(for: site) == ["notes.example.test"], "Indexed private link details")
    for item in choices {
      let added = try empty.applying(command: .addService(catalogId: item.id, name: item.name, url: nil,
        account: .create(label: "Work")))
      let c = try added.snapshot().connections[0]
      try require(index.terms(for: c).contains(item.host)
        && Set(item.aliases ?? []).isSubset(of: index.terms(for: c)), "Missing switcher or settings search terms")
      try require(c.startUrl == item.url && !item.host.isEmpty &&
        routeNavigation(connection: c, destination: item.url, subframe: false, userLink: false) == .inPane,
        "Unreachable catalog entry " + item.id)
      for target in ["https://" + item.host + ".example.invalid/", "https://" + item.host + "@elsewhere.invalid/",
                     "http://" + item.host + "/login",
                     "file:///tmp/test", "javascript:void(0)"] {
        try require(routeNavigation(connection: c, destination: target, subframe: false, userLink: false) == .refuse,
          "Unsafe redirect for " + item.id)
      }
      try require(routeNavigation(connection: c, destination: "https://copilot.com/", subframe: false,
        userLink: false) == (item.id == "copilot" ? .inPane : .refuse), "Copilot redirect scope")
      try require(search(item.name).contains(item.id) && search(item.id).contains(item.id),
        "Cannot search " + item.id)
      if ["meet", "gchat", "gvoice"].contains(item.id) {
        let login = googleSignInEntry(connection: c, destination: item.url)
        let parts = login.flatMap { URLComponents(string: $0) }
        try require(parts?.host == "accounts.google.com"
          && parts?.queryItems?.first(where: { $0.name == "continue" })?.value == item.url,
          "Unsafe or missing Google sign-in continuation")
        try require(googleSignInEntry(connection: c, destination: item.url + "room?key=fixture") == nil,
          "Changed a direct room link")
      }
      let removed = try added.applying(command: .edit(change: .removeService(service: c.id)))
      try require(removed.savedLogins().count == 1, "Missing saved login for " + item.id)
      let saved = try Workspace.restore(encoded: removed.encoded(), catalogJson: json)
      let restored = try saved.applying(command: .addService(catalogId: item.id, name: "", url: nil,
        account: .saved(storeId: c.storeId)))
      let again = try restored.snapshot().connections[0]
      try require(again.storeId == c.storeId && again.accountLabel == "Work", "Lost store " + item.id)
      let fresh = try restored.applying(command: .addService(catalogId: item.id, name: "", url: nil,
        account: .create(label: "Work")))
      let pair = try fresh.snapshot().connections
      try require(pair[0].storeId != pair[1].storeId && pair[0].accountLabel != pair[1].accountLabel,
        "Account isolation failed for " + item.id)
      if item.id == "x" {
        for target in ["https://twitter.com/login", "https://x.com/i/flow/login", "https://appleid.apple.com/auth/authorize",
                       "https://accounts.google.com/ServiceLogin"] {
          try require(routeNavigation(connection: c, destination: target, subframe: false, userLink: false) == .inPane,
            "Blocked X provider redirect")
        }
        for target in ["https://appleid.apple.com.example.org/", "https://accounts.google.com.example.org/",
                       "https://x.com.example.org/", "javascript:alert(1)", "https://x.com@other.test/"] {
          try require(routeNavigation(connection: c, destination: target, subframe: false, userLink: false) == .refuse,
            "Overbroad X exception")
        }
      }
    }
    let oauth = OAuth()
    oauth.needsConsent = true
    func parameters(_ slack: Bool) -> [String: String] {
      let url = oauth.loginURL(slack: slack, clientId: "fixture", redirect: "http://127.0.0.1:45555/oauth/callback")
      let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
      return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    }
    let gmail = parameters(false)
    try require(gmail["prompt"] == "select_account consent" && gmail["access_type"] == "offline"
      && gmail["code_challenge_method"] == "S256" && gmail["state"]?.isEmpty == false
      && gmail["scope"] == "https://www.googleapis.com/auth/gmail.readonly", "Google offline authorization")
    let callback = "http://127.0.0.1:45555/oauth/callback"
    let state = gmail["state"] ?? ""
    let accepted = callback + "?state=" + state + "&code=fixture"
    let reply = try oauth.code(url: URL(string: accepted)!, redirect: callback)?.get()
    try require(reply?.0 == "fixture" && reply?.1 == callback, "Valid OAuth callback rejected")
    for invalid in [callback + "?state=stale&code=fixture", accepted + "&state=" + state,
                    accepted + "#fragment", accepted.replacingOccurrences(of: "45555", with: "45556"),
                    accepted.replacingOccurrences(of: "callback", with: "another")] {
      try require(oauth.code(url: URL(string: invalid)!, redirect: callback) == nil, "Invalid OAuth callback accepted")
    }
    for denied in [accepted + "&code=second", accepted + "&error=declined", callback + "?state=" + state] {
      guard case .failure? = oauth.code(url: URL(string: denied)!, redirect: callback)
      else { throw Failure("Invalid OAuth grant accepted") }
    }
    oauth.needsConsent = false
    try require(parameters(false)["prompt"] == "select_account", "Unexpected repeated consent")
    let slack = parameters(true)
    try require(slack["access_type"] == nil && slack["user_scope"]?.contains("chat:write") == false,
      "Unexpected Slack grant")
  }
}
