//! Native editing preserves the Electron rail order and account identifiers in the stored configuration.
use crate::workspace::{array, find_mut, invalid, item_services, Result};
use serde_json::{json, Value};
use uuid::Uuid;

#[derive(uniffi::Enum)]
pub enum RailDestination {
    Before { anchor: String },
    After { anchor: String },
    Into { folder: String },
    End,
}

#[derive(uniffi::Enum)]
pub enum WorkspaceEdit {
    NewWorkspace {
        name: String,
    },
    DeleteWorkspace {
        id: String,
    },
    MoveWorkspace {
        id: String,
        delta: i32,
    },
    MoveService {
        service: String,
        workspace: String,
    },
    RemoveService {
        service: String,
    },
    MoveItem {
        item: String,
        workspace: String,
        destination: RailDestination,
    },
    ServiceSettings {
        service: String,
        css: String,
        js: String,
        extra_hosts: Vec<String>,
        shortcuts: Option<Vec<String>>,
        hibernate: bool,
        notifications: bool,
        allow_media: bool,
    },
    RenameWorkspace {
        id: String,
        name: String,
    },
    NewFolder {
        name: String,
    },
    RenameFolder {
        id: String,
        name: String,
    },
    Ungroup {
        id: String,
    },
    FileService {
        service: String,
        folder: Option<String>,
    },
    RenameService {
        id: String,
        name: String,
    },
    RenameAccount {
        id: String,
        name: String,
    },
    KeepRunning {
        service: String,
        enabled: bool,
    },
    ResetPreferences {
        section: Option<String>,
    },
    Rebind {
        action: String,
        chord: String,
        previous: Option<String>,
    },
    SetQuiet {
        enabled: bool,
        until_ms: Option<i64>,
    },
    SetNotifications {
        service: String,
        level: String,
        until_ms: Option<i64>,
    },
    SetPreference {
        section: String,
        key: String,
        value_json: String,
    },
}
fn label(value: String) -> Result<Value> {
    let s = value.trim();
    if s.is_empty() || s.chars().count() > 200 {
        return Err(invalid("Enter a name of 1–200 characters"));
    }
    Ok(json!(s))
}
fn remove_from_workspaces(c: &mut Value, service: &str, keep: Option<&str>) -> Result<()> {
    let mut affected = Vec::new();
    for workspace in c["workspaces"].as_array_mut().unwrap() {
        let id = workspace["id"].as_str().unwrap().to_owned();
        if Some(id.as_str()) == keep {
            continue;
        }
        let items = workspace["items"].as_array_mut().unwrap();
        items.retain(|v| !(v["kind"] == "service" && v["id"] == service));
        for item in items.iter_mut() {
            if let Some(children) = item["serviceIds"].as_array_mut() {
                children.retain(|v| v != service);
            }
        }
        affected.push(id);
    }
    for id in affected {
        if c["layouts"][&id].is_null() {
            continue;
        }
        let mut layout = crate::workspace::read_layout(&c["layouts"][&id])?;
        let old = layout.panes.len();
        layout.panes.retain(|p| p.service_id != service);
        if old != layout.panes.len() {
            if !layout
                .panes
                .iter()
                .any(|p| Some(&p.id) == layout.focused_pane_id.as_ref())
            {
                layout.focused_pane_id = layout.panes.first().map(|p| p.id.clone());
            }
            layout.prune_tree();
            layout.weights.clear();
            layout.row_weights.clear();
            c["layouts"][&id] = json!(layout);
        }
    }
    Ok(())
}
// Resolve the anchor after removing the source. Both directions use the same insertion rule.
fn item_position(items: &[Value], id: &str) -> Result<(usize, Option<usize>)> {
    for (index, item) in items.iter().enumerate() {
        if item["id"] == id {
            return Ok((index, None));
        }
        if let Some(child) = item["serviceIds"]
            .as_array()
            .and_then(|a| a.iter().position(|v| v == id))
        {
            return Ok((index, Some(child)));
        }
    }
    Err(invalid("Unknown rail item"))
}

fn move_item(items: &mut Vec<Value>, id: &str, destination: RailDestination) -> Result<()> {
    let (from, child) = item_position(items, id)?;
    if matches!(&destination,RailDestination::Before{anchor}|RailDestination::After{anchor} if anchor == id)
    {
        return Ok(());
    }
    let value = if let Some(i) = child {
        items[from]["serviceIds"].as_array_mut().unwrap().remove(i);
        json!({"kind":"service","id":id})
    } else {
        items.remove(from)
    };
    let after = matches!(destination, RailDestination::After { .. });
    let (parent, index) = match destination {
        RailDestination::End => (None, items.len()),
        RailDestination::Into { folder } => {
            let (i, child) = item_position(items, &folder)?;
            if child.is_some() || items[i]["kind"] != "folder" {
                return Err(invalid("Choose a folder"));
            }
            (Some(i), array(&items[i], "serviceIds")?.len())
        }
        RailDestination::Before { anchor } | RailDestination::After { anchor } => {
            let (i, child) = item_position(items, &anchor)?;
            match child {
                Some(j) => (Some(i), j + usize::from(after)),
                None => (None, i + usize::from(after)),
            }
        }
    };
    if let Some(i) = parent {
        if value["kind"] == "folder" {
            return Err(invalid("Folders cannot be nested"));
        }
        items[i]["serviceIds"]
            .as_array_mut()
            .unwrap()
            .insert(index, json!(id));
    } else {
        items.insert(index, value);
    }
    Ok(())
}
pub(crate) fn edit(c: &mut Value, ws: usize, command: WorkspaceEdit) -> Result<()> {
    match command {
        WorkspaceEdit::NewWorkspace { name } => {
            let id = Uuid::new_v4().to_string();
            c["workspaces"]
                .as_array_mut()
                .unwrap()
                .push(json!({"id":id,"name":label(name)?,"items":[]}));
            c["activeWorkspaceId"] = json!(id);
        }
        WorkspaceEdit::RenameWorkspace { id, name } => {
            find_mut(c, "workspaces", &id)?["name"] = label(name)?
        }
        WorkspaceEdit::DeleteWorkspace { id } => {
            let list = c["workspaces"].as_array_mut().unwrap();
            if list.len() < 2 {
                return Err(invalid("Keep at least one workspace"));
            }
            let index = list
                .iter()
                .position(|w| w["id"] == id)
                .ok_or_else(|| invalid("Unknown workspace"))?;
            let removed = list.remove(index);
            let mut members = std::collections::HashSet::new();
            for w in list.iter() {
                for item in array(w, "items")? {
                    members.extend(item_services(item)?.into_iter().map(str::to_owned));
                }
            }
            let first = list.first_mut().unwrap();
            let fallback = first["id"].clone();
            for item in array(&removed, "items")? {
                for child in item_services(item)? {
                    if members.insert(child.to_owned()) {
                        first["items"]
                            .as_array_mut()
                            .unwrap()
                            .push(json!({"kind":"service","id":child}));
                    }
                }
            }
            c["layouts"].as_object_mut().unwrap().remove(&id);
            if c["activeWorkspaceId"] == id {
                c["activeWorkspaceId"] = fallback;
            }
        }
        WorkspaceEdit::MoveWorkspace { id, delta } => {
            let list = c["workspaces"].as_array_mut().unwrap();
            let i = list
                .iter()
                .position(|w| w["id"] == id)
                .ok_or_else(|| invalid("Unknown workspace"))?;
            let target = (i as i64 + i64::from(delta)).clamp(0, list.len() as i64 - 1) as usize;
            let item = list.remove(i);
            list.insert(target, item);
        }
        WorkspaceEdit::RemoveService { service } => {
            let account = find_mut(c, "services", &service)?["accountId"].clone();
            c["services"]
                .as_array_mut()
                .unwrap()
                .retain(|s| s["id"] != service);
            remove_from_workspaces(c, &service, None)?;
            if !array(c, "services")?
                .iter()
                .any(|s| s["accountId"] == account)
            {
                c["accounts"]
                    .as_array_mut()
                    .unwrap()
                    .retain(|a| a["id"] != account);
            }
        }
        WorkspaceEdit::MoveService { service, workspace } => {
            find_mut(c, "services", &service)?;
            let target = find_mut(c, "workspaces", &workspace)?;
            if !array(target, "items")?
                .iter()
                .any(|i| item_services(i).is_ok_and(|ids| ids.contains(&service.as_str())))
            {
                target["items"]
                    .as_array_mut()
                    .unwrap()
                    .push(json!({"kind":"service","id":service}));
            }
            remove_from_workspaces(c, &service, Some(&workspace))?;
        }
        WorkspaceEdit::MoveItem {
            workspace,
            item,
            destination,
        } => {
            if c["workspaces"][ws]["id"] != workspace {
                return Err(invalid("The source workspace changed"));
            }
            move_item(
                c["workspaces"][ws]["items"].as_array_mut().unwrap(),
                &item,
                destination,
            )?;
        }
        WorkspaceEdit::ServiceSettings {
            service,
            css,
            js,
            extra_hosts,
            shortcuts,
            hibernate,
            notifications,
            allow_media,
        } => {
            if css.len() > 512 * 1024
                || js.len() > 512 * 1024
                || extra_hosts.len() > 64
                || extra_hosts.iter().any(|s| {
                    s.is_empty()
                        || s.len() > 253
                        || s.split('.').any(|part| {
                            part.is_empty()
                                || !part.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-')
                        })
                })
                || shortcuts
                    .as_ref()
                    .is_some_and(|s| s.len() > 128 || s.iter().any(|k| k.len() > 100))
            {
                return Err(invalid("Invalid service settings"));
            }
            let row = find_mut(c, "services", &service)?;
            for (key, value) in [
                ("customCss", json!(css)),
                ("customJs", json!(js)),
                ("extraAllowedHosts", json!(extra_hosts)),
                ("hibernate", json!(hibernate)),
                ("notifications", json!(notifications)),
                ("allowMedia", json!(allow_media)),
            ] {
                row[key] = value;
            }
            if let Some(keys) = shortcuts {
                row["keyboardPassthrough"] = json!(keys);
            } else {
                row.as_object_mut().unwrap().remove("keyboardPassthrough");
            }
        }
        WorkspaceEdit::NewFolder { name } => {
            c["workspaces"][ws]["items"].as_array_mut().unwrap().push(json!({"kind":"folder","id":Uuid::new_v4().to_string(),"name":label(name)?,"serviceIds":[],"collapsed":false}));
        }
        WorkspaceEdit::RenameFolder { id, name } => {
            let item = find_mut(&mut c["workspaces"][ws], "items", &id)?;
            if item["kind"] != "folder" {
                return Err(invalid("Unknown folder"));
            }
            item["name"] = label(name)?;
        }
        WorkspaceEdit::Ungroup { id } => {
            let items = c["workspaces"][ws]["items"].as_array_mut().unwrap();
            let idx = items
                .iter()
                .position(|v| v["kind"] == "folder" && v["id"] == id)
                .ok_or_else(|| invalid("Unknown folder"))?;
            let children = array(&items[idx], "serviceIds")?
                .iter()
                .map(|id| json!({"id":id,"kind":"service"}))
                .collect::<Vec<_>>();
            items.splice(idx..=idx, children);
        }
        WorkspaceEdit::FileService { service, folder } => {
            let items = c["workspaces"][ws]["items"].as_array_mut().unwrap();
            if !items
                .iter()
                .any(|i| item_services(i).is_ok_and(|m| m.contains(&service.as_str())))
            {
                return Err(invalid("Unknown connection"));
            }
            items.retain(|i| !(i["kind"] == "service" && i["id"] == service));
            for item in items.iter_mut().filter(|i| i["kind"] == "folder") {
                item["serviceIds"]
                    .as_array_mut()
                    .unwrap()
                    .retain(|v| v != &service);
            }
            if let Some(id) = folder {
                let target = items
                    .iter_mut()
                    .find(|v| v["kind"] == "folder" && v["id"] == id)
                    .ok_or_else(|| invalid("Unknown folder"))?;
                target["serviceIds"]
                    .as_array_mut()
                    .unwrap()
                    .push(json!(service));
            } else {
                items.push(json!({"kind":"service","id":service}));
            }
        }
        WorkspaceEdit::RenameService { id, name } => {
            find_mut(c, "services", &id)?["name"] = label(name)?
        }
        WorkspaceEdit::RenameAccount { id, name } => {
            find_mut(c, "accounts", &id)?["label"] = label(name)?
        }
        WorkspaceEdit::KeepRunning { service, enabled } => {
            find_mut(c, "services", &service)?["keepRunning"] = json!(enabled)
        }
        WorkspaceEdit::ResetPreferences { section } => {
            if let Some(section) = section {
                if let Some(p) = c["preferences"].as_object_mut() {
                    p.remove(&section);
                }
            } else {
                c["preferences"] = json!({});
            }
        }
        WorkspaceEdit::Rebind {
            action,
            chord,
            previous,
        } => {
            if action.is_empty() || action.len() > 80 || chord.len() > 80 {
                return Err(invalid("Invalid shortcut"));
            }
            let bindings = &mut c["preferences"]["keyboard"]["bindings"];
            if bindings.is_null() {
                *bindings = json!({});
            }
            let values = bindings
                .as_object_mut()
                .ok_or_else(|| invalid("Invalid shortcut configuration"))?;
            if let Some(id) = previous {
                values.insert(id, json!(""));
            }
            values.insert(action, json!(chord));
        }
        WorkspaceEdit::SetQuiet { enabled, until_ms } => {
            c["preferences"]["notifications"]["dnd"] = json!(enabled);
            c["preferences"]["notifications"]["dndUntil"] = json!(until_ms.filter(|_| enabled));
        }
        WorkspaceEdit::SetNotifications {
            service,
            level,
            until_ms,
        } => {
            if !["all", "badge", "muted"].contains(&level.as_str()) {
                return Err(invalid("Unknown notification level"));
            }
            let s = find_mut(c, "services", &service)?;
            if level == "muted" && s["notificationLevel"] != "muted" {
                s["mutedFrom"] = s["notificationLevel"].clone();
            }
            s["notificationLevel"] = json!(level);
            s["mutedUntil"] = json!(until_ms.filter(|_| level == "muted"));
        }
        WorkspaceEdit::SetPreference {
            section,
            key,
            value_json,
        } => {
            let v: Value =
                serde_json::from_str(&value_json).map_err(|_| invalid("Invalid preference"))?;
            let valid = match (section.as_str(), key.as_str()) {
                ("appearance", "railPosition") => v
                    .as_str()
                    .is_some_and(|s| ["top", "bottom", "left", "right"].contains(&s)),
                ("behaviour", "globalShortcut" | "mailtoServiceId") => v.is_string(),
                ("behaviour", "launchAtLogin" | "relaunchOnCrash") => v.is_boolean(),
                ("network", "proxy") => {
                    let mode = v["mode"].as_str().unwrap_or("");
                    matches!(mode, "system" | "none")
                        || matches!(mode, "http" | "socks4" | "socks5")
                            && v["host"].as_str().is_some_and(|s| {
                                !s.is_empty()
                                    && s.chars()
                                        .all(|c| c.is_ascii_alphanumeric() || ".-:[]".contains(c))
                            })
                            && v["port"].as_u64().is_some_and(|n| (1..=65535).contains(&n))
                }
                ("notifications", "quietStart" | "quietEnd") => {
                    v.as_u64().is_some_and(|n| n < 1440)
                }
                ("notifications", "firebase") => v.as_object().is_some_and(|map| {
                    map.len() == 4
                        && ["projectId", "appId", "apiKey", "messagingSenderId"]
                            .iter()
                            .all(|k| {
                                map.get(*k).and_then(Value::as_str).is_some_and(|s| {
                                    s.len() <= 256 && !s.chars().any(char::is_whitespace)
                                })
                            })
                }),
                ("sync", "repoPath") => v.is_string(),
                ("sync", "allowPublicRepo") => v.is_boolean(),
                ("appearance", "railSize") => v.as_u64().is_some_and(|n| (56..=120).contains(&n)),
                ("appearance", "gutter") => v.as_u64().is_some_and(|n| n <= 20),
                ("appearance", "density") => matches!(v.as_str(), Some("compact" | "comfortable")),
                ("behaviour", "defaultZoom") => {
                    v.as_f64().is_some_and(|n| (0.25..=5.0).contains(&n))
                }
                ("behaviour", "spellcheckLanguages") => v.as_array().is_some_and(|values| {
                    values.len() <= 32
                        && values.iter().all(|v| {
                            v.as_str().is_some_and(|s| {
                                !s.is_empty()
                                    && s.len() <= 40
                                    && s.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-')
                            })
                        })
                }),
                ("downloads", "folder") => {
                    v.is_null()
                        || v.as_str()
                            .is_some_and(|p| p.starts_with('/') && !p.contains('\0'))
                }
                ("downloads", "askWhereToSave" | "notify" | "openOnComplete") => v.is_boolean(),
                ("appearance", "theme") => v
                    .as_str()
                    .is_some_and(|s| ["light", "dark", "system"].contains(&s)),
                ("appearance", "compactRail" | "paneHeaders" | "showLabels" | "showTrayIcon")
                | ("behaviour", "keepAllRunning" | "routeLinks" | "closeToTray" | "confirmQuit")
                | ("network", "blockAds")
                | ("notifications", "enabled" | "sound" | "scheduledDnd" | "push") => {
                    v.is_boolean()
                }
                ("behaviour", "maxCachedServices") => v.as_u64().is_some_and(|n| n <= 100),
                ("behaviour", "hibernateAfterMinutes") => v.as_u64().is_some_and(|n| n <= 1440),
                _ => false,
            };
            if !valid {
                return Err(invalid("Unsupported preference or value"));
            }
            c["preferences"][section][key] = v;
        }
    }
    Ok(())
}

pub(crate) fn export(config: &Value, portable: bool) -> Result<String> {
    let mut result = json!({});
    for key in [
        "version",
        "accounts",
        "services",
        "workspaces",
        "activeWorkspaceId",
        "preferences",
    ] {
        result[key] = config[key].clone();
    }
    if !portable {
        let mut layouts = json!({});
        for ws in array(config, "workspaces")? {
            if let Some(id) = ws["id"].as_str() {
                if !config["layouts"][id].is_null() {
                    layouts[id] = json!(crate::workspace::read_layout(&config["layouts"][id])?);
                }
            }
        }
        result["layouts"] = layouts;
    }
    for ws in result["workspaces"].as_array_mut().unwrap() {
        ws.as_object_mut()
            .unwrap()
            .retain(|key, _| matches!(key.as_str(), "id" | "name" | "items"));
        for item in ws["items"].as_array_mut().unwrap() {
            item.as_object_mut().unwrap().retain(|key, _| {
                matches!(
                    key.as_str(),
                    "id" | "name" | "kind" | "collapsed" | "serviceIds"
                )
            });
        }
    }
    let prefs = &config["preferences"];
    let mut clean = json!({});
    for (section, keys) in [
        (
            "appearance",
            &[
                "railPosition",
                "railSize",
                "compactRail",
                "theme",
                "density",
                "gutter",
                "showLabels",
                "showTrayIcon",
                "paneHeaders",
            ][..],
        ),
        (
            "behaviour",
            &[
                "globalShortcut",
                "hibernateAfterMinutes",
                "maxCachedServices",
                "closeToTray",
                "keepAllRunning",
                "routeLinks",
                "mailtoServiceId",
                "confirmQuit",
                "defaultZoom",
                "spellcheckLanguages",
            ],
        ),
        (
            "notifications",
            &[
                "enabled",
                "sound",
                "dnd",
                "push",
                "scheduledDnd",
                "quietStart",
                "quietEnd",
            ],
        ),
        ("network", &["blockAds"]),
        ("downloads", &["askWhereToSave", "openOnComplete", "notify"]),
    ] {
        for key in keys {
            if let Some(value) = prefs[section].get(*key) {
                if value.is_string()
                    || value.is_number()
                    || value.is_boolean()
                    || value.is_null()
                    || *key == "spellcheckLanguages"
                        && value
                            .as_array()
                            .is_some_and(|a| a.iter().all(Value::is_string))
                {
                    clean[section][*key] = value.clone();
                }
            }
        }
    }
    if let Some(bindings) = prefs["keyboard"]["bindings"].as_object() {
        clean["keyboard"]["bindings"] = json!(bindings
            .iter()
            .filter(|(k, v)| *k != "ai-search" && v.is_string())
            .collect::<std::collections::BTreeMap<_, _>>());
    }
    // Timed quiet mode is local. Exporting its boolean without its deadline
    // would turn a temporary pause into permanent Do Not Disturb on another Mac.
    if prefs["notifications"]["dndUntil"].is_i64() {
        clean["notifications"]["dnd"] = json!(false);
    }
    result["preferences"] = clean;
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
        if let Some(p) = result
            .get_mut("preferences")
            .and_then(|p| p.get_mut(section))
            .and_then(Value::as_object_mut)
        {
            p.remove(key);
        }
    }
    for account in result["accounts"].as_array_mut().unwrap() {
        account.as_object_mut().unwrap().retain(|k, _| {
            ["id", "label", "provider", "partition", "blockAds"].contains(&k.as_str())
        });
    }
    for service in result["services"].as_array_mut().unwrap() {
        service.as_object_mut().unwrap().remove("customJs");
        service.as_object_mut().unwrap().retain(|k, _| {
            [
                "id",
                "catalogId",
                "accountId",
                "name",
                "url",
                "notifications",
                "hibernate",
                "playbackMuted",
                "keepRunning",
                "zoom",
                "userAgent",
                "cookieTtlDays",
                "allowedHosts",
                "extraAllowedHosts",
                "color",
                "customCss",
                "customJs",
                "notificationLevel",
                "mutedUntil",
                "mutedFrom",
                "allowMedia",
                "keyboardPassthrough",
                "unreadSelector",
                "unreadEndpoint",
            ]
            .contains(&k.as_str())
        });
    }
    serde_json::to_string_pretty(&result).map_err(|_| invalid("Cannot export workspace"))
}
