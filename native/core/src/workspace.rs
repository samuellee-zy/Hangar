//! The native envelope preserves layout and preference fields intact while assigning browser stores.
mod logins;
use crate::layout::{Layout, LayoutSession, PaneCommand};
pub use logins::SavedLogin;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::{BTreeMap, HashMap, HashSet};
use std::sync::Arc;
use uuid::Uuid;

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum WorkspaceError {
    #[error("{message}")]
    Invalid { message: String },
}
pub(crate) type Result<T> = std::result::Result<T, WorkspaceError>;
pub(crate) fn invalid(message: &str) -> WorkspaceError {
    WorkspaceError::Invalid {
        message: message.into(),
    }
}
pub(crate) fn field<'a>(value: &'a Value, key: &str) -> Result<&'a str> {
    value[key]
        .as_str()
        .filter(|s| !s.is_empty())
        .ok_or_else(|| invalid(&format!("Missing {key}")))
}
pub(crate) fn array<'a>(value: &'a Value, key: &str) -> Result<&'a Vec<Value>> {
    value[key]
        .as_array()
        .ok_or_else(|| invalid(&format!("Invalid {key} list")))
}
fn uid() -> String {
    Uuid::new_v4().to_string()
}

#[derive(Clone, Serialize, Deserialize)]
struct Profile {
    #[serde(skip)]
    sessions: HashMap<String, LayoutSession>,
    format: u32,
    #[serde(default)]
    starter_labels_updated: bool,
    config: Value,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    saved_logins: Vec<SavedLogin>,
    // Only accounts in this workspace may have an active binding.
    stores: BTreeMap<String, String>,
}
#[derive(Deserialize, Clone)]
#[serde(rename_all = "camelCase")]
struct Entry {
    id: String,
    name: String,
    icon: Option<String>,
    color: Option<String>,
    initials: Option<String>,
    provider: String,
    url: String,
    allowed_hosts: Vec<String>,
    #[serde(default)]
    blank_popups: bool,
    #[serde(default)]
    passthrough: Vec<String>,
    endpoint: Option<Value>,
}
type Catalog = HashMap<String, Entry>;
fn catalog(raw: &str) -> Result<Arc<Catalog>> {
    let entries: Vec<Entry> =
        serde_json::from_str(raw).map_err(|_| invalid("Invalid bundled service catalog"))?;
    Ok(Arc::new(
        entries
            .into_iter()
            .map(|entry| (entry.id.clone(), entry))
            .collect(),
    ))
}

#[derive(uniffi::Record, Clone)]
pub struct BrowserConnection {
    pub id: String,
    pub catalog_id: String,
    pub name: String,
    pub icon: String,
    pub color: String,
    pub initials: String,
    pub account_id: String,
    pub account_label: String,
    pub account_name: String,
    pub account_provider: String,
    pub store_id: String,
    pub start_url: String,
    pub hosts: Vec<String>,
    pub blank_popups: bool,
    pub media_allowed: bool,
    pub endpoint_json: Option<String>,
    pub keep_running: bool,
    pub hibernate: bool,
    pub notification_level: String,
    pub muted_from: String,
    pub muted_until: Option<i64>,
    pub muted: bool,
    pub zoom: f64,
    pub extra_hosts: Vec<String>,
    pub follows_catalog_shortcuts: bool,
    pub custom_css: String,
    pub custom_js: String,
    pub passthrough: Vec<String>,
    pub block_ads: bool,
    pub notifications: bool,
    pub service_notifications: bool,
}
#[derive(uniffi::Record, Clone)]
pub struct RailGroup {
    pub id: String,
    pub name: Option<String>,
    pub collapsed: bool,
    pub services: Vec<String>,
}
#[derive(uniffi::Record, Clone)]
pub struct WorkspaceName {
    pub id: String,
    pub name: String,
    pub services: Vec<String>,
}
#[derive(uniffi::Record, Clone, PartialEq, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Pane {
    pub id: String,
    pub service_id: String,
}
#[derive(uniffi::Record, Clone)]
pub struct WorkspaceAccount {
    pub id: String,
    pub label: String,
    pub provider: String,
    pub can_reuse: bool,
}
#[derive(uniffi::Record, Clone)]
pub struct WorkspaceSnapshot {
    pub workspaces: Vec<WorkspaceName>,
    pub accounts: Vec<WorkspaceAccount>,
    pub active_id: String,
    pub rail: Vec<RailGroup>,
    pub connections: Vec<BrowserConnection>,
    pub panes: Vec<Pane>,
    pub focused: Option<String>,
    pub dnd: bool,
    pub dnd_until: Option<i64>,
    pub rail_position: String,
    pub maximised: bool,
    pub can_restore_layout: bool,
    pub pane_headers: bool,
    pub compact: bool,
    pub shape: String,
    pub weights: Vec<f64>,
    pub row_weights: Vec<f64>,
    pub split_tree_json: Option<String>,
    pub custom_split: bool,
}
#[derive(uniffi::Enum)]
pub enum AccountChoice {
    Create { label: String },
    Share { id: String },
    Saved { store_id: String },
}
#[derive(uniffi::Enum)]
pub enum WorkspaceCommand {
    AddService {
        catalog_id: String,
        name: String,
        url: Option<String>,
        account: AccountChoice,
    },
    ForgetLogin {
        store_id: String,
    },
    Edit {
        change: crate::WorkspaceEdit,
    },
    Arrange {
        action: PaneCommand,
    },
    SetZoom {
        service: String,
        zoom: f64,
    },
    Select {
        service: String,
    },
    Switch {
        workspace: String,
    },
    ToggleFolder {
        folder: String,
    },
    Duplicate {
        service: String,
        reuse_account: bool,
    },
    SetMute {
        service: String,
        muted: bool,
    },
    SetBlocking {
        account: String,
        enabled: bool,
    },
}
#[derive(uniffi::Object)]
pub struct Workspace {
    profile: Profile,
    catalog: Arc<Catalog>,
    account_indices: HashMap<String, usize>,
    accounts: HashMap<String, WorkspaceAccount>,
}

#[derive(uniffi::Record)]
pub struct NotificationDecision {
    pub count: bool,
    pub banner: bool,
}

fn ids(values: &[Value]) -> Result<HashSet<&str>> {
    let mut ids = HashSet::new();
    for v in values {
        if !ids.insert(field(v, "id")?) {
            return Err(invalid("Duplicate identity in workspace file"));
        }
    }
    Ok(ids)
}

impl Workspace {
    fn link_accounts(
        &self,
        source: String,
        eligible: impl Fn(&BrowserConnection) -> bool,
    ) -> Result<Vec<BrowserConnection>> {
        let config = &self.profile.config;
        let services = array(config, "services")?;
        let service = services
            .iter()
            .find(|s| s["id"] == source)
            .ok_or_else(|| invalid("Unknown connection"))?;
        let origin = self.connection(service)?;
        if eligible(&origin) {
            return Ok(vec![origin]);
        }
        let workspace = self.workspace_for_service(source)?;
        let ws = array(config, "workspaces")?
            .iter()
            .find(|w| w["id"] == workspace)
            .ok_or_else(|| invalid("Unknown workspace"))?;
        let mut stores = HashSet::new();
        let mut accounts = Vec::new();
        for item in array(ws, "items")? {
            for id in item_services(item)? {
                if let Some(service) = services.iter().find(|s| s["id"] == id) {
                    let connection = self.connection(service)?;
                    if !eligible(&connection) {
                        continue;
                    }
                    if connection.store_id == origin.store_id {
                        return Ok(vec![connection]);
                    }
                    if stores.insert(connection.store_id.clone()) {
                        accounts.push(connection);
                    }
                }
            }
        }
        Ok(accounts)
    }

    fn checked(mut profile: Profile, catalog: Arc<Catalog>) -> Result<Arc<Self>> {
        if profile.format != 1 || profile.config["version"] != 5 {
            return Err(invalid("Unsupported profile format"));
        }
        let config = &profile.config;
        if let Some(p) = config.get("preferences").filter(|p| !p.is_null()) {
            if !p.is_object()
                || [
                    "behaviour",
                    "appearance",
                    "notifications",
                    "keyboard",
                    "network",
                    "downloads",
                    "sync",
                ]
                .iter()
                .any(|key| p.get(key).is_some_and(|v| !v.is_object()))
            {
                return Err(invalid("Invalid workspace preferences"));
            }
        }
        let accounts = ids(array(config, "accounts")?)?;
        let services = ids(array(config, "services")?)?;
        let workspaces = ids(array(config, "workspaces")?)?;
        if !config["layouts"].is_object() {
            return Err(invalid("Invalid workspace layouts"));
        }
        for account in array(config, "accounts")? {
            field(account, "label")?;
        }
        if !workspaces.contains(field(config, "activeWorkspaceId")?) {
            return Err(invalid("Unknown active workspace"));
        }
        let mut stores = HashSet::new();
        for account in accounts.iter() {
            let store = profile
                .stores
                .get(*account)
                .and_then(|s| Uuid::parse_str(s).ok());
            if !store.is_some_and(|s| !s.is_nil() && stores.insert(s)) {
                return Err(invalid(
                    "Missing or shared website store for distinct accounts",
                ));
            }
        }
        for saved in &profile.saved_logins {
            if saved.label.trim().is_empty()
                || saved.account_id.is_empty()
                || saved.provider.is_empty()
                || saved.provider == "custom"
                || !Uuid::parse_str(&saved.store_id)
                    .is_ok_and(|id| !id.is_nil() && stores.insert(id))
            {
                return Err(invalid("Invalid or shared saved login"));
            }
        }
        for svc in array(config, "services")? {
            if !accounts.contains(field(svc, "accountId")?) {
                return Err(invalid("Connection references a missing account"));
            }
            field(svc, "catalogId")?;
            field(svc, "name")?;
        }
        for ws in array(config, "workspaces")? {
            field(ws, "name")?;
            let items = array(ws, "items")?;
            ids(items)?;
            let mut members = HashSet::new();
            for item in items {
                if item["kind"] == "folder" {
                    field(item, "name")?;
                }
                for id in item_services(item)? {
                    if !services.contains(id) || !members.insert(id) {
                        return Err(invalid("Invalid workspace membership"));
                    }
                }
            }
            let id = field(ws, "id")?;
            let layout = &config["layouts"][id];
            if let Some(session) = profile
                .sessions
                .get_mut(id)
                .filter(|s| s.can_restore_layout())
            {
                session.reconcile(&read_layout(layout)?, &members);
            }
            if !layout.is_null() {
                read_layout(layout)?.validate_tree()?;
                let panes = array(layout, "panes")?;
                let pane_ids = ids(panes)?;
                let mut occupants = HashSet::new();
                if panes.len() > 4
                    || panes.iter().any(|p| {
                        let id = p["serviceId"].as_str().unwrap_or("");
                        !members.contains(id) || !occupants.insert(id)
                    })
                {
                    return Err(invalid("Invalid pane layout"));
                }
                if let Some(focus) = layout["focusedPaneId"].as_str() {
                    if !pane_ids.contains(focus) {
                        return Err(invalid("Missing focused pane"));
                    }
                }
            }
        }
        let records = array(config, "accounts")?;
        let accounts = logins::account_summaries(config, &catalog)?;
        let account_indices = records
            .iter()
            .enumerate()
            .map(|(i, a)| (a["id"].as_str().unwrap().to_owned(), i))
            .collect();
        Ok(Arc::new(Self {
            profile,
            catalog,
            accounts,
            account_indices,
        }))
    }

    fn connection(&self, svc: &Value) -> Result<BrowserConnection> {
        let config = &self.profile.config;
        let id = field(svc, "id")?;
        let account_id = field(svc, "accountId")?;
        let account = self
            .account_indices
            .get(account_id)
            .map(|&i| &config["accounts"][i])
            .ok_or_else(|| invalid("Unknown account"))?;
        let catalog_id = field(svc, "catalogId")?;
        let entry = self.catalog.get(catalog_id);
        let start = svc["url"]
            .as_str()
            .or_else(|| entry.map(|e| e.url.as_str()))
            .unwrap_or("");
        let mut hosts = if let Some(values) = svc["allowedHosts"].as_array() {
            strings(values)
        } else {
            entry.map(|e| e.allowed_hosts.clone()).unwrap_or_default()
        };
        if let Some(extra) = svc["extraAllowedHosts"].as_array() {
            hosts.extend(strings(extra));
        }
        Ok(BrowserConnection {
            id: id.into(),
            catalog_id: catalog_id.into(),
            name: field(svc, "name")?.into(),
            color: svc["color"]
                .as_str()
                .or_else(|| entry.and_then(|e| e.color.as_deref()))
                .unwrap_or("#666")
                .into(),
            initials: entry
                .and_then(|e| e.initials.clone())
                .unwrap_or_else(|| svc["name"].as_str().unwrap_or("").chars().take(2).collect()),
            icon: entry.and_then(|e| e.icon.clone()).unwrap_or_default(),
            account_id: account_id.into(),
            account_label: self.accounts[account_id].label.clone(),
            account_name: field(account, "label")?.into(),
            account_provider: account["provider"]
                .as_str()
                .or_else(|| entry.map(|e| e.provider.as_str()))
                .unwrap_or("custom")
                .into(),
            store_id: self.profile.stores[account_id].clone(),
            start_url: start.into(),
            hosts,
            extra_hosts: svc["extraAllowedHosts"]
                .as_array()
                .map(|a| strings(a))
                .unwrap_or_default(),
            follows_catalog_shortcuts: svc["keyboardPassthrough"].is_null(),
            custom_css: svc["customCss"].as_str().unwrap_or("").into(),
            custom_js: svc["customJs"].as_str().unwrap_or("").into(),
            passthrough: svc["keyboardPassthrough"]
                .as_array()
                .map(|v| strings(v))
                .unwrap_or_else(|| entry.map(|e| e.passthrough.clone()).unwrap_or_default()),
            blank_popups: entry.is_some_and(|entry| entry.blank_popups),
            media_allowed: entry.is_some() || svc["allowMedia"] == true,
            endpoint_json: svc
                .get("unreadEndpoint")
                .or_else(|| entry.and_then(|e| e.endpoint.as_ref()))
                .filter(|v| v.is_object())
                .map(Value::to_string),
            keep_running: svc["keepRunning"] == true,
            hibernate: svc["hibernate"] != false,
            muted_from: svc["mutedFrom"].as_str().unwrap_or("all").into(),
            notification_level: svc["notificationLevel"].as_str().unwrap_or("all").into(),
            muted_until: svc["mutedUntil"].as_i64(),
            muted: svc["playbackMuted"] == true,
            zoom: svc["zoom"]
                .as_f64()
                .or(config["preferences"]["behaviour"]["defaultZoom"].as_f64())
                .unwrap_or(1.0)
                .clamp(0.25, 5.0),
            service_notifications: svc["notifications"] != false,
            notifications: svc["notifications"] != false
                && config["preferences"]["notifications"]["enabled"] != false,
            block_ads: account["blockAds"]
                .as_bool()
                .unwrap_or(config["preferences"]["network"]["blockAds"] != false),
        })
    }
}

fn strings(values: &[Value]) -> Vec<String> {
    values
        .iter()
        .filter_map(|v| v.as_str().map(str::to_owned))
        .collect()
}
pub(crate) fn item_services(item: &Value) -> Result<Vec<&str>> {
    match field(item, "kind")? {
        "service" => Ok(vec![field(item, "id")?]),
        "folder" => array(item, "serviceIds")?
            .iter()
            .map(|v| v.as_str().ok_or_else(|| invalid("Invalid folder member")))
            .collect(),
        _ => Err(invalid("Invalid rail item")),
    }
}

#[uniffi::export]
impl Workspace {
    #[uniffi::constructor]
    pub fn restore(encoded: String, catalog_json: String) -> Result<Arc<Self>> {
        let mut profile: Profile =
            serde_json::from_str(&encoded).map_err(|_| invalid("Cannot read native profile"))?;
        if !profile.starter_labels_updated {
            for (id, old, new) in [
                ("studio", "Studio", "Google account 1"),
                ("personal", "Personal", "Google account 2"),
            ] {
                let seeded = array(&profile.config, "services")?.iter().any(|s| {
                    let service = s["catalogId"].as_str().unwrap_or_default();
                    matches!(service, "gmail" | "gcal")
                        && s["id"] == format!("probe-{service}-{id}")
                        && s["accountId"] == id
                });
                if seeded {
                    if let Some(account) =
                        profile.config["accounts"]
                            .as_array_mut()
                            .and_then(|accounts| {
                                accounts.iter_mut().find(|a| {
                                    a["id"] == id
                                        && a["partition"] == format!("persist:acct-{id}")
                                        && a["label"] == old
                                })
                            })
                    {
                        account["label"] = json!(new);
                    }
                }
            }
            profile.starter_labels_updated = true;
        }
        let catalog = catalog(&catalog_json)?;
        profile.find_starter_login(&catalog)?;
        Self::checked(profile, catalog)
    }

    pub fn protected_stores(&self) -> Vec<String> {
        self.account_indices
            .keys()
            .map(|id| self.profile.stores[id].clone())
            .chain(self.profile.saved_logins.iter().map(|a| a.store_id.clone()))
            .collect()
    }

    pub fn saved_logins(&self) -> Vec<SavedLogin> {
        self.profile.saved_logins.clone()
    }

    #[uniffi::constructor]
    pub fn empty_workspace(catalog_json: String) -> Result<Arc<Self>> {
        let config = json!({"version":5, "accounts":[], "services":[], "layouts":{},
            "workspaces":[{"id":"daily","name":"Daily","items":[]}], "activeWorkspaceId":"daily",
            "preferences":{"network":{"blockAds":true}}});
        Self::checked(
            Profile {
                format: 1,
                starter_labels_updated: true,
                saved_logins: vec![],
                sessions: HashMap::new(),
                config,
                stores: BTreeMap::new(),
            },
            catalog(&catalog_json)?,
        )
    }

    #[uniffi::constructor]
    pub fn daily_services(catalog_json: String) -> Result<Arc<Self>> {
        let catalog = catalog(&catalog_json)?;
        let mut accounts = BTreeMap::new();
        let mut services = vec![];
        for (id, account, label) in [
            ("gmail", "studio", "Google account 1"),
            ("gcal", "studio", "Google account 1"),
            ("gmail", "personal", "Google account 2"),
            ("messenger", "messenger", "Messenger"),
            ("slack", "slack", "Slack"),
            ("whatsapp", "whatsapp", "WhatsApp"),
        ] {
            let entry = catalog
                .get(id)
                .ok_or_else(|| invalid("Missing daily service in catalog"))?;
            accounts.insert(
                account,
                json!({"id":account,"provider":entry.provider,"label":label,"partition":format!("persist:acct-{account}")}),
            );
            services.push(json!({"id":format!("probe-{id}-{account}"),"catalogId":id,"accountId":account,"name":entry.name}));
        }
        let items = services
            .iter()
            .map(|s| json!({"kind":"service","id":s["id"]}))
            .collect::<Vec<_>>();
        let stores = accounts.keys().map(|k| (k.to_string(), uid())).collect();
        let pane_id = uid();
        let config = json!({"version":5,"accounts":accounts.into_values().collect::<Vec<_>>(),"services":services,
            "workspaces":[{"id":"daily","name":"Daily services","items":items}],"activeWorkspaceId":"daily",
            "layouts":{"daily":{"panes":[{"id":pane_id,"serviceId":services[0]["id"]}],"focusedPaneId":pane_id}},
            "preferences":{"network":{"blockAds":true}}});
        Self::checked(
            Profile {
                sessions: HashMap::new(),
                format: 1,
                starter_labels_updated: true,
                saved_logins: vec![],
                config,
                stores,
            },
            catalog,
        )
    }

    pub fn workspace_for_service(&self, service: String) -> Result<String> {
        let all = array(&self.profile.config, "workspaces")?;
        let active = &self.profile.config["activeWorkspaceId"];
        for ws in all
            .iter()
            .filter(|w| &w["id"] == active)
            .chain(all.iter().filter(|w| &w["id"] != active))
        {
            for item in array(ws, "items")? {
                if item_services(item)?.contains(&service.as_str()) {
                    return Ok(field(ws, "id")?.to_string());
                }
            }
        }
        Err(invalid("Service outside workspace"))
    }

    /// Google stores available to a link in this service's workspace, in rail order.
    pub fn form_accounts(&self, source: String) -> Result<Vec<BrowserConnection>> {
        self.link_accounts(source, |c| c.account_provider == "google")
    }

    pub fn teams_call_accounts(&self, source: String) -> Result<Vec<BrowserConnection>> {
        self.link_accounts(source, |c| c.catalog_id == "teams")
    }

    pub fn resolve_link(&self, link: String, now: i64, tomorrow: i64) -> Result<crate::LinkIntent> {
        crate::automation::resolve(&self.profile.config, &link, now, tomorrow)
    }
    pub fn merge_synced(&self, data: String) -> Result<Arc<Self>> {
        let local = &self.profile.config;
        let candidate = self.import_config(data)?;
        let cleaned = crate::workspace_edit::export(&candidate.profile.config, true)?;
        let mut config: Value =
            serde_json::from_str(&cleaned).map_err(|_| invalid("Invalid synced config"))?;
        if !array(local, "services")?.is_empty() && array(&config, "services")?.is_empty() {
            return Err(invalid("The synced file would empty this workspace"));
        }
        for (section, key) in [
            ("notifications", "firebase"),
            ("notifications", "dndUntil"),
            ("sync", "repoPath"),
            ("sync", "allowPublicRepo"),
            ("network", "proxy"),
            ("downloads", "folder"),
            ("behaviour", "launchAtLogin"),
            ("behaviour", "relaunchOnCrash"),
        ] {
            if let Some(value) = local["preferences"][section].get(key) {
                config["preferences"][section][key] = value.clone();
            }
        }
        for service in config["services"].as_array_mut().unwrap() {
            if let Some(js) = array(local, "services")?
                .iter()
                .find(|s| s["id"] == service["id"])
                .and_then(|s| s.get("customJs"))
            {
                service["customJs"] = js.clone();
            }
        }
        config["layouts"] = json!({});
        config["window"] = local["window"].clone();
        for ws in array(&config, "workspaces")?.clone() {
            let id = field(&ws, "id")?;
            let members = array(&ws, "items")?
                .iter()
                .map(item_services)
                .collect::<Result<Vec<_>>>()?
                .into_iter()
                .flatten()
                .collect::<HashSet<_>>();
            let mut layout = read_layout(&local["layouts"][id])?;
            layout
                .panes
                .retain(|p| members.contains(p.service_id.as_str()));
            layout.prune_tree();
            if !layout
                .panes
                .iter()
                .any(|p| Some(&p.id) == layout.focused_pane_id.as_ref())
            {
                layout.focused_pane_id = layout.panes.first().map(|p| p.id.clone());
            }
            config["layouts"][id] = json!(layout);
        }
        if array(&config, "workspaces")?
            .iter()
            .any(|w| w["id"] == local["activeWorkspaceId"])
        {
            config["activeWorkspaceId"] = local["activeWorkspaceId"].clone();
        }
        if local["preferences"]["notifications"]["dndUntil"].is_i64() {
            config["preferences"]["notifications"]["dnd"] =
                local["preferences"]["notifications"]["dnd"].clone();
        }
        let mut profile = self.import_config(config.to_string())?.profile.clone();
        profile.sessions = self.profile.sessions.clone();
        Self::checked(profile, self.catalog.clone())
    }
    pub fn export_config(&self, portable: bool) -> Result<String> {
        crate::workspace_edit::export(&self.profile.config, portable)
    }
    pub fn preference(&self, section: String, key: String) -> String {
        self.profile.config["preferences"][section][key].to_string()
    }
    pub fn encoded(&self) -> String {
        serde_json::to_string(&self.profile).expect("JSON profile")
    }

    pub fn notification_decision(
        &self,
        service: String,
        now_ms: i64,
        visible: bool,
    ) -> Result<NotificationDecision> {
        self.notification_policy(service, now_ms, -1, visible)
    }

    pub fn notification_policy(
        &self,
        service: String,
        now_ms: i64,
        local_minute: i32,
        visible: bool,
    ) -> Result<NotificationDecision> {
        let c = &self.profile.config;
        let svc = array(c, "services")?
            .iter()
            .find(|s| s["id"] == service)
            .ok_or_else(|| invalid("Unknown notification connection"))?;
        let prefs = &c["preferences"]["notifications"];
        let mut level = svc["notificationLevel"].as_str().unwrap_or("all");
        if level == "muted" && svc["mutedUntil"].as_i64().is_some_and(|end| now_ms >= end) {
            level = svc["mutedFrom"].as_str().unwrap_or("all");
        }
        let count = !visible
            && prefs["enabled"] != false
            && svc["notifications"] != false
            && level != "muted";
        let dnd = prefs["dnd"] == true && prefs["dndUntil"].as_i64().is_none_or(|end| now_ms < end);
        let start = prefs["quietStart"].as_i64().unwrap_or(0);
        let end = prefs["quietEnd"].as_i64().unwrap_or(0);
        let minute = i64::from(local_minute);
        let scheduled = prefs["scheduledDnd"] == true
            && (0..1440).contains(&minute)
            && (if start <= end {
                (start..end).contains(&minute)
            } else {
                minute >= start || minute < end
            });
        Ok(NotificationDecision {
            count,
            banner: count && !scheduled && !dnd && level != "badge",
        })
    }

    pub fn snapshot(&self) -> Result<WorkspaceSnapshot> {
        let c = &self.profile.config;
        let active = field(c, "activeWorkspaceId")?;
        let workspaces = array(c, "workspaces")?;
        let ws = workspaces
            .iter()
            .find(|v| v["id"] == active)
            .ok_or_else(|| invalid("Unknown workspace"))?;
        let connections = array(c, "services")?
            .iter()
            .map(|v| self.connection(v))
            .collect::<Result<_>>()?;
        let names = workspaces
            .iter()
            .map(|v| {
                Ok(WorkspaceName {
                    id: field(v, "id")?.into(),
                    name: field(v, "name")?.into(),
                    services: array(v, "items")?
                        .iter()
                        .map(item_services)
                        .collect::<Result<Vec<_>>>()?
                        .into_iter()
                        .flatten()
                        .map(str::to_owned)
                        .collect(),
                })
            })
            .collect::<Result<_>>()?;
        let rail = array(ws, "items")?
            .iter()
            .map(|v| {
                Ok(RailGroup {
                    id: field(v, "id")?.into(),
                    name: v["name"].as_str().map(str::to_owned),
                    collapsed: v["collapsed"] == true,
                    services: item_services(v)?.into_iter().map(str::to_owned).collect(),
                })
            })
            .collect::<Result<Vec<_>>>()?;
        let layout = &c["layouts"][active];
        let panes: Vec<Pane> = layout["panes"]
            .as_array()
            .into_iter()
            .flatten()
            .map(|p| {
                Ok(Pane {
                    id: field(p, "id")?.into(),
                    service_id: field(p, "serviceId")?.into(),
                })
            })
            .collect::<Result<_>>()?;
        let focused = layout["focusedPaneId"]
            .as_str()
            .map(str::to_owned)
            .or_else(|| panes.first().map(|p| p.id.clone()));
        let ap = &c["preferences"]["appearance"];
        let weights = |key: &str| {
            layout[key]
                .as_array()
                .into_iter()
                .flatten()
                .filter_map(Value::as_f64)
                .collect()
        };
        let saved = read_layout(layout)?;
        let custom_split = saved.split_tree.is_some();
        let tree = saved.split_tree.or_else(|| {
            (!panes.is_empty()).then(|| {
                crate::split_tree::SplitTree::preset(
                    &panes,
                    saved.shape.as_deref() == Some("main-stack"),
                    &saved.weights,
                    &saved.row_weights,
                )
            })
        });
        Ok(WorkspaceSnapshot {
            workspaces: names,
            accounts: array(c, "accounts")?
                .iter()
                .map(|a| Ok(self.accounts[field(a, "id")?].clone()))
                .collect::<Result<_>>()?,
            active_id: active.into(),
            rail,
            connections,
            panes,
            focused,
            maximised: self
                .profile
                .sessions
                .get(active)
                .is_some_and(|s| s.maximised),
            can_restore_layout: self
                .profile
                .sessions
                .get(active)
                .is_some_and(LayoutSession::can_restore_layout),
            pane_headers: ap["paneHeaders"] == true,
            compact: ap["compactRail"] == true,
            dnd: c["preferences"]["notifications"]["dnd"] == true,
            dnd_until: c["preferences"]["notifications"]["dndUntil"].as_i64(),
            rail_position: ap["railPosition"].as_str().unwrap_or("left").into(),
            shape: layout["shape"].as_str().unwrap_or("columns").into(),
            weights: weights("weights"),
            row_weights: weights("rowWeights"),
            custom_split,
            split_tree_json: tree.map(|t| json!(t).to_string()),
        })
    }

    // The host commits the encoded candidate atomically before publishing the new snapshot.
    pub fn applying(&self, command: WorkspaceCommand) -> Result<Arc<Self>> {
        let mut profile = self.profile.clone();
        let saved = match &command {
            WorkspaceCommand::ForgetLogin { store_id } => {
                profile.take_login(store_id)?;
                return Self::checked(profile, self.catalog.clone());
            }
            WorkspaceCommand::AddService {
                account: AccountChoice::Saved { store_id },
                ..
            } => Some(profile.take_login(store_id)?),
            _ => None,
        };
        let c = &mut profile.config;
        let active = field(c, "activeWorkspaceId")?.to_string();
        let index = array(c, "workspaces")?
            .iter()
            .position(|ws| ws["id"] == active)
            .ok_or_else(|| invalid("Unknown workspace"))?;
        match command {
            WorkspaceCommand::Switch { workspace } => c["activeWorkspaceId"] = json!(workspace),
            WorkspaceCommand::AddService {
                catalog_id,
                name,
                url,
                account,
            } => {
                let entry = self.catalog.get(&catalog_id);
                let provider = entry.map_or("custom", |e| e.provider.as_str());
                let zoom = c["preferences"]["behaviour"]["defaultZoom"]
                    .as_f64()
                    .unwrap_or(1.0)
                    .clamp(0.25, 5.0);
                let mut service = json!({"id":uid(),"catalogId":catalog_id,"notifications":true,"hibernate":true,"zoom":zoom});
                if let Some(e) = entry {
                    service["name"] = if name.trim().is_empty() {
                        json!(e.name)
                    } else {
                        json!(name.trim())
                    };
                } else {
                    let address = url
                        .as_deref()
                        .and_then(|s| url::Url::parse(s).ok())
                        .filter(|u| {
                            matches!(u.scheme(), "http" | "https")
                                && u.host_str().is_some()
                                && u.username().is_empty()
                                && u.password().is_none()
                        })
                        .ok_or_else(|| invalid("Enter an HTTP or HTTPS website address"))?;
                    if name.trim().is_empty() {
                        return Err(invalid("Enter a connection name"));
                    }
                    service["url"] = json!(address.as_str());
                    service["allowedHosts"] = json!([address.host_str()]);
                    service["name"] = json!(name.trim());
                }
                service["accountId"] = match account {
                    AccountChoice::Share { id } => {
                        let compatible = entry.is_some()
                            && self
                                .accounts
                                .get(&id)
                                .is_some_and(|a| a.can_reuse && a.provider == provider);
                        if !compatible {
                            return Err(invalid("Choose an existing account for this provider"));
                        }
                        json!(id)
                    }
                    AccountChoice::Saved { .. } => {
                        let login = saved.ok_or_else(|| invalid("Choose a saved login"))?;
                        if entry.is_none() || login.provider != provider {
                            return Err(invalid("Choose a saved login for this provider"));
                        }
                        let id = if profile.stores.contains_key(&login.account_id) {
                            uid()
                        } else {
                            login.account_id
                        };
                        let mut record = json!({"id":id,"label":login.label,"provider":provider,
                            "partition":format!("persist:acct-{id}")});
                        if let Some(block) = login.block_ads {
                            record["blockAds"] = json!(block);
                        }
                        c["accounts"].as_array_mut().unwrap().push(record);
                        profile.stores.insert(id.clone(), login.store_id);
                        json!(id)
                    }
                    AccountChoice::Create { label } => {
                        let label = label.trim();
                        if label.is_empty() {
                            return Err(invalid("Enter an account name"));
                        }
                        let id = uid();
                        c["accounts"]
                            .as_array_mut()
                            .unwrap()
                            .push(json!({"id":id,"label":label,
                            "provider":provider,"partition":format!("persist:acct-{id}")}));
                        profile.stores.insert(id.clone(), uid());
                        json!(id)
                    }
                };
                c["workspaces"][index]["items"]
                    .as_array_mut()
                    .unwrap()
                    .push(json!({"kind":"service","id":service["id"]}));
                let mut layout = read_layout(&c["layouts"][&active])?;
                layout.select(field(&service, "id")?.to_string());
                c["layouts"][&active] = json!(layout);
                c["services"].as_array_mut().unwrap().push(service);
            }
            WorkspaceCommand::ForgetLogin { .. } => unreachable!(),
            WorkspaceCommand::Edit { change } => {
                let removing = matches!(change, crate::WorkspaceEdit::RemoveService { .. });
                crate::workspace_edit::edit(c, index, change)?;
                if removing {
                    let remaining = ids(array(c, "accounts")?)?;
                    if let Some(old) = array(&self.profile.config, "accounts")?
                        .iter()
                        .find(|a| !remaining.contains(a["id"].as_str().unwrap_or_default()))
                    {
                        profile.stores.remove(field(old, "id")?);
                        self.retain_login(&mut profile, old)?;
                    }
                }
            }
            WorkspaceCommand::Arrange { action } => {
                let members = array(&c["workspaces"][index], "items")?
                    .iter()
                    .map(item_services)
                    .collect::<Result<Vec<_>>>()?
                    .into_iter()
                    .flatten()
                    .map(str::to_owned)
                    .collect::<Vec<_>>();
                let mut layout = read_layout(&c["layouts"][&active])?;
                let session = profile.sessions.entry(active.clone()).or_default();
                layout.apply(action, session, &members)?;
                c["layouts"][&active] = json!(layout);
            }
            WorkspaceCommand::Select { service } => {
                let mut layout = read_layout(&c["layouts"][&active])?;
                layout.select(service);
                c["layouts"][&active] = json!(layout);
            }
            WorkspaceCommand::SetZoom { service, zoom } => {
                if !zoom.is_finite() || !(0.25..=5.0).contains(&zoom) {
                    return Err(invalid("Invalid zoom"));
                }
                find_mut(c, "services", &service)?["zoom"] = json!(zoom);
            }
            WorkspaceCommand::ToggleFolder { folder } => {
                let items = c["workspaces"][index]["items"]
                    .as_array_mut()
                    .ok_or_else(|| invalid("Invalid rail"))?;
                let item = items
                    .iter_mut()
                    .find(|i| i["kind"] == "folder" && i["id"] == folder)
                    .ok_or_else(|| invalid("Unknown folder"))?;
                item["collapsed"] = json!(item["collapsed"] != true);
            }
            WorkspaceCommand::SetBlocking { account, enabled } => {
                let a = find_mut(c, "accounts", &account)?;
                a["blockAds"] = json!(enabled);
            }
            WorkspaceCommand::SetMute { service, muted } => {
                find_mut(c, "services", &service)?["playbackMuted"] = json!(muted)
            }
            WorkspaceCommand::Duplicate {
                service,
                reuse_account,
            } => {
                let mut svc = find_mut(c, "services", &service)?.clone();
                if !reuse_account {
                    let mut a = find_mut(c, "accounts", field(&svc, "accountId")?)?.clone();
                    let id = uid();
                    a["id"] = json!(id);
                    a["partition"] = json!(format!("persist:acct-{id}"));
                    a["label"] = json!(format!("{} (copy)", field(&a, "label")?));
                    profile.stores.insert(id.clone(), uid());
                    c["accounts"].as_array_mut().unwrap().push(a);
                    svc["accountId"] = json!(id);
                }
                let id = uid();
                svc["id"] = json!(id);
                svc["name"] = json!(format!("{} (copy)", field(&svc, "name")?));
                c["services"].as_array_mut().unwrap().push(svc);
                let items = c["workspaces"][index]["items"].as_array_mut().unwrap();
                if let Some(i) = items
                    .iter()
                    .position(|v| v["kind"] == "service" && v["id"] == service)
                {
                    items.insert(i + 1, json!({"kind":"service","id":id}));
                } else {
                    let members = items
                        .iter_mut()
                        .filter_map(|v| v["serviceIds"].as_array_mut())
                        .find(|v| v.contains(&json!(service)))
                        .ok_or_else(|| invalid("Service outside workspace"))?;
                    let i = members.iter().position(|v| v == &service).unwrap();
                    members.insert(i + 1, json!(id));
                }
            }
        }
        Self::checked(profile, self.catalog.clone())
    }

    pub fn import_config(&self, config_json: String) -> Result<Arc<Self>> {
        let mut config: Value = serde_json::from_str(&config_json)
            .map_err(|_| invalid("Invalid workspace configuration"))?;
        if !config.is_object()
            || !config
                .get("services")
                .and_then(Value::as_array)
                .is_some_and(|v| v.iter().all(Value::is_object))
            || config.get("workspaces").is_some_and(|v| {
                !v.is_null() && !v.as_array().is_some_and(|a| a.iter().all(Value::is_object))
            })
        {
            return Err(invalid("Invalid workspace configuration structure"));
        }
        let version = config
            .get("version")
            .map_or(Some(1), Value::as_u64)
            .ok_or_else(|| invalid("Invalid workspace version"))?;
        if !(1..=5).contains(&version) {
            return Err(invalid("Unsupported workspace version"));
        }
        let services = config["services"]
            .as_array_mut()
            .ok_or_else(|| invalid("Missing services"))?;
        if version < 5 {
            for service in services.iter_mut() {
                if self.catalog.contains_key(field(service, "catalogId")?) {
                    service.as_object_mut().unwrap().remove("url");
                }
            }
        }
        if version == 1 {
            let mut groups: BTreeMap<String, Value> = BTreeMap::new();
            for svc in services {
                let catalog_id = field(svc, "catalogId")?;
                let group = svc["sessionGroup"].as_str().unwrap_or(catalog_id);
                let partition = format!("persist:grp-{group}");
                let account = groups.entry(partition.clone()).or_insert_with(|| {
                    let id = self.profile.config["accounts"].as_array().into_iter().flatten()
                        .find(|a| a["partition"] == partition).and_then(|a| a["id"].as_str()).map(str::to_owned).unwrap_or_else(uid);
                    json!({"id":id,"provider":self.catalog.get(catalog_id).map_or("custom", |c| &c.provider),"partition":partition,"label":group})
                });
                svc["accountId"] = account["id"].clone();
            }
            config["accounts"] = json!(groups.into_values().collect::<Vec<_>>());
        }
        // Import a portable allowlist. Push registration secrets and local runtime state stay in the source.
        let mut clean = json!({"version":5, "services":config["services"], "accounts":config["accounts"],
            "preferences":config["preferences"], "workspaces":config["workspaces"],"layouts":config["layouts"],
            "activeWorkspaceId":config["activeWorkspaceId"],"window":config["window"]});
        if let Some(appearance) = clean
            .get_mut("preferences")
            .and_then(|p| p.get_mut("appearance"))
            .and_then(Value::as_object_mut)
        {
            appearance.remove("aiPanelWidth");
        }
        if let Some(bindings) = clean
            .get_mut("preferences")
            .and_then(|p| p.get_mut("keyboard"))
            .and_then(|p| p.get_mut("bindings"))
            .and_then(Value::as_object_mut)
        {
            bindings.remove("ai-search");
        }
        if clean["layouts"].is_null() {
            clean["layouts"] = json!({});
        }
        if !clean["layouts"].is_object() {
            return Err(invalid("Invalid workspace layouts"));
        }
        if clean["workspaces"].is_null() || clean["workspaces"] == json!([]) {
            let ids: Vec<_> = array(&clean, "services")?
                .iter()
                .map(|v| v["id"].clone())
                .collect();
            clean["workspaces"] = json!([{"id":"default","name":"Workspace","serviceIds":ids}]);
        }
        for ws in clean["workspaces"]
            .as_array_mut()
            .ok_or_else(|| invalid("Invalid workspaces"))?
        {
            if ws["items"].is_null() {
                let empty = Vec::new();
                let ids = if ws.get("serviceIds").is_none() {
                    &empty
                } else {
                    array(ws, "serviceIds")?
                };
                ws["items"] = json!(ids
                    .iter()
                    .map(|id| json!({"kind":"service","id":id}))
                    .collect::<Vec<_>>());
            }
        }
        if clean["activeWorkspaceId"].is_null() {
            clean["activeWorkspaceId"] = clean["workspaces"][0]["id"].clone();
        }
        let mut next = Profile {
            sessions: HashMap::new(),
            format: 1,
            starter_labels_updated: true,
            saved_logins: vec![],
            config: clean,
            stores: BTreeMap::new(),
        };
        self.import_logins(&mut next)?;
        Self::checked(next, self.catalog.clone())
    }
}

pub(crate) fn find_mut<'a>(c: &'a mut Value, key: &str, id: &str) -> Result<&'a mut Value> {
    c[key]
        .as_array_mut()
        .and_then(|items| items.iter_mut().find(|v| v["id"] == id))
        .ok_or_else(|| invalid("Unknown identity"))
}

pub(crate) fn read_layout(value: &Value) -> Result<Layout> {
    if value.is_null() {
        Ok(Layout::default())
    } else {
        serde_json::from_value(value.clone()).map_err(|_| invalid("Invalid pane layout"))
    }
}
