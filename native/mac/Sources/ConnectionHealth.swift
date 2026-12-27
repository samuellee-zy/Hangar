import Foundation

/// Only main-document results count. A successful HTTP reply says nothing about
/// whose account is open. Never use this signal to authorize a message connector.
enum ConnectionHealth: Equatable {
  case sleeping, loading, slow, loaded, signIn, refused, unavailable, siteError
  case failed(Int)

  var summary: String {
    switch self {
    case .sleeping: "Sleeping"
    case .loading: "Opening website…"
    case .slow: "Waiting for the website"
    case .loaded: "Page loaded"
    case .signIn: "Sign-in page"
    case .refused: "Redirect blocked"
    case .unavailable: "Browser unavailable"
    case .siteError: "X reported a problem"
    case .failed(let code): code < 0 ? "Connection failed (\(code))" : "Website error (HTTP \(code))"
    }
  }

  var name: String {
    switch self {
    case .sleeping: "sleeping"
    case .loading: "loading"
    case .slow: "slow"
    case .loaded: "loaded"
    case .signIn: "sign-in"
    case .refused: "blocked"
    case .unavailable: "unavailable"
    case .siteError: "site-error"
    case .failed(let code): code < 0 ? "network-error" : "http-error"
    }
  }

  var message: String? {
    switch self {
    case .sleeping, .loaded, .loading, .signIn: return nil
    case .slow: return "Still waiting for the page. Check your connection and look for a macOS Keychain prompt from Hangar."
    case .refused: return "Hangar stopped a redirect outside this connection’s allowed sites."
    case .unavailable: return "The browser couldn’t open this page."
    case .siteError: return "X reported a problem loading this page. Retry or check X in your browser."
    case .failed(let code):
      switch code {
      case -106: return "Your Mac appears to be offline. Check your internet connection."
      case -105, -137: return "The website address couldn’t be found. Check the address or your DNS settings."
      case -130, -111: return "Couldn’t reach the site through your proxy. Check the proxy in Advanced settings."
      case -118, -7: return "The site took too long to respond. Check your connection and try again."
      case -299 ... -200, -107: return "The site couldn’t establish a secure connection. Check your network and Mac’s date and time."
      case -20: return "A browser rule blocked this page. Review this account’s blocking settings."
      case -102: return "The site refused the connection. Check your network and try again."
      case -100, -101, -324: return "The site closed the connection before the page loaded. Try again."
      case -354, -355: return "The page arrived incomplete. Check your connection and try again."
      case ..<0: return "The page couldn’t load (network error \(code)). Check your connection and try again."
      case 401: return "The site requires sign-in (401). Sign in below or open the website in your browser."
      case 403: return "The site refused access (403). It may require verification in your browser."
      case 404, 410: return "The site couldn’t find this page (\(code)). Check the website address."
      case 429: return "The site is limiting requests (429). Wait before trying again."
      case 500...599: return "The site reported a server error (\(code)). Try again later."
      default: return "The site couldn’t open this page (HTTP \(code))."
      }
    }
  }

  static func page(_ raw: String) -> Self {
    guard let url = URL(string: raw), let host = url.host()?.lowercased() else { return .loading }
    let path = url.path.lowercased()
    if ["login.microsoftonline.com", "login.microsoft.com", "login.live.com",
        "appleid.apple.com", "idmsa.apple.com", "accounts.google.com", "accounts.youtube.com",
        "login.salesforce.com", "login.yahoo.com", "account.proton.me",
        "id.atlassian.com", "auth.atlassian.com"].contains(host)
      || (host.hasPrefix("accounts.google.") && host.wholeMatch(of: #/accounts\.google\.(?:co\.|com\.)?[a-z]{2}/#) != nil)
      || host.wholeMatch(of: #/[a-z0-9][a-z0-9-]{0,62}\.(?:okta|okta-emea|oktapreview)\.com/#) != nil
      || (host == "x.com" && path.hasPrefix("/i/flow/login"))
      || path.split(separator: "/").contains(where: { ["login", "signin", "sign-in", "sign_in", "sso"].contains($0) }) {
      return .signIn
    }
    return .loaded
  }

  /// Browser handoff starts at a safe home address. It must never forward
  /// an OAuth callback, the current document, credentials or a signed query.
  static func browserHome(_ raw: String) -> URL? {
    guard var url = URLComponents(string: raw),
      url.scheme?.lowercased() == "https" || url.scheme?.lowercased() == "http",
      url.user == nil, url.password == nil, url.host?.isEmpty == false else { return nil }
    url.query = nil
    url.fragment = nil
    if url.path.lowercased().contains("callback") { url.path = "/" }
    return url.url
  }
}
