//! Management of RW Pass registrations inside the unlocked encrypted vault.
use crate::{
    error::{Error, Result},
    vault::Vault,
};
use serde_json::{json, Value};

pub(crate) const KEY_PREFIX: &str = "RWPass.Browser.Key.";

fn valid_id(id: &str) -> bool {
    !id.is_empty() && id.len() <= 128 && !id.chars().any(char::is_control)
}

pub(crate) fn list(vault: &Vault) -> Value {
    // List names only, including malformed owned payloads so they can be revoked.
    // Never serialize identification keys or another application's namespace.
    let mut ids: Vec<&str> = vault
        .db
        .meta
        .custom_data
        .keys()
        .filter_map(|field| field.strip_prefix(KEY_PREFIX))
        .filter(|id| valid_id(id))
        .collect();
    ids.sort_unstable();
    json!({"connections":ids.into_iter().map(|id|json!({"id":id})).collect::<Vec<_>>()})
}

pub(crate) fn remove(vault: &mut Vault, id: &str) -> Result<()> {
    if !valid_id(id) {
        return Err(Error::new(
            "invalid_request",
            "Invalid browser connection name",
        ));
    }
    let field = format!("{KEY_PREFIX}{id}");
    if vault.db.meta.custom_data.remove(&field).is_none() {
        return Err(Error::new("not_found", "Browser connection not found"));
    }
    vault.browser.pending.clear();
    vault.dirty = true;
    Ok(())
}
