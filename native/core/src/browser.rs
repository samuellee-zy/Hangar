//! The host supplies frame facts. A page cannot select an account or make its own OS permission grant.
use crate::BrowserConnection;
use url::Url;

#[derive(uniffi::Enum, Debug, PartialEq, Eq)]
pub enum NavigationRoute {
    InPane,
    External,
    Refuse,
}

fn allowed(url: &Url, hosts: &[String]) -> bool {
    url.host_str().is_some_and(|host| {
        // Allow Google’s regional Accounts redirects for a Google-enabled connection.
        let regional = host
            .strip_prefix("accounts.google.")
            .and_then(|suffix| {
                let country = suffix
                    .strip_prefix("co.")
                    .or_else(|| suffix.strip_prefix("com."))
                    .unwrap_or(suffix);
                (country.len() == 2 && country.bytes().all(|c| c.is_ascii_lowercase()))
                    .then_some(())
            })
            .is_some()
            && hosts.iter().any(|h| h == "accounts.google.com");
        regional
            || hosts.iter().any(|h| {
                let own = h.to_ascii_lowercase();
                !own.is_empty() && (host == own || host.ends_with(&format!(".{own}")))
            })
    })
}

/// A provider's user-facing product, before a service's broader sign-in/host allowlist.
#[derive(uniffi::Enum, Debug, PartialEq, Eq)]
pub enum ProductLink {
    GoogleForms,
    GoogleDocs,
    GoogleSheets,
    GoogleSlides,
    SlackHuddle,
    TeamsCall,
}

fn https_product_url(raw: &str) -> Option<Url> {
    let url = Url::parse(raw).ok()?;
    (url.scheme() == "https"
        && url.port().is_none()
        && url.username().is_empty()
        && url.password().is_none())
    .then_some(url)
}

fn valid_dns_label(label: &str) -> bool {
    (1..=63).contains(&label.len())
        && !label.starts_with('-')
        && !label.ends_with('-')
        && label
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || c == b'-')
}

// An Okta tenant is a single organization, never the whole parent domain.
// Custom identity domains must be named explicitly in this connection's settings.
fn workspace_identity_host(connection: &BrowserConnection, host: &str) -> bool {
    okta_tenant(host)
        || connection
            .extra_hosts
            .iter()
            .any(|h| h.eq_ignore_ascii_case(host))
}

fn okta_tenant(host: &str) -> bool {
    [".okta.com", ".okta-emea.com", ".oktapreview.com"]
        .iter()
        .filter_map(|suffix| host.strip_suffix(suffix))
        .any(|org| valid_dns_label(org) && !org.ends_with("-admin"))
}

fn google_workspace(connection: &BrowserConnection) -> bool {
    connection.account_provider == "google"
        && !matches!(connection.catalog_id.as_str(), "custom" | "__custom")
        && connection.hosts.iter().any(|h| h == "accounts.google.com")
}

/// Eligible to ask for same-device verification. Allowing a web host in
/// connection settings never grants it access to a Mac app or local services.
#[uniffi::export]
pub fn workspace_okta_site(connection: &BrowserConnection, site: &str) -> bool {
    google_workspace(connection)
        && https_product_url(site).is_some_and(|url| url.host_str().is_some_and(okta_tenant))
}

// Keep the original request, including any provider-owned POST, in Chromium's
// existing account context. This grants no new trust to mail links, scripts,
// media prompts or a second identity provider.
#[uniffi::export]
pub fn workspace_sign_in(
    connection: &BrowserConnection,
    source: &str,
    destination: &str,
    method: &str,
) -> bool {
    if !google_workspace(connection) || !matches!(method, "GET" | "POST") {
        return false;
    }
    let (Some(from), Some(to)) = (https_product_url(source), https_product_url(destination)) else {
        return false;
    };
    let (Some(origin), Some(target)) = (from.host_str(), to.host_str()) else {
        return false;
    };
    if origin == "accounts.google.com" {
        return workspace_identity_host(connection, target);
    }
    if !workspace_identity_host(connection, origin) {
        return false;
    }
    if origin == target || target == "accounts.google.com" {
        return true;
    }
    // Legacy Workspace SAML profiles can submit to either of these Google
    // assertion consumer endpoints. Keep other paths out of the connection.
    if target == "www.google.com" && method == "POST" {
        let path = to.path().strip_suffix('/').unwrap_or(to.path());
        return path == "/acs"
            || path
                .strip_prefix("/a/")
                .and_then(|p| p.strip_suffix("/acs"))
                .is_some_and(|domain| {
                    domain.len() <= 253
                        && domain.contains('.')
                        && domain.split('.').all(valid_dns_label)
                });
    }
    false
}

#[uniffi::export]
pub fn product_link(destination: String) -> Option<ProductLink> {
    classify_product(&https_product_url(&destination)?)
}

fn classify_product(url: &Url) -> Option<ProductLink> {
    use ProductLink::*;
    let host = url.host_str()?;
    let mut parts = url.path_segments()?;
    let product = parts.next()?;
    if teams_host(host) {
        let invite = match product {
            "meet" => parts.next().is_some_and(|id| !id.is_empty()),
            "l" => match parts.next() {
                Some("meetup-join") => parts.next().is_some_and(|id| !id.is_empty()),
                Some("call") => parts.collect::<Vec<_>>() == ["0", "0"],
                _ => false,
            },
            _ => false,
        };
        return invite.then_some(TeamsCall);
    }
    match (host, product) {
        ("forms.gle", _) | ("forms.google.com", _) | ("docs.google.com", "forms") => {
            Some(GoogleForms)
        }
        ("docs.google.com", "document") => Some(GoogleDocs),
        ("docs.google.com", "spreadsheets") => Some(GoogleSheets),
        ("docs.google.com", "presentation") => Some(GoogleSlides),
        (host, "huddle") if host == "slack.com" || host.ends_with(".slack.com") => {
            Some(SlackHuddle)
        }
        _ => None,
    }
}

fn teams_host(host: &str) -> bool {
    matches!(
        host,
        "teams.microsoft.com" | "teams.cloud.microsoft" | "teams.live.com"
    )
}

#[uniffi::export]
pub fn teams_origin(destination: String) -> bool {
    https_product_url(&destination).is_some_and(|url| url.host_str().is_some_and(teams_host))
}

/// Only chat providers configured for this connection can initiate document handoff.
#[uniffi::export]
pub fn chat_file_source(catalog_id: String, source: String) -> bool {
    let Some(url) = https_product_url(&source) else {
        return false;
    };
    match catalog_id.as_str() {
        "gmail" | "gchat" => matches!(url.host_str(), Some("mail.google.com" | "chat.google.com")),
        "teams" => url.host_str().is_some_and(teams_host),
        _ => false,
    }
}

fn shared_file(url: &Url) -> bool {
    let host = url.host_str().unwrap_or("");
    let path = url.path();
    match host {
        "docs.google.com" => {
            matches!(
                classify_product(url),
                Some(
                    ProductLink::GoogleDocs | ProductLink::GoogleSheets | ProductLink::GoogleSlides
                )
            ) && path.contains("/d/")
        }
        "drive.google.com" => {
            path.contains("/file/d/")
                || path.contains("/folders/")
                || (path.trim_end_matches('/') == "/open"
                    && url.query_pairs().any(|(k, v)| k == "id" && !v.is_empty()))
        }
        "chat.google.com" => path.ends_with("/api/get_attachment_url"),
        "1drv.ms" => path.len() > 1,
        "onedrive.live.com" | "onedrive.com" => {
            path.len() > 1
                || url
                    .query_pairs()
                    .any(|(k, _)| matches!(k.as_ref(), "id" | "resid" | "cid"))
        }
        host if host.ends_with(".sharepoint.com") => {
            let lower = path.to_ascii_lowercase();
            let first = lower.split('/').nth(1).unwrap_or("");
            (first.starts_with(':') && first.ends_with(':') && first.len() == 3)
                || lower.contains("/_layouts/15/doc.aspx")
                || lower.contains("/shared%20documents/")
                || lower.rsplit_once('.').is_some_and(|(_, ext)| {
                    matches!(
                        ext,
                        "docx" | "doc" | "xlsx" | "xls" | "pptx" | "ppt" | "pdf" | "one"
                    )
                })
        }
        "word.cloud.microsoft" | "excel.cloud.microsoft" | "powerpoint.cloud.microsoft" => {
            path.len() > 1 && !path.starts_with("/login")
        }
        host if host.ends_with(".officeapps.live.com") => {
            path.to_ascii_lowercase().ends_with(".aspx")
        }
        _ => false,
    }
}

/// Preserve the original sharing URL, including fragments and provider checks.
/// Teams file cards can also supply the file's actual web address in objectUrl.
#[uniffi::export]
pub fn chat_file_destination(destination: String) -> Option<String> {
    let url = https_product_url(&destination)?;
    let host = url.host_str()?;
    if teams_host(host)
        && url
            .path()
            .strip_prefix("/l/file/")
            .is_some_and(|id| !id.is_empty())
    {
        if let Some((_, raw)) = url
            .query_pairs()
            .find(|(k, _)| k.eq_ignore_ascii_case("objectUrl"))
        {
            if https_product_url(&raw).is_some_and(|file| shared_file(&file)) {
                return Some(raw.into_owned());
            }
        }
        return Some(destination);
    }
    let wrapper = (host == "www.google.com" && url.path() == "/url")
        || host == "safelinks.protection.outlook.com"
        || host.ends_with(".safelinks.protection.outlook.com");
    if shared_file(&url)
        || wrapper
            && url.query_pairs().any(|(key, value)| {
                matches!(key.as_ref(), "url" | "q")
                    && https_product_url(&value).is_some_and(|target| {
                        shared_file(&target)
                            || target.host_str().is_some_and(teams_host)
                                && target.path().starts_with("/l/file/")
                    })
            })
    {
        Some(destination)
    } else {
        None
    }
}

/// Scope reuse to the team and conversation. Keep unknown link shapes distinct.
#[uniffi::export]
pub fn slack_huddle_key(destination: String, conversation: bool) -> Option<String> {
    let url = https_product_url(&destination)?;
    let host = url.host_str()?;
    if host != "slack.com" && !host.ends_with(".slack.com") {
        return None;
    }
    let mut parts = url.path_segments()?;
    match parts.next()? {
        "huddle" => (),
        "client" if conversation && host == "app.slack.com" => (),
        _ => return None,
    }
    match (parts.next(), parts.next()) {
        (Some(team), Some(channel)) if !team.is_empty() && !channel.is_empty() => {
            Some(format!("{team}/{channel}"))
        }
        _ if classify_product(&url) == Some(ProductLink::SlackHuddle) => Some(destination),
        _ => None,
    }
}

/// The host records the initiating frame and disposition before Chromium
/// creates a browser. Redirects carry only the original GET activation.
#[derive(uniffi::Record, Clone)]
pub struct NavigationRequest {
    pub source: String,
    pub destination: String,
    pub method: String,
    pub subframe: bool,
    pub new_tab: bool,
    pub popup: bool,
    pub gesture: bool,
    pub redirect: bool,
    pub activated: bool,
}

fn authentication(url: &Url) -> bool {
    if url.scheme() != "https" || url.port().is_some() {
        return false;
    }
    allowed(url, &["accounts.google.com".into()])
        || matches!(
            url.host_str(),
            Some(
                "accounts.youtube.com"
                    | "myaccount.google.com"
                    | "gds.google.com"
                    | "login.microsoftonline.com"
                    | "passwordreset.microsoftonline.com"
                    | "login.live.com"
                    | "login.microsoft.com"
                    | "account.live.com"
                    | "signup.live.com"
                    | "appleid.apple.com"
                    | "idmsa.apple.com"
                    | "id.atlassian.com"
                    | "auth.atlassian.com"
                    | "auth.muse.ai"
                    | "auth.meta.com"
            )
        )
        || url.path_segments().is_some_and(|mut parts| {
            matches!(
                parts.next(),
                Some(
                    "login" | "signin" | "sign_in" | "auth" | "oauth" | "oauth2" | "sso" | "verify"
                )
            )
        })
        || url
            .query_pairs()
            .any(|(k, _)| matches!(k.as_ref(), "SAMLRequest" | "client_id"))
}

fn document_link(url: &Url) -> bool {
    let host = url.host_str().unwrap_or("");
    matches!(
        host,
        "docs.google.com"
            | "sheets.google.com"
            | "slides.google.com"
            | "drive.google.com"
            | "forms.gle"
            | "forms.google.com"
            | "1drv.ms"
            | "onedrive.com"
            | "onedrive.live.com"
            | "onedrive.cloud.microsoft"
            | "sharepoint.com"
    ) || host.ends_with(".sharepoint.com")
        || host.ends_with(".onedrive.com")
        || chat_file_destination(url.as_str().to_owned()).is_some()
}

/// A direct in-place click may target a sibling app in this provider. A
/// matching domain in a custom connection never overrides a browser handoff.
#[uniffi::export]
pub fn sibling_service(
    connection: &BrowserConnection,
    request: NavigationRequest,
) -> Option<String> {
    let r = request;
    if !r.gesture
        || r.new_tab
        || r.popup
        || r.subframe
        || r.redirect
        || r.activated
        || r.method != "GET"
    {
        return None;
    }
    let url = https_product_url(&r.destination)?;
    let source = https_product_url(&r.source)?;
    if authentication(&url) || document_link(&url) || !allowed(&source, &connection.hosts) {
        return None;
    }
    let product = match (connection.account_provider.as_str(), url.host_str()?) {
        ("google", "calendar.google.com") => "gcal",
        ("google", "mail.google.com") => "gmail",
        ("google", "chat.google.com") => "gchat",
        ("microsoft", "outlook.office.com") if url.path().starts_with("/mail/") => "outlook",
        ("microsoft", "teams.microsoft.com" | "teams.cloud.microsoft")
            if url.path().starts_with("/l/chat/") || url.path().starts_with("/l/channel/") =>
        {
            "teams"
        }
        _ => return None,
    };
    (product != connection.catalog_id).then(|| product.to_owned())
}

#[uniffi::export]
pub fn decide_navigation(
    connection: Option<BrowserConnection>,
    request: NavigationRequest,
) -> NavigationRoute {
    use NavigationRoute::*;
    let r = request;
    let clicked = r.method == "GET" && (r.activated || (r.gesture && !r.redirect));
    let Some(c) = connection.as_ref() else {
        let route = route_muse_navigation(r.destination.clone(), r.subframe, clicked);
        if clicked
            && r.new_tab
            && route == InPane
            && https_product_url(&r.destination)
                .is_some_and(|u| !authentication(&u) && u.host_str() == Some("muse.ai"))
        {
            return External;
        }
        return route;
    };
    if !r.subframe && workspace_sign_in(c, &r.source, &r.destination, &r.method) {
        return InPane;
    }
    let baseline = basic_route(
        &c.hosts,
        &r.destination,
        r.subframe,
        clicked,
        secure_home(c),
    );
    if !clicked || baseline == Refuse {
        return baseline;
    }
    let Ok(url) = Url::parse(&r.destination) else {
        return Refuse;
    };
    if !matches!(url.scheme(), "http" | "https") {
        return baseline;
    }
    let internal = allowed(&url, &c.hosts);
    if internal && authentication(&url) {
        return InPane;
    }
    if r.subframe && !chat_file_source(c.catalog_id.clone(), r.source.clone()) {
        return baseline;
    }
    if r.new_tab || document_link(&url) {
        return External;
    }
    let same_origin = |raw: &str| Url::parse(raw).is_ok_and(|u| u.origin() == url.origin());
    let service = same_origin(&c.start_url)
        || same_origin(&r.source)
        || (c.catalog_id == "slack" && url.host_str().is_some_and(|h| h.ends_with(".slack.com")))
        || (c.catalog_id == "teams" && url.host_str().is_some_and(teams_host))
        || allowed(&url, &c.extra_hosts);
    // A provider popup may need its opener and the original account context.
    if internal && (service || r.popup) {
        InPane
    } else {
        External
    }
}

/// These main-frame hosts were observed in the signed Mac app during Muse sign-in.
#[uniffi::export]
pub fn route_muse_navigation(
    destination: String,
    subframe: bool,
    user_link: bool,
) -> NavigationRoute {
    if https_product_url(&destination).is_some_and(|url| {
        matches!(
            url.host_str(),
            Some(
                "muse.ai"
                    | "auth.muse.ai"
                    | "auth.meta.com"
                    | "www.facebook.com"
                    | "www.instagram.com"
            )
        )
    }) {
        return NavigationRoute::InPane;
    }
    basic_route(&[], &destination, subframe, user_link, true)
}

/// Keep the product's origin for storage, permissions and page customizations. Its
/// public homepage can lead a signed-out browser to a Workspace marketing page.
#[uniffi::export]
pub fn google_sign_in_entry(connection: &BrowserConnection, destination: String) -> Option<String> {
    let (home, product, service, continuation) = match connection.catalog_id.as_str() {
        "gmail" => (
            "https://mail.google.com/",
            "gmail",
            "mail",
            "https://mail.google.com/mail/",
        ),
        "gcal" => (
            "https://calendar.google.com/",
            "calendar",
            "cl",
            "https://calendar.google.com/calendar/r",
        ),
        // Signed-out homepage requests can redirect to apps.google.com or
        // Workspace marketing. Keep the return URL fixed to the selected app.
        "meet" => (
            "https://meet.google.com/",
            "meet",
            "",
            "https://meet.google.com/",
        ),
        "gchat" => (
            "https://chat.google.com/",
            "chat",
            "",
            "https://chat.google.com/",
        ),
        "gvoice" => (
            "https://voice.google.com/",
            "voice",
            "",
            "https://voice.google.com/",
        ),
        _ => return None,
    };
    let home = Url::parse(home).ok()?;
    let start = Url::parse(&connection.start_url).ok()?;
    let target = Url::parse(&destination).ok()?;
    let mut login = Url::parse("https://accounts.google.com/ServiceLogin").ok()?;
    if start.origin() != home.origin()
        || !start.username().is_empty()
        || start.password().is_some()
        || !allowed(&home, &connection.hosts)
        || !allowed(&login, &connection.hosts)
    {
        return None;
    }
    if target != home {
        if target.scheme() != "https"
            || target.host_str() != Some("workspace.google.com")
            || target.port().is_some()
            || !target.username().is_empty()
            || target.password().is_some()
        {
            return None;
        }
        let path: Vec<_> = target.path().trim_matches('/').split('/').collect();
        let path = match path.as_slice() {
            ["intl", locale, rest @ ..] if !locale.is_empty() => rest,
            other => other,
        };
        if path != ["products", product] && path != [product] {
            return None;
        }
    }
    if !service.is_empty() {
        login.query_pairs_mut().append_pair("service", service);
    }
    login
        .query_pairs_mut()
        .append_pair("continue", continuation);
    Some(login.into())
}

#[uniffi::export]
pub fn route_navigation(
    connection: &BrowserConnection,
    destination: String,
    subframe: bool,
    user_link: bool,
) -> NavigationRoute {
    basic_route(
        &connection.hosts,
        &destination,
        subframe,
        user_link,
        secure_home(connection),
    )
}

fn secure_home(connection: &BrowserConnection) -> bool {
    connection
        .start_url
        .get(..6)
        .is_some_and(|s| s.eq_ignore_ascii_case("https:"))
}

fn basic_route(
    hosts: &[String],
    destination: &str,
    subframe: bool,
    user_link: bool,
    https_only: bool,
) -> NavigationRoute {
    use NavigationRoute::*;
    let Ok(url) = Url::parse(destination) else {
        return Refuse;
    };
    match url.scheme() {
        "about" if url.path() == "blank" || subframe && url.path() == "srcdoc" => InPane,
        "https" | "http"
            if url.host().is_some() && url.username().is_empty() && url.password().is_none() =>
        {
            // An HTTPS service must not silently downgrade its own sign-in or
            // top-level document. Explicit HTTP custom sites remain supported.
            if !subframe && https_only && url.scheme() == "http" && allowed(&url, hosts) {
                Refuse
            } else if subframe || allowed(&url, hosts) {
                InPane
            } else if user_link {
                External
            } else {
                Refuse
            }
        }
        "blob" if subframe => InPane,
        "mailto" | "tel" | "sms" | "facetime" | "facetime-audio" | "zoommtg" | "zoomus"
        | "msteams" | "webex" | "wbx" | "slack" | "discord" | "figma" | "linear" | "notion"
        | "spotify" | "tg" | "whatsapp" | "obsidian" | "vscode"
            if user_link && !subframe =>
        {
            External
        }
        _ => Refuse,
    }
}

#[uniffi::export]
pub fn may_request_media(connection: &BrowserConnection, origin: String) -> bool {
    connection.media_allowed
        && (connection.catalog_id != "teams" || teams_origin(origin.clone()))
        && Url::parse(&origin)
            .is_ok_and(|url| url.scheme() == "https" && allowed(&url, &connection.hosts))
}

/// Context-menu actions are explicit. A normal web address opens in the default browser.
#[uniffi::export]
pub fn can_open_web_link(destination: String) -> bool {
    Url::parse(&destination).is_ok_and(|url| {
        matches!(url.scheme(), "http" | "https")
            && url.host().is_some()
            && url.username().is_empty()
            && url.password().is_none()
    })
}

#[uniffi::export]
pub fn can_unload(playing: bool, capturing: bool, child_window_open: bool) -> bool {
    !playing && !capturing && !child_window_open
}
