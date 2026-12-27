//! Inactive website profiles are local to this Mac. They never travel in exports or sync.
use super::*;

#[derive(Clone, Serialize, Deserialize, uniffi::Record)]
pub struct SavedLogin {
    pub account_id: String,
    pub store_id: String,
    pub label: String,
    pub provider: String,
    pub block_ads: Option<bool>,
    pub recovery: bool,
}

impl Profile {
    // A legacy mapping alone doesn't identify the provider. Only offer the missing
    // half of a known starter pair and ask before opening it, even on this Mac.
    pub(super) fn find_starter_login(&mut self, catalog: &Catalog) -> Result<()> {
        if !catalog.get("gmail").is_some_and(|e| e.provider == "google") {
            return Ok(());
        }
        let accounts = array(&self.config, "accounts")?;
        for (missing, other, label) in [
            ("personal", "studio", "Google account 2"),
            ("studio", "personal", "Google account 1"),
        ] {
            if accounts.iter().any(|a| a["id"] == missing)
                || !accounts.iter().any(|a| {
                    a["id"] == other
                        && a["provider"] == "google"
                        && a["partition"] == format!("persist:acct-{other}")
                })
                || !array(&self.config, "services")?.iter().any(|s| {
                    let product = s["catalogId"].as_str().unwrap_or_default();
                    matches!(product, "gmail" | "gcal")
                        && s["id"] == format!("probe-{product}-{other}")
                        && s["accountId"] == other
                        && catalog.get(product).is_some_and(|entry| {
                            entry.provider == "google" && matches_origin(s, entry)
                        })
                })
            {
                continue;
            }
            // Build 3 rewrites the envelope without saved_logins. Keep its original
            // mapping until the user explicitly uses or forgets the candidate.
            if let Some(store_id) = self.stores.get(missing) {
                if self
                    .saved_logins
                    .iter()
                    .any(|s| s.recovery && s.account_id == missing && s.store_id == *store_id)
                {
                    continue;
                }
                self.saved_logins.push(SavedLogin {
                    account_id: missing.into(),
                    store_id: store_id.clone(),
                    label: label.into(),
                    provider: "google".into(),
                    block_ads: None,
                    recovery: true,
                });
            }
        }
        Ok(())
    }

    pub(super) fn take_login(&mut self, store: &str) -> Result<SavedLogin> {
        let index = self
            .saved_logins
            .iter()
            .position(|a| a.store_id == store)
            .ok_or_else(|| invalid("This saved login is no longer available"))?;
        let login = self.saved_logins.remove(index);
        if login.recovery && self.stores.get(&login.account_id) == Some(&login.store_id) {
            self.stores.remove(&login.account_id);
        }
        Ok(login)
    }
}

impl Workspace {
    pub(super) fn retain_login(&self, profile: &mut Profile, account: &Value) -> Result<()> {
        let id = field(account, "id")?;
        let summary = &self.accounts[id];
        if !summary.can_reuse {
            return Ok(());
        }
        profile.saved_logins.push(SavedLogin {
            account_id: id.into(),
            label: field(account, "label")?.into(),
            store_id: self.profile.stores[id].clone(),
            provider: summary.provider.clone(),
            block_ads: account["blockAds"].as_bool(),
            recovery: false,
        });
        Ok(())
    }

    // Imports never reattach inactive stores by a coincidentally matching ID.
    // An existing active binding also needs a matching provider and catalog.
    pub(super) fn import_logins(&self, profile: &mut Profile) -> Result<()> {
        profile.saved_logins = self.profile.saved_logins.clone();
        let mut retained = HashSet::new();
        let old_sites = account_sites(&self.profile.config, &self.catalog)?;
        let new_sites = account_sites(&profile.config, &self.catalog)?;
        for a in array(&profile.config, "accounts")? {
            let id = field(a, "id")?;
            let sites = new_sites.get(id);
            let incoming = a["provider"]
                .as_str()
                .or_else(|| sites?.first().map(|site| site.0))
                .unwrap_or("custom");
            let same = self.accounts.get(id).is_some_and(|old| {
                // A legacy group can contain several providers. Preserve an unchanged
                // re-import, but never expand that group to additional sites.
                let same_sites = old_sites.get(id) == sites;
                let compatible = incoming != "custom"
                    && [old_sites.get(id), sites]
                        .into_iter()
                        .flatten()
                        .flatten()
                        .all(|site| site.0 == incoming && site.2.is_empty());
                old.provider == incoming && (same_sites || (old.can_reuse && compatible))
            });
            let store = if same {
                retained.insert(id);
                self.profile.stores[id].clone()
            } else {
                uid()
            };
            profile.stores.insert(id.into(), store);
        }
        let retired = array(&self.profile.config, "accounts")?
            .iter()
            .filter(|a| !retained.contains(a["id"].as_str().unwrap_or_default()))
            .collect::<Vec<_>>();
        for old in retired {
            self.retain_login(profile, old)?;
        }
        Ok(())
    }
}

type Site<'a> = (&'a str, &'a str, &'a str);
fn account_sites<'a>(
    config: &'a Value,
    catalog: &'a Catalog,
) -> Result<HashMap<&'a str, Vec<Site<'a>>>> {
    let mut groups = HashMap::<_, Vec<_>>::new();
    for service in array(config, "services")? {
        let product = field(service, "catalogId")?;
        let provider = catalog
            .get(product)
            .map_or("custom", |e| e.provider.as_str());
        let address = service["url"].as_str().unwrap_or_default();
        groups
            .entry(field(service, "accountId")?)
            .or_default()
            .push((provider, product, address));
    }
    for sites in groups.values_mut() {
        sites.sort_unstable();
    }
    Ok(groups)
}

// A v5 import can give a catalog ID a custom start address. A provider label
// alone is not proof that a website belongs to the provider's login group.
fn matches_origin(service: &Value, entry: &Entry) -> bool {
    if service["url"].is_null() {
        return true;
    }
    let Some(start) = service["url"]
        .as_str()
        .and_then(|s| url::Url::parse(s).ok())
    else {
        return false;
    };
    start.scheme() == "https"
        && start.username().is_empty()
        && start.password().is_none()
        && url::Url::parse(&entry.url).is_ok_and(|base| base.origin() == start.origin())
}

// Keep the add sheet, the remove prompt and actual login reuse in agreement.
// Older imports sometimes only specify a provider via the catalog service.
pub(super) fn account_summaries(
    config: &Value,
    catalog: &Catalog,
) -> Result<HashMap<String, WorkspaceAccount>> {
    let accounts = array(config, "accounts")?;
    let mut labels = account_labels(accounts)?;
    let mut inferred = HashMap::new();
    let mut isolated = HashSet::new();
    for s in array(config, "services")? {
        let id = field(s, "accountId")?;
        let Some(entry) = catalog.get(field(s, "catalogId")?) else {
            isolated.insert(id);
            continue;
        };
        let first = inferred.entry(id).or_insert(entry.provider.as_str());
        if *first != entry.provider || !matches_origin(s, entry) {
            isolated.insert(id);
        }
    }
    let mut summaries = HashMap::with_capacity(accounts.len());
    for a in accounts {
        let id = field(a, "id")?;
        let product = inferred.get(id).copied();
        let provider = a["provider"].as_str().or(product).unwrap_or("custom");
        let can_reuse = provider != "custom"
            && product == Some(provider)
            && !isolated.contains(id)
            && !field(a, "label")?.trim().is_empty();
        summaries.insert(
            id.into(),
            WorkspaceAccount {
                id: id.into(),
                label: labels
                    .remove(id)
                    .ok_or_else(|| invalid("Missing account label"))?,
                provider: provider.into(),
                can_reuse,
            },
        );
    }
    Ok(summaries)
}

// Disambiguate repeated labels once per immutable workspace, independent of rail order.
fn account_labels(accounts: &[Value]) -> Result<HashMap<String, String>> {
    let mut groups: HashMap<String, Vec<(&str, &str)>> = HashMap::new();
    for a in accounts {
        let label = field(a, "label")?;
        groups
            .entry(label.trim().to_lowercase())
            .or_default()
            .push((field(a, "id")?, label));
    }
    let mut labels = HashMap::with_capacity(accounts.len());
    for values in groups.values_mut() {
        values.sort_unstable();
    }
    for values in groups.values() {
        for (index, &(id, name)) in values.iter().enumerate() {
            let mut label = name.to_owned();
            if values.len() > 1 {
                label = format!("{name} ({})", index + 1);
                while groups.contains_key(&label.trim().to_lowercase()) {
                    label.push('·');
                }
            }
            labels.insert(id.into(), label);
        }
    }
    Ok(labels)
}
