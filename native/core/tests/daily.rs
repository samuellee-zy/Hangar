use hangar_core::*;
use serde_json::{json, Value};
use uuid::Uuid;

fn catalog() -> String {
    json!(["gmail","gcal","messenger","slack","whatsapp"].map(|id|
        json!({"id":id,"name":id,"provider":id,"url":"https://example.test","allowedHosts":["example.test"]}))).to_string()
}
fn workspace() -> std::sync::Arc<Workspace> {
    Workspace::daily_services(catalog()).unwrap()
}

#[test]
fn starter_google_labels_keep_account_stores_and_custom_names() {
    let seeded = workspace();
    let before = seeded.snapshot().unwrap().connections;
    assert_eq!(before[0].account_label, "Google account 1");
    assert_eq!(before[2].account_label, "Google account 2");
    let mut legacy: Value = serde_json::from_str(&seeded.encoded()).unwrap();
    legacy
        .as_object_mut()
        .unwrap()
        .remove("starter_labels_updated");
    let accounts = legacy["config"]["accounts"].as_array_mut().unwrap();
    for account in accounts {
        match account["id"].as_str() {
            Some("studio") => account["label"] = json!("Studio"),
            Some("personal") => account["label"] = json!("School"),
            _ => (),
        }
    }
    let migrated = Workspace::restore(legacy.to_string(), catalog()).unwrap();
    let after = migrated.snapshot().unwrap().connections;
    assert_eq!(after[0].account_label, "Google account 1");
    assert_eq!(after[1].account_label, after[0].account_label);
    assert_eq!(after[2].account_label, "School");
    for (old, new) in before.iter().zip(after) {
        assert_eq!(
            (old.account_id.as_str(), old.store_id.as_str()),
            (new.account_id.as_str(), new.store_id.as_str())
        );
    }
    let mut custom: Value = serde_json::from_str(&migrated.encoded()).unwrap();
    let account = custom["config"]["accounts"]
        .as_array_mut()
        .unwrap()
        .iter_mut()
        .find(|a| a["id"] == "studio")
        .unwrap();
    account["label"] = json!("Studio");
    assert_eq!(
        Workspace::restore(custom.to_string(), catalog())
            .unwrap()
            .snapshot()
            .unwrap()
            .connections[0]
            .account_label,
        "Studio"
    );
}

#[test]
fn old_workspace_repeat_import_and_atomic_rejection() {
    let old = json!({"version":1,"services":[
        {"id":"mail","name":"Mail","catalogId":"gmail","sessionGroup":"work"},
        {"id":"calendar","name":"Calendar","catalogId":"gcal","sessionGroup":"work"},
        {"id":"other","name":"Mail","catalogId":"gmail","sessionGroup":"personal"}]});
    let first = workspace().import_config(old.to_string()).unwrap();
    let again = first.import_config(old.to_string()).unwrap();
    let before = first.snapshot().unwrap().connections;
    let after = again.snapshot().unwrap().connections;
    assert_eq!(before[0].store_id, after[0].store_id);
    assert_eq!(after[0].store_id, after[1].store_id);
    assert_ne!(after[0].store_id, after[2].store_id);
    let mut broken = old.clone();
    broken["services"][1]["id"] = json!("mail");
    assert!(again.import_config(broken.to_string()).is_err());
    assert!(again.import_config("{".into()).is_err());
    assert_eq!(again.snapshot().unwrap().connections.len(), 3);
}
#[test]
fn layout_focus_and_two_axes_survive_restart() {
    let mut w = workspace();
    let ids = w
        .snapshot()
        .unwrap()
        .connections
        .iter()
        .map(|c| c.id.clone())
        .collect::<Vec<_>>();
    for id in &ids[1..4] {
        w = w
            .applying(WorkspaceCommand::Arrange {
                action: PaneCommand::Open {
                    service: id.clone(),
                    beside: None,
                    before: false,
                },
            })
            .unwrap();
    }
    for (rows, weights) in [(false, vec![2., 1.]), (true, vec![3., 2.])] {
        w = w
            .applying(WorkspaceCommand::Arrange {
                action: PaneCommand::Resize { rows, weights },
            })
            .unwrap();
    }
    let before = w.snapshot().unwrap();
    let reopened = Workspace::restore(w.encoded(), catalog()).unwrap();
    let after = reopened.snapshot().unwrap();
    assert_eq!(after.panes.len(), 4);
    assert_eq!(after.focused, before.focused);
    assert_eq!(after.weights, before.weights);
    assert_eq!(after.row_weights, before.row_weights);
    let closed = w
        .applying(WorkspaceCommand::Arrange {
            action: PaneCommand::Close {
                pane: after.focused.unwrap(),
            },
        })
        .unwrap();
    assert!(closed.snapshot().unwrap().custom_split);
    let undone = closed
        .applying(WorkspaceCommand::Arrange {
            action: PaneCommand::Reopen,
        })
        .unwrap();
    assert_eq!(
        undone.export_config(false).unwrap(),
        w.export_config(false).unwrap()
    );
}
#[test]
fn duplicate_or_reuse_account_and_sync_projection() {
    for reuse in [true, false] {
        let initial = workspace();
        let original = initial.snapshot().unwrap().connections.remove(0);
        let w = initial
            .applying(WorkspaceCommand::Duplicate {
                service: original.id.clone(),
                reuse_account: reuse,
            })
            .unwrap();
        let snapshot = w.snapshot().unwrap();
        let copy = snapshot.connections.last().unwrap();
        assert_ne!(copy.id, original.id);
        assert_eq!(copy.store_id == original.store_id, reuse);
    }
    let mut config: Value =
        serde_json::from_str(&workspace().export_config(false).unwrap()).unwrap();
    config["services"][0]["customJs"] = json!("machine-only");
    config["preferences"]["sync"] = json!({"repoPath":"/private/example"});
    config["preferences"]["notifications"] = json!({"firebase":{"apiKey":"example-key"}});
    let w = workspace().import_config(config.to_string()).unwrap();
    let portable = w.export_config(true).unwrap();
    for private in ["machine-only", "/private/example", "example-key", "window"] {
        assert!(!portable.contains(private));
    }
    assert_eq!(
        w.merge_synced(portable)
            .unwrap()
            .snapshot()
            .unwrap()
            .connections[0]
            .custom_js,
        "machine-only"
    );
}
#[test]
fn google_workspace_federation_stays_in_its_own_browser_context() {
    use NavigationRoute::*;
    let mut c = workspace().snapshot().unwrap().connections.remove(0);
    c.account_provider = "google".into();
    c.catalog_id = "gmail".into();
    c.start_url = "https://mail.google.com/".into();
    c.hosts = vec!["accounts.google.com".into(), "mail.google.com".into()];
    let google = "https://accounts.google.com/v3/signin/identifier";
    let tenant = "https://studio.okta.com/app/google/work/sso/saml?SAMLRequest=fixture";
    let mut r = NavigationRequest {
        source: google.into(),
        destination: tenant.into(),
        method: "GET".into(),
        subframe: false,
        new_tab: false,
        popup: false,
        gesture: true,
        redirect: false,
        activated: false,
    };
    for (gesture, redirect, activated, popup, tab) in [
        (true, false, false, false, false),
        (false, true, true, false, false),
        (true, false, false, true, false),
        (true, false, true, false, true),
        (false, false, false, false, false),
    ] {
        (r.gesture, r.redirect, r.activated, r.popup, r.new_tab) =
            (gesture, redirect, activated, popup, tab);
        for method in ["GET", "POST"] {
            r.method = method.into();
            assert_eq!(decide_navigation(Some(c.clone()), r.clone()), InPane);
        }
    }
    for destination in [
        "https://studio.okta-emea.com/login/",
        "https://studio.oktapreview.com/app/sso",
    ] {
        assert!(workspace_sign_in(&c, google, destination, "GET"));
    }
    for destination in [
        "https://studio.okta.com/login/verify",
        "https://www.google.com/acs",
        "https://www.google.com/a/example.test/acs",
        "https://accounts.google.com/samlrp/acs?rpid=fixture",
    ] {
        r.destination = destination.into();
        r.source = tenant.into();
        assert!(workspace_sign_in(&c, tenant, destination, "POST"));
        assert_eq!(decide_navigation(Some(c.clone()), r.clone()), InPane);
    }
    for url in [
        "http://studio.okta.com/app",
        "https://studio.okta.com:9443/",
        "https://studio.okta.com.evil.test/saml",
        "https://okta.com/",
        "https://other.studio.okta.com/",
        "https://studio-admin.okta.com/",
        "https://user@studio.okta.com/app/",
        "https://login.example.test/",
    ] {
        assert!(!workspace_sign_in(&c, google, url, "GET"), "{url}");
    }
    assert!(!workspace_sign_in(&c, google, tenant, "PUT"));
    for destination in [
        "https://www.google.com/acs/other",
        "https://www.google.com/a/invalid%2Fname.test/acs",
        "https://www.google.com/a/a..test/acs",
        "https://www.google.com/a/example.test/acs/other",
        "https://www.google.com.evil.test/acs",
    ] {
        assert!(
            !workspace_sign_in(&c, tenant, destination, "POST"),
            "{destination}"
        );
    }
    assert!(!workspace_sign_in(
        &c,
        tenant,
        "https://other.okta.com/",
        "GET"
    ));
    assert!(!workspace_sign_in(
        &c,
        tenant,
        "https://www.google.com/a/example.test/acs",
        "GET"
    ));
    assert!(!workspace_sign_in(
        &c,
        tenant,
        "https://www.google.com/search",
        "POST"
    ));
    assert!(!workspace_sign_in(
        &c,
        "https://accounts.google.com.evil.test/",
        tenant,
        "GET"
    ));
    r.method = "GET".into();
    r.gesture = true;
    r.source = c.start_url.clone();
    r.destination = tenant.into();
    assert_eq!(decide_navigation(Some(c.clone()), r.clone()), External);
    r.gesture = false;
    assert_eq!(decide_navigation(Some(c.clone()), r.clone()), Refuse);
    assert_eq!(route_navigation(&c, tenant.into(), false, false), Refuse);
    c.extra_hosts = vec!["login.example.test".into()];
    assert!(workspace_sign_in(
        &c,
        google,
        "https://login.example.test/verify",
        "GET"
    ));
    assert!(!workspace_sign_in(
        &c,
        google,
        "https://sub.login.example.test/verify",
        "GET"
    ));
    c.catalog_id = "__custom".into();
    assert!(!workspace_sign_in(&c, google, tenant, "GET"));
    c.catalog_id = "x".into();
    c.account_provider = "x".into();
    assert!(!workspace_sign_in(&c, google, tenant, "GET"));
}
#[test]
fn okta_verification_is_separate_from_external_links_and_web_allowlists() {
    let mut c = workspace().snapshot().unwrap().connections.remove(0);
    c.account_provider = "google".into();
    c.catalog_id = "gmail".into();
    c.start_url = "https://mail.google.com/".into();
    c.hosts = vec!["accounts.google.com".into(), "mail.google.com".into()];
    c.extra_hosts = vec!["login.example.org".into(), "studio-admin.okta.com".into()];
    let tenant = "https://studio.okta.com";
    for allowed in [
        tenant,
        "https://studio.okta-emea.com:443/",
        "https://a-1.oktapreview.com/verify",
    ] {
        assert!(workspace_okta_site(&c, allowed));
    }
    for disallowed in [
        "http://studio.okta.com",
        "https://studio.okta.com:8080",
        "https://studio.okta.com.evil.test",
        "https://a.studio.okta.com",
        "https://okta.com",
        "https://studio-admin.okta.com",
        "https://-studio.okta.com",
        "https://user@studio.okta.com",
        "https://login.example.org",
        "https://accounts.google.com",
        "https://mail.google.com",
        "about:blank",
    ] {
        assert!(!workspace_okta_site(&c, disallowed), "{disallowed}");
    }
    let deep_link = "com-okta-authenticator:/deviceChallenge?challengeRequest=fixture";
    for subframe in [true, false] {
        for clicked in [true, false] {
            assert_eq!(
                route_navigation(&c, deep_link.into(), subframe, clicked),
                NavigationRoute::Refuse
            );
        }
    }
    assert!(!can_open_web_link(deep_link.into()));
    c.catalog_id = "__custom".into();
    assert!(!workspace_okta_site(&c, tenant));
    c.catalog_id = "gcal".into();
    assert!(workspace_okta_site(&c, tenant));
    c.hosts.clear();
    assert!(!workspace_okta_site(&c, tenant));
    c.hosts.push("accounts.google.com".into());
    c.account_provider = "other".into();
    assert!(!workspace_okta_site(&c, tenant));
}

#[test]
fn navigation_and_quiet_policy() {
    let w = workspace();
    let c = w.snapshot().unwrap().connections.remove(0);
    assert!(
        route_navigation(&c, "https://sub.example.test/path".into(), false, false)
            == NavigationRoute::InPane
    );
    assert!(
        route_navigation(&c, "https://other.test/".into(), false, true)
            == NavigationRoute::External
    );
    assert!(route_navigation(&c, "file:///tmp/a".into(), false, true) == NavigationRoute::Refuse);
    let muted = w
        .applying(WorkspaceCommand::Edit {
            change: WorkspaceEdit::SetQuiet {
                enabled: true,
                until_ms: Some(500),
            },
        })
        .unwrap();
    let quiet = muted
        .notification_policy(c.id.clone(), 250, 500, false)
        .unwrap();
    assert!(quiet.count && !quiet.banner);
    assert!(
        muted
            .notification_policy(c.id.clone(), 501, 500, false)
            .unwrap()
            .banner
    );
    assert!(
        !muted
            .notification_policy(c.id, 501, 500, true)
            .unwrap()
            .count
    );
    assert!(!can_unload(false, true, false));
}
fn cap() -> Capability {
    Capability {
        id: "messaging.history".into(),
        version: 1,
    }
}
fn context() -> DispatchContext {
    DispatchContext {
        now_ms: 1,
        cancelled: false,
        grant: ConnectorGrant {
            account_ids: vec!["one".into()],
            capabilities: vec![cap()],
        },
        binding: Some(AccountBinding {
            account_id: "one".into(),
            provider: "slack".into(),
            adapter_id: "slack.api".into(),
            executor_id: "mac".into(),
            target: "desktop".into(),
            available: true,
            generation: 1,
            capabilities: vec![cap()],
        }),
        manifest: Some(ConnectorManifest {
            id: "slack.api".into(),
            provider: "slack".into(),
            protocol_version: 1,
            targets: vec!["desktop".into()],
            capabilities: vec![cap()],
        }),
    }
}
#[test]
fn connector_checks_dispatch_and_release() {
    let request = || ConnectorRequest {
        protocol_version: 1,
        request_id: "read".into(),
        account_id: "one".into(),
        capability: cap(),
        deadline_ms: 10,
        input_json: "{}".into(),
    };
    let call = ConnectorRead::begin(request(), context()).unwrap();
    for i in 0..7 {
        let changed = || {
            let mut c = context();
            match i {
                0 => c.cancelled = true,
                1 => c.now_ms = 10,
                2 => c.grant.capabilities.clear(),
                3 => c.binding.as_mut().unwrap().account_id = "two".into(),
                4 => c.binding.as_mut().unwrap().available = false,
                5 => c.manifest.as_mut().unwrap().protocol_version = 2,
                _ => c.binding.as_mut().unwrap().generation += 1,
            }
            c
        };
        if i != 6 {
            assert!(ConnectorRead::begin(request(), changed()).is_err());
        }
        assert!(call.release(changed(), "{}".into()).is_err());
    }
    assert!(call.release(context(), "not JSON".into()).is_err());
    assert!(call.release(context(), "{}".into()).is_ok());
}
#[test]
fn encrypted_outbox_survives_interruption_and_binds_receipts() {
    let dir = std::env::temp_dir().join(Uuid::new_v4().to_string());
    std::fs::create_dir(&dir).unwrap();
    let path = dir.join("chat.db").to_str().unwrap().to_string();
    let open = || ChatStore::open(path.clone(), vec![23; 32], "team/user".into(), 100);
    let store = open().unwrap();
    store.save_draft("d".into(), "offline text".into()).unwrap();
    let id = store
        .enqueue("d".into(), None, "offline text".into())
        .unwrap();
    store.begin_send(id.clone(), "remote".into()).unwrap();
    drop(store);
    let bytes = std::fs::read(&path).unwrap();
    assert!(!bytes.starts_with(b"SQLite format 3"));
    assert!(!bytes.windows(12).any(|s| s == b"offline text"));
    assert!(ChatStore::open(path.clone(), vec![24; 32], "team/user".into(), 100).is_err());
    assert!(ChatStore::open(path.clone(), vec![23; 32], "other".into(), 100).is_err());
    let store = open().unwrap();
    assert_eq!(store.pending("d".into()).unwrap()[0].status, "uncertain");
    assert!(store
        .enqueue("d".into(), None, "offline text".into())
        .is_err());
    store.save_draft("d".into(), "next draft".into()).unwrap();
    let msg = || ChatMessage {
        remote_id: "event".into(),
        sender: "user".into(),
        body: "offline text".into(),
        timestamp_ms: 101,
    };
    assert!(store
        .acknowledge(id.clone(), "other".into(), msg(), true)
        .is_err());
    store
        .acknowledge(id.clone(), "remote".into(), msg(), true)
        .unwrap();
    store.acknowledge(id, "remote".into(), msg(), true).unwrap();
    assert_eq!(store.draft("d".into()).unwrap(), "next draft");
    assert_eq!(store.history("remote".into(), 102).unwrap().len(), 1);
    assert!(store
        .history("remote".into(), 31 * 86400000)
        .unwrap()
        .is_empty());
    store
        .cache("remote".into(), vec![], vec!["event".into()], 102)
        .unwrap();
    assert!(store.history("remote".into(), 102).unwrap().is_empty());
    drop(store);
    std::fs::remove_dir_all(dir).unwrap();
}

#[test]
fn sidebar_toggle_persists_without_changing_panes_or_position() {
    let mut w = workspace();
    let second = w.snapshot().unwrap().connections[1].id.clone();
    w = w
        .applying(WorkspaceCommand::Arrange {
            action: PaneCommand::Open {
                service: second,
                beside: None,
                before: false,
            },
        })
        .unwrap();
    let initial = w.snapshot().unwrap();
    let panes = json!(initial.panes);
    assert_eq!(initial.panes.len(), 2);
    for position in ["left", "right", "top", "bottom"] {
        w = w
            .applying(WorkspaceCommand::Edit {
                change: WorkspaceEdit::SetPreference {
                    section: "appearance".into(),
                    key: "railPosition".into(),
                    value_json: json!(position).to_string(),
                },
            })
            .unwrap();
        for compact in [true, false] {
            w = w
                .applying(WorkspaceCommand::Edit {
                    change: WorkspaceEdit::SetPreference {
                        section: "appearance".into(),
                        key: "compactRail".into(),
                        value_json: compact.to_string(),
                    },
                })
                .unwrap();
            w = Workspace::restore(w.encoded(), catalog()).unwrap();
            let s = w.snapshot().unwrap();
            assert_eq!(s.compact, compact);
            assert_eq!(s.rail_position, position);
            assert_eq!(s.focused, initial.focused);
            assert_eq!(json!(s.panes), panes);
            assert_eq!(s.weights, initial.weights);
            assert_eq!(s.row_weights, initial.row_weights);
        }
    }
}

#[test]
fn precise_rail_moves_preserve_identity_folders_and_source_workspace() {
    let mut w = workspace();
    let ids = w
        .snapshot()
        .unwrap()
        .rail
        .into_iter()
        .map(|r| r.id)
        .collect::<Vec<_>>();
    let moving = ids[0].clone();
    let move_to = |id: &str, destination| WorkspaceCommand::Edit {
        change: WorkspaceEdit::MoveItem {
            workspace: "daily".into(),
            item: id.into(),
            destination,
        },
    };
    let order = |w: &Workspace| {
        w.snapshot()
            .unwrap()
            .rail
            .into_iter()
            .map(|r| r.id)
            .collect::<Vec<_>>()
    };
    w = w.applying(move_to(&moving, RailDestination::End)).unwrap();
    assert_eq!(order(&w).last(), Some(&moving));
    w = w
        .applying(move_to(
            &moving,
            RailDestination::Before {
                anchor: ids[1].clone(),
            },
        ))
        .unwrap();
    assert_eq!(order(&w), ids);
    w = w
        .applying(move_to(
            &moving,
            RailDestination::After {
                anchor: ids[2].clone(),
            },
        ))
        .unwrap();
    assert_eq!(
        &order(&w)[..3],
        &[ids[1].clone(), ids[2].clone(), moving.clone()]
    );
    w = w
        .applying(WorkspaceCommand::Edit {
            change: WorkspaceEdit::NewFolder {
                name: "Work".into(),
            },
        })
        .unwrap();
    let folder = order(&w).pop().unwrap();
    for id in &ids[..2] {
        w = w
            .applying(move_to(
                id,
                RailDestination::Into {
                    folder: folder.clone(),
                },
            ))
            .unwrap();
    }
    w = w
        .applying(move_to(
            &moving,
            RailDestination::After {
                anchor: ids[1].clone(),
            },
        ))
        .unwrap();
    assert_eq!(
        w.snapshot().unwrap().rail.last().unwrap().services,
        [ids[1].clone(), moving.clone()]
    );
    w = w
        .applying(move_to(
            &moving,
            RailDestination::Before {
                anchor: folder.clone(),
            },
        ))
        .unwrap();
    assert_eq!(order(&w).iter().rev().nth(1), Some(&moving));
    assert!(w
        .applying(move_to(
            &folder,
            RailDestination::Before {
                anchor: ids[1].clone()
            }
        ))
        .is_err());
    assert!(w
        .applying(WorkspaceCommand::Edit {
            change: WorkspaceEdit::MoveItem {
                workspace: "another".into(),
                item: moving,
                destination: RailDestination::End
            }
        })
        .is_err());
    assert_eq!(
        order(&Workspace::restore(w.encoded(), catalog()).unwrap()),
        order(&w)
    );
}

#[test]
fn directional_layout_survives_edits_and_rejects_invalid_trees() {
    fn arrange(w: &Workspace, action: PaneCommand) -> std::sync::Arc<Workspace> {
        w.applying(WorkspaceCommand::Arrange { action }).unwrap()
    }
    let mut w = workspace();
    let ids = w
        .snapshot()
        .unwrap()
        .connections
        .into_iter()
        .map(|c| c.id)
        .collect::<Vec<_>>();
    let p0 = w.snapshot().unwrap().panes[0].id.clone();
    w = arrange(
        &w,
        PaneCommand::Open {
            service: ids[1].clone(),
            beside: None,
            before: false,
        },
    );
    w = arrange(
        &w,
        PaneCommand::Resize {
            rows: false,
            weights: vec![3., 1.],
        },
    );
    assert!(!w.snapshot().unwrap().custom_split);
    w = arrange(
        &w,
        PaneCommand::Split {
            pane: p0.clone(),
            service: ids[2].clone(),
            edge: SplitEdge::Bottom,
        },
    );
    let tree = |w: &Workspace| -> Value {
        serde_json::from_str(&w.snapshot().unwrap().split_tree_json.unwrap()).unwrap()
    };
    assert_eq!(tree(&w)["ratio"], 0.75);
    assert_eq!(tree(&w)["first"]["axis"], "vertical");
    assert_eq!(tree(&w)["first"]["ratio"], 0.5);
    w = arrange(
        &w,
        PaneCommand::ResizeSplit {
            path: "0".into(),
            ratio: 0.37,
        },
    );
    w = arrange(
        &w,
        PaneCommand::Split {
            pane: p0.clone(),
            service: ids[3].clone(),
            edge: SplitEdge::Left,
        },
    );
    let four = w.snapshot().unwrap();
    assert!(w
        .applying(WorkspaceCommand::Arrange {
            action: PaneCommand::Split {
                pane: p0.clone(),
                service: ids[4].clone(),
                edge: SplitEdge::Right
            }
        })
        .is_err());
    let moving = four
        .panes
        .iter()
        .find(|p| p.service_id == ids[1])
        .unwrap()
        .id
        .clone();
    w = arrange(
        &w,
        PaneCommand::Split {
            pane: p0.clone(),
            service: ids[1].clone(),
            edge: SplitEdge::Top,
        },
    );
    assert_eq!(w.snapshot().unwrap().focused, Some(moving.clone()));
    assert_eq!(w.snapshot().unwrap().panes.len(), 4);
    let geometry = tree(&w);
    w = arrange(
        &w,
        PaneCommand::Replace {
            pane: p0.clone(),
            service: ids[1].clone(),
        },
    );
    assert_eq!(tree(&w), geometry);
    let closed = arrange(&w, PaneCommand::Close { pane: moving });
    assert_eq!(tree(&arrange(&closed, PaneCommand::Reopen)), geometry);
    let maximised = arrange(&w, PaneCommand::Maximise);
    assert!(maximised.snapshot().unwrap().maximised);
    assert_eq!(tree(&arrange(&maximised, PaneCommand::Maximise)), geometry);
    assert_eq!(
        tree(&Workspace::restore(w.encoded(), catalog()).unwrap()),
        geometry
    );
    let cfg = w.export_config(false).unwrap();
    assert_eq!(
        tree(&workspace().import_config(cfg.clone()).unwrap()),
        geometry
    );
    for bad in [
        json!({"kind":"leaf","pane":"absent"}),
        json!({"kind":"split","axis":"horizontal","ratio":1.5,
        "first":{"kind":"leaf","pane":p0},"second":{"kind":"leaf","pane":p0}}),
    ] {
        let mut damaged: Value = serde_json::from_str(&cfg).unwrap();
        damaged["layouts"]["daily"]["splitTree"] = bad;
        assert!(w.import_config(damaged.to_string()).is_err());
    }
}

#[test]
fn keep_only_undo_is_one_workspace_local_operation() {
    fn arrange(w: &Workspace, action: PaneCommand) -> std::sync::Arc<Workspace> {
        w.applying(WorkspaceCommand::Arrange { action }).unwrap()
    }
    let mut w = workspace();
    let ids: Vec<_> = w
        .snapshot()
        .unwrap()
        .connections
        .into_iter()
        .map(|c| c.id)
        .collect();
    let kept = w.snapshot().unwrap().panes[0].id.clone();
    for service in &ids[1..4] {
        w = arrange(
            &w,
            PaneCommand::Split {
                pane: kept.clone(),
                service: service.clone(),
                edge: SplitEdge::Bottom,
            },
        );
    }
    w = arrange(
        &w,
        PaneCommand::ResizeSplit {
            path: "0".into(),
            ratio: 0.36,
        },
    );
    let original = w.export_config(false).unwrap();
    let grouped = arrange(&w, PaneCommand::KeepOnly { pane: kept.clone() });
    assert!(grouped.snapshot().unwrap().can_restore_layout);
    let away = grouped
        .applying(WorkspaceCommand::Edit {
            change: WorkspaceEdit::NewWorkspace {
                name: "Other".into(),
            },
        })
        .unwrap();
    assert!(!away.snapshot().unwrap().can_restore_layout);
    let back = arrange(&away, PaneCommand::Reopen)
        .applying(WorkspaceCommand::Switch {
            workspace: "daily".into(),
        })
        .unwrap();
    let restored = arrange(&back, PaneCommand::Reopen).snapshot().unwrap();
    let original_state = w.snapshot().unwrap();
    assert_eq!(restored.focused, original_state.focused);
    assert_eq!(restored.split_tree_json, original_state.split_tree_json);
    assert_eq!(
        arrange(&grouped, PaneCommand::Reopen)
            .export_config(false)
            .unwrap(),
        original
    );
    assert!(
        !Workspace::restore(grouped.encoded(), catalog())
            .unwrap()
            .snapshot()
            .unwrap()
            .can_restore_layout
    );

    let mut changed = grouped
        .applying(WorkspaceCommand::Select {
            service: ids[4].clone(),
        })
        .unwrap();
    assert!(!changed.snapshot().unwrap().can_restore_layout);
    changed = changed
        .applying(WorkspaceCommand::Select {
            service: ids[0].clone(),
        })
        .unwrap();
    assert!(!changed.snapshot().unwrap().can_restore_layout);
    for count in 2..=4 {
        changed = arrange(&changed, PaneCommand::Reopen);
        assert_eq!(changed.snapshot().unwrap().panes.len(), count);
    }

    let removed = grouped
        .applying(WorkspaceCommand::Edit {
            change: WorkspaceEdit::RemoveService {
                service: ids[2].clone(),
            },
        })
        .unwrap();
    assert!(!removed.snapshot().unwrap().can_restore_layout);
    let mut individual = removed;
    for _ in 0..3 {
        individual = arrange(&individual, PaneCommand::Reopen);
    }
    assert_eq!(individual.snapshot().unwrap().panes.len(), 3);

    let closed = arrange(
        &w,
        PaneCommand::Close {
            pane: w.snapshot().unwrap().focused.unwrap(),
        },
    );
    let grouped = arrange(&closed, PaneCommand::KeepOnly { pane: kept });
    let undo = arrange(&grouped, PaneCommand::Reopen);
    assert_eq!(
        undo.export_config(false).unwrap(),
        closed.export_config(false).unwrap()
    );
    assert_eq!(
        arrange(&undo, PaneCommand::Reopen)
            .snapshot()
            .unwrap()
            .panes
            .len(),
        4
    );
}

#[test]
fn shared_host_product_links_and_form_continuations() {
    use ProductLink::*;
    for (url, product) in [
        (
            "https://docs.google.com/forms/d/e/F/viewform?entry.1=a%2Bb#part",
            GoogleForms,
        ),
        ("https://forms.gle/fixture", GoogleForms),
        ("https://forms.google.com/", GoogleForms),
        ("https://docs.google.com/document/u/1/d/D", GoogleDocs),
        ("https://docs.google.com/spreadsheets/d/S", GoogleSheets),
        ("https://docs.google.com/presentation/d/P", GoogleSlides),
        ("https://app.slack.com/huddle/T1/C1", SlackHuddle),
    ] {
        assert_eq!(product_link(url.into()), Some(product));
    }
    for url in [
        "https://docs.google.com/forms-other/d/F",
        "https://docs.google.com.example.test/forms/",
        "https://docs.google.com:8443/forms/",
        "http://forms.gle/F",
        "https://docs.google.com@other.test/forms/",
        "https://user@forms.gle/F",
        "https://slack.com.example.test/huddle/T/C",
    ] {
        assert_eq!(product_link(url.into()), None);
    }
    assert_eq!(
        slack_huddle_key("https://app.slack.com/huddle/T1/C1".into(), false),
        slack_huddle_key("https://app.slack.com/client/T1/C1".into(), true)
    );
    assert_ne!(
        slack_huddle_key("https://app.slack.com/huddle/T1/C1".into(), false),
        slack_huddle_key("https://app.slack.com/huddle/T1/C2".into(), false)
    );
}

#[test]
fn teams_call_routes_and_accounts() {
    let ws = workspace();
    let mut connection = ws.snapshot().unwrap().connections.remove(0);
    connection.catalog_id = "teams".into();
    connection.hosts = vec!["cloud.microsoft".into(), "login.microsoftonline.com".into()];
    assert!(may_request_media(
        &connection,
        "https://teams.cloud.microsoft".into()
    ));
    assert!(!may_request_media(
        &connection,
        "https://login.microsoftonline.com".into()
    ));
    assert!(!may_request_media(
        &connection,
        "https://outlook.cloud.microsoft".into()
    ));
    for host in [
        "teams.microsoft.com",
        "teams.cloud.microsoft",
        "teams.live.com",
    ] {
        for path in [
            "/meet/123?p=a%2Bb#join",
            "/l/meetup-join/19%3ameeting/0",
            "/l/call/0/0?users=fixture",
        ] {
            assert_eq!(
                product_link(format!("https://{host}{path}")),
                Some(ProductLink::TeamsCall)
            );
        }
    }
    for url in [
        "https://teams.microsoft.com/l/chat/0/0",
        "https://teams.microsoft.com/meet/",
        "https://teams.microsoft.com/l/call/1/0",
        "https://teams.microsoft.com.example.com/meet/1",
        "https://login.microsoftonline.com/meet/1",
        "https://teams.microsoft.com:444/meet/1",
        "https://user@teams.microsoft.com/meet/1",
        "http://teams.live.com/meet/1",
    ] {
        assert_eq!(product_link(url.into()), None);
    }
    let mut config: Value = serde_json::from_str::<Value>(&ws.encoded()).unwrap()["config"].clone();
    let choices = |cfg: &Value, id: &str| {
        ws.import_config(cfg.to_string())
            .unwrap()
            .teams_call_accounts(id.into())
            .unwrap()
            .into_iter()
            .map(|c| c.id)
            .collect::<Vec<_>>()
    };
    assert!(choices(&config, "probe-slack-slack").is_empty());
    for (id, expected) in [
        ("probe-gcal-studio", vec!["probe-gcal-studio"]),
        (
            "probe-gmail-personal",
            vec!["probe-gcal-studio", "probe-gmail-personal"],
        ),
    ] {
        let row = config["services"]
            .as_array_mut()
            .unwrap()
            .iter_mut()
            .find(|s| s["id"] == id)
            .unwrap();
        row["catalogId"] = json!("teams");
        assert_eq!(choices(&config, "probe-slack-slack"), expected);
    }
    assert_eq!(
        choices(&config, "probe-gmail-studio"),
        ["probe-gcal-studio"]
    );
    assert_eq!(
        choices(&config, "probe-gmail-personal"),
        ["probe-gmail-personal"]
    );
}

#[test]
fn form_account_choices_follow_the_source_workspace_and_distinct_stores() {
    let ws = workspace();
    let mut config: Value = serde_json::from_str::<Value>(&ws.encoded()).unwrap()["config"].clone();
    for account in config["accounts"].as_array_mut().unwrap() {
        if ["studio", "personal"].contains(&account["id"].as_str().unwrap()) {
            account["provider"] = json!("google");
        }
    }
    let current = ws.import_config(config.to_string()).unwrap();
    let ids = |origin: &str| {
        current
            .form_accounts(origin.into())
            .unwrap()
            .into_iter()
            .map(|c| c.account_id)
            .collect::<Vec<_>>()
    };
    assert_eq!(ids("probe-slack-slack"), ["studio", "personal"]);
    assert_eq!(ids("probe-gmail-personal"), ["personal"]);
    for (members, count) in [
        (
            vec![
                "probe-slack-slack",
                "probe-gcal-studio",
                "probe-gmail-studio",
            ],
            1,
        ),
        (vec!["probe-slack-slack"], 0),
    ] {
        config["workspaces"][0]["items"] = json!(members
            .iter()
            .map(|id| json!({"kind":"service", "id":id}))
            .collect::<Vec<_>>());
        config["layouts"] = json!({});
        assert_eq!(
            ws.import_config(config.to_string())
                .unwrap()
                .form_accounts("probe-slack-slack".into())
                .unwrap()
                .len(),
            count
        );
    }
}

#[test]
fn muse_chat_and_account_navigation() {
    use NavigationRoute::{External, InPane, Refuse};
    for host in [
        "muse.ai",
        "auth.muse.ai",
        "auth.meta.com",
        "www.facebook.com",
        "www.instagram.com",
    ] {
        assert!(route_muse_navigation(format!("https://{host}/"), false, false) == InPane);
    }
    for raw in [
        "https://muse.ai.example.test/",
        "http://auth.meta.com/",
        "https://www.facebook.com:444/",
        "https://other.example.test/",
    ] {
        assert!(route_muse_navigation(raw.into(), false, false) == Refuse);
        assert!(route_muse_navigation(raw.into(), false, true) == External);
    }
    assert!(route_muse_navigation("file:///tmp/example".into(), false, true) == Refuse);
}

#[test]
fn shared_chat_documents_use_the_web_address() {
    assert!(chat_file_source(
        "gmail".into(),
        "https://chat.google.com/u/0/".into()
    ));
    assert!(chat_file_source(
        "teams".into(),
        "https://teams.cloud.microsoft/v2/".into()
    ));
    assert!(!chat_file_source(
        "gmail".into(),
        "https://docs.google.com/".into()
    ));
    let doc = "https://docs.google.com/document/u/1/d/TEST/edit?resourcekey=a%2Bb#comment";
    let sheet = "https://team.sharepoint.com/:x:/r/sites/test/workbook.xlsx?d=123#sheet";
    let teams = format!(
        "https://teams.microsoft.com/l/file/TEST?objectUrl={}",
        url::form_urlencoded::byte_serialize(sheet.as_bytes()).collect::<String>()
    );
    assert_eq!(chat_file_destination(teams).as_deref(), Some(sheet));
    for original in [doc, sheet, "https://drive.google.com/open?id=TEST", "https://1drv.ms/w/s!TEST",
        "https://www.google.com/url?q=https%3A%2F%2Fdocs.google.com%2Fdocument%2Fd%2FTEST&sig=a",
        "https://eu.safelinks.protection.outlook.com/?url=https%3A%2F%2F1drv.ms%2Fw%2FTEST&data=abc"] {
        assert_eq!(chat_file_destination(original.into()).as_deref(), Some(original));
    }
    for other in [
        "https://docs.google.com/forms/d/TEST",
        "https://teams.microsoft.com/meet/123",
        "https://team.sharepoint.com/_layouts/15/Authenticate.aspx",
        "https://chat.google.com/u/0/",
        "https://www.google.com/url?q=https%3A%2F%2Fexample.org",
    ] {
        assert!(chat_file_destination(other.into()).is_none(), "{other}");
    }
}

#[test]
fn adding_a_service_names_or_explicitly_shares_its_login() {
    let catalog = json!(["gmail", "gcal", "slack"].map(|id| json!({
        "id": id, "name": id, "provider": if id == "slack" { "slack" } else { "google" },
        "url":"https://example.test", "allowedHosts":["example.test"]
    })))
    .to_string();
    let mut w = Workspace::empty_workspace(catalog.clone()).unwrap();
    let add = |id: &str, account| WorkspaceCommand::AddService {
        catalog_id: id.to_owned(),
        name: String::new(),
        url: None,
        account,
    };
    for label in ["Personal", " Work "] {
        w = w
            .applying(add(
                "gmail",
                AccountChoice::Create {
                    label: label.into(),
                },
            ))
            .unwrap();
    }
    let work = w.snapshot().unwrap().connections[1].clone();
    assert_eq!(work.account_label, "Work");
    let share = || AccountChoice::Share {
        id: work.account_id.clone(),
    };
    assert!(w.applying(add("slack", share())).is_err());
    assert!(w
        .applying(add(
            "gcal",
            AccountChoice::Share {
                id: "missing".into()
            }
        ))
        .is_err());
    assert!(w
        .applying(add("gmail", AccountChoice::Create { label: " ".into() }))
        .is_err());
    w = w.applying(add("gcal", share())).unwrap();
    let state = Workspace::restore(w.encoded(), catalog)
        .unwrap()
        .snapshot()
        .unwrap();
    assert_eq!(state.connections[2].store_id, work.store_id);
    assert_ne!(state.connections[0].store_id, work.store_id);
    assert_eq!(state.workspaces[0].services.len(), 3);
    assert_eq!(state.panes[0].service_id, state.connections[2].id);
}

#[test]
fn browser_handoff_requires_a_clicked_get_and_keeps_auth_sessions() {
    use NavigationRoute::*;
    let mut c = workspace().snapshot().unwrap().connections.remove(0);
    c.hosts.extend(
        [
            "accounts.google.com",
            "docs.google.com",
            "drive.google.com",
            "sharepoint.com",
            "chat.google.com",
        ]
        .map(String::from),
    );
    let mut r = NavigationRequest {
        source: "https://example.test/mail".into(),
        destination: "https://example.test/inbox".into(),
        method: "GET".into(),
        subframe: false,
        new_tab: false,
        popup: false,
        gesture: true,
        redirect: false,
        activated: false,
    };
    let route = |r: &NavigationRequest| decide_navigation(Some(c.clone()), r.clone());
    assert_eq!(route(&r), InPane);
    r.new_tab = true;
    assert_eq!(route(&r), External);
    r.destination = "https://accounts.google.co.uk/AccountChooser".into();
    assert_eq!(route(&r), InPane);
    r.new_tab = false;
    for url in [
        "https://drive.google.com/drive/u/0",
        "https://docs.google.com/forms/d/a",
        "https://forms.gle/f",
        "https://docs.google.com/document/d/1",
        "https://docs.google.com/presentation/d/2",
        "https://docs.google.com/spreadsheets/d/3",
        "https://a.sharepoint.com/sites/123",
        "https://onedrive.live.com/?cid=a",
        "https://other.test/path?q=a%2Bb#fragment",
    ] {
        r.destination = url.into();
        assert_eq!(route(&r), External, "{url}");
    }
    r.gesture = false;
    assert_eq!(route(&r), Refuse);
    r.redirect = true;
    r.activated = true;
    assert_eq!(route(&r), External);
    r.method = "POST".into();
    assert_eq!(route(&r), Refuse);
    r.method = "GET".into();
    r.source = "https://chat.google.com/chat".into();
    r.subframe = true;
    assert_eq!(route(&r), External);
    r.activated = false;
    assert_eq!(route(&r), InPane);
    r.destination = "javascript:void(0)".into();
    assert_eq!(route(&r), Refuse);
}

#[test]
fn only_direct_sibling_app_links_can_use_configured_routing() {
    let mut c = workspace().snapshot().unwrap().connections.remove(0);
    c.account_provider = "google".into();
    c.hosts.push("mail.google.com".into());
    let mut r = NavigationRequest {
        source: "https://mail.google.com/mail".into(),
        destination: "https://calendar.google.com/calendar/r/eventedit".into(),
        method: "GET".into(),
        subframe: false,
        new_tab: false,
        popup: false,
        gesture: true,
        redirect: false,
        activated: false,
    };
    assert_eq!(sibling_service(&c, r.clone()).as_deref(), Some("gcal"));
    r.new_tab = true;
    assert!(sibling_service(&c, r.clone()).is_none());
    r.new_tab = false;
    for url in [
        "https://docs.google.com/forms/d/a",
        "https://drive.google.com/",
        "https://example.com",
        "https://calendar.google.com.evil.test/",
        "https://calendar.google.com/login",
    ] {
        r.destination = url.into();
        assert!(sibling_service(&c, r.clone()).is_none());
    }
}

#[test]
fn duplicate_account_labels_and_link_targets_are_unambiguous() {
    let w = workspace();
    let mut config: Value = serde_json::from_str(&w.export_config(false).unwrap()).unwrap();
    for a in config["accounts"].as_array_mut().unwrap() {
        a["label"] = json!("Work");
    }
    let next = w.import_config(config.to_string()).unwrap();
    let snapshot = next.snapshot().unwrap();
    let names = &snapshot.connections;
    assert_ne!(names[0].account_label, names[2].account_label);
    assert_eq!(names[0].account_label, names[1].account_label);
    assert_eq!(names[0].account_name, "Work");
    for verb in ["open", "mute", "read"] {
        assert!(next
            .resolve_link(format!("hangar://{verb}/gmail"), 0, 1)
            .is_err());
    }
    assert!(next
        .resolve_link(format!("hangar://open/{}", names[0].id), 0, 1)
        .is_ok());
}

#[test]
fn timed_quiet_is_local_and_new_connections_use_default_zoom() {
    let w = workspace();
    let mut cfg: Value = serde_json::from_str(&w.export_config(false).unwrap()).unwrap();
    cfg["preferences"]["behaviour"]["defaultZoom"] = json!(1.35);
    cfg["preferences"]["notifications"] = json!({"dnd":true,"dndUntil":2000});
    let w = w.import_config(cfg.to_string()).unwrap();
    let added = w
        .applying(WorkspaceCommand::AddService {
            catalog_id: "gmail".into(),
            name: "".into(),
            url: None,
            account: AccountChoice::Create {
                label: "New".into(),
            },
        })
        .unwrap();
    assert_eq!(
        added.snapshot().unwrap().connections.last().unwrap().zoom,
        1.35
    );
    for portable in [true, false] {
        let export: Value = serde_json::from_str(&added.export_config(portable).unwrap()).unwrap();
        assert_eq!(export["preferences"]["notifications"]["dnd"], false);
        assert!(export["preferences"]["notifications"]["dndUntil"].is_null());
    }
}
