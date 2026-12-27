use hangar_core::*;
use serde_json::{json, Value};
use std::sync::Arc;

fn catalog() -> String {
    json!(["gmail", "gcal", "slack", "whatsapp", "messenger", "x"].map(|id| json!({
        "id":id, "name":id, "provider": if id == "gmail" || id == "gcal" { "google" } else { id },
        "url":"https://example.test", "allowedHosts":["example.test"]
    })))
    .to_string()
}
fn add(product: &str, account: AccountChoice) -> WorkspaceCommand {
    WorkspaceCommand::AddService {
        catalog_id: product.into(),
        name: product.into(),
        url: Some("https://example.test/path".into()),
        account,
    }
}
fn remove(w: &Workspace, service: &str) -> Arc<Workspace> {
    w.applying(WorkspaceCommand::Edit {
        change: WorkspaceEdit::RemoveService {
            service: service.into(),
        },
    })
    .unwrap()
}
fn saved(store: &str) -> AccountChoice {
    AccountChoice::Saved {
        store_id: store.into(),
    }
}
fn forget(store: &str) -> WorkspaceCommand {
    WorkspaceCommand::ForgetLogin {
        store_id: store.into(),
    }
}

#[test]
fn last_connection_keeps_a_local_login_until_explicit_use_or_forget() {
    let initial = Workspace::daily_services(catalog()).unwrap();
    let original = &initial.snapshot().unwrap().connections[0];
    let w = initial
        .applying(WorkspaceCommand::SetBlocking {
            account: "studio".into(),
            enabled: false,
        })
        .unwrap();
    let w = remove(&w, "probe-gmail-studio");
    assert!(w.saved_logins().is_empty());
    assert!(w.applying(forget(&original.store_id)).is_err());
    let w = remove(&w, "probe-gcal-studio");
    let w = Workspace::restore(w.encoded(), catalog()).unwrap();
    assert_eq!(w.saved_logins().len(), 1);
    let login = &w.saved_logins()[0];
    assert_eq!(login.store_id, original.store_id);
    assert_eq!(login.label, original.account_name);
    assert!(!login.recovery);
    for portable in [true, false] {
        let copy = w.export_config(portable).unwrap();
        assert!(!copy.contains(&login.store_id));
        assert!(!copy.contains(&login.label));
        assert!(!copy.contains("saved_logins"));
    }
    for product in ["x", "slack", "__custom"] {
        assert!(w.applying(add(product, saved(&login.store_id))).is_err());
    }
    assert!(w
        .applying(add(
            "gmail",
            AccountChoice::Share {
                id: "studio".into()
            }
        ))
        .is_err());
    let w2 = w.applying(add("gcal", saved(&login.store_id))).unwrap();
    assert!(w2.saved_logins().is_empty());
    let restored = w2.snapshot().unwrap().connections.pop().unwrap();
    assert_eq!(restored.store_id, original.store_id);
    assert_eq!(restored.account_id, original.account_id);
    assert!(!restored.block_ads);
    assert!(w2.applying(forget(&original.store_id)).is_err());
    let forgotten = w.applying(forget(&original.store_id)).unwrap();
    assert!(forgotten.saved_logins().is_empty());
    assert!(!forgotten.encoded().contains(&original.store_id));
    assert!(forgotten
        .applying(add("gmail", saved(&original.store_id)))
        .is_err());
    let fresh = forgotten
        .applying(add(
            "gmail",
            AccountChoice::Create {
                label: original.account_name.clone(),
            },
        ))
        .unwrap();
    assert_ne!(
        fresh
            .snapshot()
            .unwrap()
            .connections
            .last()
            .unwrap()
            .store_id,
        original.store_id
    );
}

#[test]
fn imports_and_sync_cannot_reactivate_a_saved_login_by_id_or_label() {
    let w = Workspace::daily_services(catalog()).unwrap();
    let old = w.snapshot().unwrap().connections[2].clone();
    let removed = remove(&w, &old.id);
    let config = w.export_config(false).unwrap();
    for restored in [
        removed.import_config(config.clone()).unwrap(),
        removed.merge_synced(config.clone()).unwrap(),
    ] {
        let before = restored.snapshot().unwrap().connections;
        assert_ne!(before[2].store_id, old.store_id);
        assert_eq!(restored.saved_logins().len(), 1);
        let explicit = restored
            .applying(add("gmail", saved(&old.store_id)))
            .unwrap();
        let after = explicit.snapshot().unwrap().connections;
        assert_eq!(after.last().unwrap().store_id, old.store_id);
        assert_ne!(after.last().unwrap().account_id, old.account_id);
        assert_ne!(after.last().unwrap().account_label, after[2].account_label);
        assert_eq!(after[2].store_id, before[2].store_id);
    }
    let mut switched: Value = serde_json::from_str(&config).unwrap();
    switched["services"][2]["catalogId"] = json!("slack");
    let changed = w.import_config(switched.to_string()).unwrap();
    assert_ne!(
        changed.snapshot().unwrap().connections[2].store_id,
        old.store_id
    );
    assert_eq!(changed.saved_logins()[0].store_id, old.store_id);
    assert!(changed
        .applying(add("gcal", AccountChoice::Share { id: old.account_id }))
        .is_err());
}

#[test]
fn legacy_starter_is_a_recovery_candidate_only_with_matching_provenance() {
    let w = Workspace::daily_services(catalog()).unwrap();
    let old = w.snapshot().unwrap().connections[2].clone();
    let mut envelope: Value = serde_json::from_str(&remove(&w, &old.id).encoded()).unwrap();
    envelope.as_object_mut().unwrap().remove("saved_logins");
    envelope["stores"]["personal"] = json!(old.store_id);
    envelope["stores"]["work"] = json!(uuid::Uuid::new_v4().to_string());
    let checked = Workspace::restore(envelope.to_string(), catalog()).unwrap();
    assert_eq!(checked.saved_logins().len(), 1);
    let login = &checked.saved_logins()[0];
    assert!(login.recovery);
    assert_eq!(login.label, "Google account 2");
    assert_eq!(login.store_id, old.store_id);
    assert_eq!(checked.snapshot().unwrap().connections.len(), 5);
    let again = Workspace::restore(checked.encoded(), catalog()).unwrap();
    assert_eq!(again.saved_logins().len(), 1);
    // The older Mac app ignores the new field when it rewrites the envelope.
    let mut rollback: Value = serde_json::from_str(&again.encoded()).unwrap();
    rollback.as_object_mut().unwrap().remove("saved_logins");
    let recovered = Workspace::restore(rollback.to_string(), catalog()).unwrap();
    assert_eq!(recovered.saved_logins()[0].store_id, old.store_id);
    let used = recovered
        .applying(add("gmail", saved(&old.store_id)))
        .unwrap();
    let restored = used.snapshot().unwrap().connections.pop().unwrap();
    assert_eq!(restored.account_id, old.account_id);
    assert_eq!(restored.store_id, old.store_id);
    assert!(Workspace::restore(used.encoded(), catalog())
        .unwrap()
        .saved_logins()
        .is_empty());
    let forgotten = again.applying(forget(&old.store_id)).unwrap();
    assert!(!forgotten.encoded().contains(&old.store_id));
    assert!(Workspace::restore(forgotten.encoded(), catalog())
        .unwrap()
        .saved_logins()
        .is_empty());
    let mut bad = envelope.clone();
    bad["stores"]["personal"] = bad["stores"]["studio"].clone();
    assert!(Workspace::restore(bad.to_string(), catalog()).is_err());
    for s in envelope["config"]["services"].as_array_mut().unwrap() {
        if s["accountId"] == "studio" {
            s["catalogId"] = json!("x");
        }
    }
    assert!(Workspace::restore(envelope.to_string(), catalog())
        .unwrap()
        .saved_logins()
        .is_empty());
}

#[test]
fn custom_sites_never_supply_a_reusable_provider_login() {
    let w = Workspace::empty_workspace(catalog())
        .unwrap()
        .applying(add(
            "__custom",
            AccountChoice::Create {
                label: "Website".into(),
            },
        ))
        .unwrap();
    let new = w.snapshot().unwrap().connections.pop().unwrap();
    let again = w.import_config(w.export_config(false).unwrap()).unwrap();
    assert_eq!(
        again.snapshot().unwrap().connections[0].store_id,
        new.store_id
    );
    let removed = remove(&again, &new.id);
    assert!(removed.saved_logins().is_empty());
    assert!(!removed.encoded().contains(&new.store_id));
}

#[test]
fn imported_addresses_cannot_borrow_a_catalog_provider_by_name() {
    let empty = Workspace::empty_workspace(catalog()).unwrap();
    let fixture = empty
        .applying(add(
            "gmail",
            AccountChoice::Create {
                label: "Work".into(),
            },
        ))
        .unwrap();
    let mut config: Value = serde_json::from_str(&fixture.export_config(false).unwrap()).unwrap();
    for (address, eligible) in [
        ("https://example.test/inbox?view=1", true),
        ("https://example.test:443/mail", true),
        ("https://example.test.invalid/", false),
        ("https://unrelated.test/", false),
        ("http://example.test/", false),
        ("https://example.test:8443/", false),
        ("https://person@example.test/", false),
        ("not a URL", false),
    ] {
        config["services"][0]["url"] = json!(address);
        let w = empty.import_config(config.to_string()).unwrap();
        let state = w.snapshot().unwrap();
        let source = &state.connections[0];
        assert_eq!(source.start_url, address);
        assert_eq!(state.accounts[0].can_reuse, eligible, "{address}");
        let share = AccountChoice::Share {
            id: source.account_id.clone(),
        };
        assert_eq!(
            w.applying(add("gcal", share)).is_ok(),
            eligible,
            "{address}"
        );
        assert_eq!(
            remove(&w, &source.id).saved_logins().len(),
            usize::from(eligible),
            "{address}"
        );
    }
}
