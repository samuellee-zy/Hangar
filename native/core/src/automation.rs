//! External navigation has a closed verb list. It cannot dispatch general workspace commands.
use crate::workspace::{array, field, invalid, item_services, Result};
use serde_json::Value;
use url::Url;

#[derive(uniffi::Enum)]
pub enum LinkIntent {
    Show,
    Open { service: String, new_pane: bool },
    Switch { workspace: String },
    Quiet { enabled: bool, until: Option<i64> },
    Mute { service: String, until: Option<i64> },
    Unmute { service: String },
    Read { service: Option<String> },
}

pub(crate) fn resolve(c: &Value, link: &str, now: i64, tomorrow: i64) -> Result<LinkIntent> {
    if link.len() > 2048 {
        return Err(invalid("Link too long"));
    }
    let url = Url::parse(link).map_err(|_| invalid("Invalid link"))?;
    if url.scheme() != "hangar" {
        return Err(invalid("Unsupported scheme"));
    }
    let combined = format!("{}{}", url.host_str().unwrap_or(""), url.path());
    let mut segments = combined.split('/').filter(|s| !s.is_empty());
    let verb = segments.next().unwrap_or("show").to_ascii_lowercase();
    // Form decoding is only used after escaping '+' and '&' in the path.
    let encoded = format!(
        "name={}",
        segments
            .collect::<Vec<_>>()
            .join("/")
            .replace('+', "%2B")
            .replace('&', "%26")
    );
    let target = url::form_urlencoded::parse(encoded.as_bytes())
        .next()
        .map(|(_, v)| v.trim().to_string())
        .unwrap_or_default();
    let option = |key: &str| {
        url.query_pairs()
            .find(|(k, _)| k == key)
            .map(|(_, v)| v.trim().to_string())
    };
    let duration = || -> Result<Option<i64>> {
        match option("for").as_deref() {
            None | Some("") => Ok(None),
            Some(s) if s.eq_ignore_ascii_case("tomorrow") => Ok(Some(tomorrow)),
            Some(v) => v
                .parse::<i64>()
                .ok()
                .filter(|n| (1..=10080).contains(n))
                .and_then(|n| now.checked_add(n * 60_000))
                .map(Some)
                .ok_or_else(|| invalid("Invalid quiet duration")),
        }
    };
    let service = || -> Result<String> {
        let mut spaces = array(c, "workspaces")?.iter().collect::<Vec<_>>();
        spaces.sort_by_key(|s| s["id"] != c["activeWorkspaceId"]);
        let all = array(c, "services")?;
        let mut ordered = vec![];
        for ws in spaces {
            for item in array(ws, "items")? {
                for id in item_services(item)? {
                    if let Some(s) = all.iter().find(|s| s["id"] == id) {
                        ordered.push(s);
                    }
                }
            }
        }
        for key in ["id", "name", "catalogId"] {
            let mut matches = ordered.iter().filter(|s| {
                s[key]
                    .as_str()
                    .is_some_and(|v| v.to_lowercase() == target.to_lowercase())
            });
            if let Some(s) = matches.next() {
                if matches.any(|other| other["id"] != s["id"]) {
                    return Err(invalid(
                        "Multiple connections match. Use the connection ID.",
                    ));
                }
                return Ok(field(s, "id")?.into());
            }
        }
        Err(invalid("Unknown connection"))
    };
    use LinkIntent::*;
    match verb.as_str() {
        "show" => Ok(Show),
        "open" => Ok(Open {
            service: service()?,
            new_pane: option("pane").as_deref() == Some("new"),
        }),
        "workspace" => {
            let spaces = array(c, "workspaces")?;
            if !spaces.iter().any(|s| s["id"] == target)
                && spaces
                    .iter()
                    .filter(|s| {
                        s["name"]
                            .as_str()
                            .is_some_and(|v| v.to_lowercase() == target.to_lowercase())
                    })
                    .count()
                    > 1
            {
                return Err(invalid("Multiple workspaces match. Use the workspace ID."));
            }
            let ws = spaces
                .iter()
                .find(|s| s["id"] == target)
                .or_else(|| {
                    spaces.iter().find(|s| {
                        s["name"]
                            .as_str()
                            .is_some_and(|v| v.to_lowercase() == target.to_lowercase())
                    })
                })
                .or_else(|| {
                    target
                        .parse::<usize>()
                        .ok()
                        .and_then(|n| n.checked_sub(1))
                        .and_then(|n| spaces.get(n))
                })
                .ok_or_else(|| invalid("Unknown workspace"))?;
            Ok(Switch {
                workspace: field(ws, "id")?.into(),
            })
        }
        "dnd" if ["on", "off"].contains(&target.to_lowercase().as_str()) => Ok(Quiet {
            enabled: target.eq_ignore_ascii_case("on"),
            until: duration()?,
        }),
        "mute" => Ok(Mute {
            service: service()?,
            until: duration()?,
        }),
        "unmute" => Ok(Unmute {
            service: service()?,
        }),
        "read" => Ok(Read {
            service: if target.eq_ignore_ascii_case("all") {
                None
            } else {
                Some(service()?)
            },
        }),
        _ => Err(invalid("Unsupported link action")),
    }
}

#[uniffi::export]
pub fn links_from_arguments(arguments: Vec<String>) -> Vec<String> {
    let args = arguments
        .iter()
        .flat_map(|a| {
            if a.starts_with("--") {
                a.splitn(2, '=').collect()
            } else {
                vec![a.as_str()]
            }
        })
        .collect::<Vec<_>>();
    let mut output = vec![];
    let mut current: Option<Url> = None;
    let mut i = 0;
    while i < args.len() {
        let arg = args[i];
        let next = args.get(i + 1).copied().filter(|v| !v.starts_with("--"));
        if arg.to_lowercase().starts_with("hangar:") {
            if let Some(url) = current.take() {
                output.push(url.to_string());
            }
            output.push(arg.to_string());
        } else if let Some(verb) = match arg {
            "--open" => Some("open"),
            "--workspace" => Some("workspace"),
            "--dnd" => Some("dnd"),
            "--mute" => Some("mute"),
            "--unmute" => Some("unmute"),
            "--mark-read" => Some("read"),
            _ => None,
        } {
            if let Some(v) = next {
                if let Some(url) = current.take() {
                    output.push(url.to_string());
                }
                let mut url = Url::parse(&format!("hangar://{verb}")).unwrap();
                url.path_segments_mut().unwrap().push(v);
                current = Some(url);
                i += 1;
            }
        } else if let Some(url) = current.as_mut() {
            if arg == "--new-pane" {
                url.query_pairs_mut().append_pair("pane", "new");
            } else if arg == "--for" {
                if let Some(v) = next {
                    url.query_pairs_mut().append_pair("for", v);
                    i += 1;
                }
            }
        }
        i += 1;
    }
    if let Some(url) = current {
        output.push(url.to_string());
    }
    output
}
