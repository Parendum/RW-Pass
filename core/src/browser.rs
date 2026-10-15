//! Original approved, vault-bound subset of the KeePassXC-Browser protocol.
use crate::{browser_connections::KEY_PREFIX, otp, storage, vault::Vault};
use base64::{engine::general_purpose::STANDARD, Engine as _};
use keepass::db::{fields, CustomDataItem, CustomDataValue, EntryId, EntryRef, GroupId, Times};
use serde::Deserialize;
use serde_json::{json, Value};
use std::{
    collections::HashMap,
    time::{Duration, Instant},
};
use uuid::Uuid;
use zeroize::{Zeroize, ZeroizeOnDrop, Zeroizing};

const VERSION: &str = "2.6.6";
const SUBMIT: &str = "RWPass.Browser.SubmitOrigin";
const TTL: Duration = Duration::from_secs(90);
type Outcome<T> = std::result::Result<T, (u8, &'static str)>;

#[derive(Clone, Deserialize, Zeroize, ZeroizeOnDrop)]
struct Association {
    id: String,
    key: String,
}
pub(crate) struct Pending {
    request: Value,
    association: Option<Association>,
    candidates: Vec<EntryId>,
    issued: Instant,
}
impl Drop for Pending {
    fn drop(&mut self) {
        crate::wipe(&mut self.request);
    }
}
#[derive(Default)]
pub(crate) struct State {
    pub(crate) pending: HashMap<String, Pending>,
}

fn text<'a>(value: &'a Value, name: &str, max: usize) -> Outcome<&'a str> {
    value
        .get(name)
        .and_then(Value::as_str)
        .filter(|s| s.len() <= max && !s.contains('\0'))
        .ok_or((12, "Invalid browser request field"))
}
fn optional<'a>(value: &'a Value, name: &str, max: usize) -> Outcome<Option<&'a str>> {
    if value.get(name).is_none() {
        Ok(None)
    } else {
        text(value, name, max).map(Some)
    }
}
fn action(request: &Value) -> &str {
    request
        .get("action")
        .and_then(Value::as_str)
        .filter(|s| s.len() <= 64)
        .unwrap_or("")
}
fn error(action: &str, code: u8, message: &str) -> Value {
    json!({"response":{"action":action,"version":VERSION,"success":"false","errorCode":code,"error":message}})
}
fn success(vault: &Vault, action: &str, fields: Value) -> Value {
    let mut response =
        json!({"action":action,"version":VERSION,"success":"true","hash":hash(vault)});
    if let Value::Object(fields) = fields {
        response.as_object_mut().unwrap().extend(fields);
    }
    Value::Object(serde_json::Map::from_iter([("response".into(), response)]))
}
pub fn locked(request: &Value) -> Value {
    error(
        action(request.get("request").unwrap_or(request)),
        1,
        "Database not opened",
    )
}
fn hash(vault: &Vault) -> String {
    storage::hash(vault.db.root().id().uuid().simple().to_string().as_bytes())
}
fn canonical_key(key: &str) -> Outcome<String> {
    let decoded = STANDARD
        .decode(key)
        .map_err(|_| (8, "Invalid browser identification key"))?;
    if decoded.len() != 32 {
        return Err((8, "Invalid browser identification key"));
    }
    Ok(STANDARD.encode(decoded))
}
fn valid_association(vault: &Vault, association: &Association) -> Outcome<()> {
    if association.id.is_empty()
        || association.id.len() > 128
        || association.id.chars().any(char::is_control)
    {
        return Err((8, "Browser association failed"));
    }
    let key = canonical_key(&association.key)?;
    let stored = vault
        .db
        .meta
        .custom_data
        .get(&format!("{KEY_PREFIX}{}", association.id))
        .and_then(|item| item.value.as_ref());
    if !matches!(stored,Some(CustomDataValue::String(value)) if value==&format!("v1:{key}")) {
        return Err((8, "Browser association failed"));
    }
    Ok(())
}
fn association(vault: &Vault, outer: &Value, request: &Value) -> Outcome<Association> {
    let association: Association =
        serde_json::from_value(outer.get("association").cloned().unwrap_or(Value::Null))
            .map_err(|_| (8, "Browser association required"))?;
    valid_association(vault, &association)?;
    if let Some(id) = optional(request, "id", 128)? {
        if !id.is_empty() && id != association.id {
            return Err((8, "Browser association mismatch"));
        }
    }
    if let Some(keys) = request.get("keys") {
        let keys = keys
            .as_array()
            .filter(|keys| keys.len() <= 64)
            .ok_or((8, "Invalid browser association list"))?;
        if !keys.iter().any(|key| {
            key.get("id").and_then(Value::as_str) == Some(&association.id)
                && key
                    .get("key")
                    .and_then(Value::as_str)
                    .is_some_and(|key| canonical_key(key).is_ok_and(|key| key == association.key))
        }) {
            return Err((8, "Browser association mismatch"));
        }
    }
    Ok(association)
}
fn origin(text: &str) -> Outcome<String> {
    let url =
        url::Url::parse(text).map_err(|_| (14, "A valid HTTP or HTTPS origin is required"))?;
    if !matches!(url.scheme(), "http" | "https")
        || url.host_str().is_none()
        || !url.username().is_empty()
        || url.password().is_some()
    {
        return Err((14, "A valid HTTP or HTTPS origin is required"));
    }
    Ok(url.origin().ascii_serialization())
}
fn origins(request: &Value) -> Outcome<(String, String)> {
    let site = origin(text(request, "url", 8192)?)?;
    let submit = match optional(request, "submitUrl", 8192)? {
        None | Some("") => site.clone(),
        Some(url) => origin(url)?,
    };
    Ok((site, submit))
}

fn stored_url(text: &str) -> Option<url::Url> {
    // Stored URLs may omit their scheme. Browser requests remain strict HTTP(S)
    // URLs, and wildcard/reference syntax must not silently become a site match.
    if text.len() > 8192
        || text.chars().any(char::is_control)
        || text.contains(['*', '{', '}', '"'])
    {
        return None;
    }
    let text = text.trim();
    let normalized = if text.contains("://") {
        text.to_owned()
    } else if text.starts_with("//") {
        format!("https:{text}")
    } else {
        format!("https://{text}")
    };
    let origin = origin(&normalized).ok()?;
    url::Url::parse(&origin).ok()
}

fn same_site(saved: &url::Url, requested: &url::Url) -> bool {
    if saved.scheme() != requested.scheme()
        || saved.port_or_known_default() != requested.port_or_known_default()
    {
        return false;
    }
    if saved.host() == requested.host() {
        return true;
    }
    let (Some(url::Host::Domain(saved)), Some(url::Host::Domain(requested))) =
        (saved.host(), requested.host())
    else {
        return false; // IP addresses only match exactly.
    };
    let valid_labels = |host: &str| {
        let host = host.strip_suffix('.').unwrap_or(host);
        host.len() <= 253
            && host.split('.').all(|label| {
                !label.is_empty()
                    && label.len() <= 63
                    && !label.starts_with('-')
                    && !label.ends_with('-')
                    && label
                        .bytes()
                        .all(|byte| byte.is_ascii_alphanumeric() || byte == b'-')
            })
    };
    if !valid_labels(saved) || !valid_labels(requested) {
        return false;
    }
    // Use the offline list's ICANN and PRIVATE rules. Unknown suffixes,
    // single-label names and public-suffix-only hosts cannot broaden a match.
    let saved = psl::domain(saved.as_bytes()).filter(|domain| domain.suffix().is_known());
    let requested = psl::domain(requested.as_bytes()).filter(|domain| domain.suffix().is_known());
    match (saved, requested) {
        (Some(saved), Some(requested)) => saved == requested,
        _ => false,
    }
}

fn matching_origin(entry: &EntryRef<'_>, site: &str) -> Option<String> {
    let requested = url::Url::parse(site).ok()?;
    let matches = |value: &str| stored_url(value).filter(|url| same_site(url, &requested));
    if let Some(url) = entry.get_url().and_then(matches) {
        return Some(url.origin().ascii_serialization());
    }
    // KeePassXC/KeePass2Android additional URL fields use this exact prefix.
    // Prefer a stable field order when more than one additional URL matches.
    entry
        .fields
        .iter()
        .filter(|(name, _)| name.starts_with("KP2A_URL"))
        .filter_map(|(name, value)| matches(value.as_str()).map(|url| (name, url)))
        .min_by(|(first, _), (second, _)| first.cmp(second))
        .map(|(_, url)| url.origin().ascii_serialization())
}

fn hidden(item: Option<&CustomDataItem>) -> bool {
    match item.and_then(|item| item.value.as_ref()) {
        Some(CustomDataValue::String(value)) => value == "true",
        // The dependency heuristically decodes base64-looking XML custom data.
        // These bytes serialize back to the exact upstream flag text "true".
        Some(CustomDataValue::Binary(value)) => value == &[0xb6, 0xbb, 0x9e],
        None => false,
    }
}
fn group_safe(vault: &Vault, id: GroupId) -> bool {
    let mut group = Some(id);
    for _ in 0..=vault.db.num_groups() {
        let Some(id) = group else { return true };
        if vault.db.meta.recyclebin_uuid == Some(id.uuid())
            || vault.db.meta.entry_templates_group == Some(id.uuid())
        {
            return false;
        }
        let Some(current) = vault.db.group(id) else {
            return false;
        };
        if hidden(current.custom_data.get("BrowserHideEntry")) {
            return false;
        }
        group = current.parent().map(|parent| parent.id());
    }
    false
}
fn eligible(vault: &Vault, entry: &EntryRef<'_>) -> bool {
    group_safe(vault, entry.parent().id())
        && !(entry.times.expires.unwrap_or(false)
            && entry
                .times
                .expiry
                .is_some_and(|expiry| expiry <= Times::now()))
        && !hidden(entry.custom_data.get("BrowserHideEntry"))
}
fn matches(vault: &Vault, id: EntryId, site: &str, submit: &str) -> bool {
    let Some(entry) = vault.db.entry(id) else {
        return false;
    };
    if !eligible(vault, &entry) || matching_origin(&entry, site).is_none() {
        return false;
    }
    match entry.get(SUBMIT) {
        None => site == submit,
        Some(stored) => origin(stored).is_ok_and(|stored| stored == submit),
    }
}
fn uuid(text: &str) -> Outcome<Uuid> {
    Uuid::parse_str(text).map_err(|_| (18, "Invalid entry or group UUID"))
}
fn summary(vault: &Vault, id: EntryId, site: Option<&str>) -> Value {
    let entry = vault.db.entry(id).unwrap();
    let safe = |text: &str| text.chars().take(256).collect::<String>();
    let saved_origin = match site {
        Some(site) => matching_origin(&entry, site),
        None => entry
            .get_url()
            .and_then(stored_url)
            .map(|url| url.origin().ascii_serialization()),
    };
    json!({"id":id.to_string(),"title":safe(entry.get_title().unwrap_or("")),"username":safe(entry.get_username().unwrap_or("")),
        "url":saved_origin.unwrap_or_default(),"has_totp":otp::from_entry(&entry).is_ok_and(|config|config.is_some())})
}
fn groups(vault: &Vault, id: GroupId, depth: usize) -> Outcome<Value> {
    if depth > 64 {
        return Err((16, "Group tree is too deep"));
    }
    let group = vault.db.group(id).ok_or((16, "Group not found"))?;
    let children = group
        .group_ids()
        .filter(|id| group_safe(vault, *id))
        .map(|id| groups(vault, id, depth + 1))
        .collect::<Outcome<Vec<_>>>()?;
    Ok(json!({"name":group.name,"uuid":id.uuid().simple().to_string(),"children":children}))
}
fn pending(
    vault: &mut Vault,
    request: &Value,
    association: Option<Association>,
    kind: &str,
    candidates: Vec<EntryId>,
    fields: Value,
) -> Outcome<Value> {
    vault
        .browser
        .pending
        .retain(|_, pending| pending.issued.elapsed() < TTL);
    if vault.browser.pending.len() >= 16 {
        return Err((6, "Too many pending browser approvals"));
    }
    let mut bytes = [0u8; 32];
    getrandom::fill(&mut bytes).map_err(|_| (6, "Approval unavailable"))?;
    let token = hex::encode(bytes);
    let mut approval = json!({"token":token,"kind":kind,"action":action(request),"database_name":vault.db.meta.database_name.as_deref().unwrap_or(&vault.db.root().name)});
    approval
        .as_object_mut()
        .unwrap()
        .extend(fields.as_object().unwrap().clone());
    vault.browser.pending.insert(
        token,
        Pending {
            request: request.clone(),
            association,
            candidates,
            issued: Instant::now(),
        },
    );
    Ok(json!({"approval":approval}))
}
pub fn request(vault: &mut Vault, outer: &Value) -> Value {
    let request = outer.get("request").unwrap_or(&Value::Null);
    let action = action(request);
    match request_inner(vault, outer, request) {
        Ok(value) => value,
        Err((code, message)) => error(action, code, message),
    }
}
// The extension chooses among all matching entries. Pairing authorizes this
// bounded lookup; no credential-bearing pending approval is created.
fn login_response(vault: &Vault, association: &Association, candidates: &[EntryId]) -> Value {
    let mut entries = crate::SensitiveJson(Value::Array(Vec::new()));
    for id in candidates {
        let entry = vault.db.entry(*id).unwrap();
        let mut response = crate::SensitiveJson(
            json!({"login":entry.get_username().unwrap_or(""),"password":entry.get_password().unwrap_or(""),"name":entry.get_title().unwrap_or(""),
                    "uuid":id.uuid().simple().to_string(),"group":entry.parent().name,"groupUuid":entry.parent().id().uuid().simple().to_string(),"expired":"false"}),
        );
        if let Ok(Some(config)) = otp::from_entry(&entry) {
            if let Ok(now) = otp::now() {
                if let Ok(mut code) = config.code(now) {
                    response
                        .0
                        .as_object_mut()
                        .unwrap()
                        .insert("totp".into(), code["code"].take());
                    crate::wipe(&mut code);
                }
            }
        }
        entries.0.as_array_mut().unwrap().push(response.0.take());
    }
    let mut fields = crate::SensitiveJson(json!({
        "count": entries.0.as_array().unwrap().len(), "id": association.id,
        "entries": entries.0.take()
    }));
    success(vault, "get-logins", fields.0.take())
}

fn request_inner(vault: &mut Vault, outer: &Value, request: &Value) -> Outcome<Value> {
    let size = Zeroizing::new(request.to_string());
    if !request.is_object() || size.len() > 65536 {
        return Err((12, "Browser request is too large or malformed"));
    }
    let action = text(request, "action", 64)?;
    if action == "get-databasehash" {
        return Ok(success(vault, action, json!({})));
    }
    if vault.dirty {
        return Err((
            6,
            "Save pending vault changes before using browser integration",
        ));
    }
    if action == "associate" {
        canonical_key(text(request, "key", 128)?)?;
        canonical_key(text(request, "idKey", 128)?)?;
        return pending(vault, request, None, "associate", vec![], json!({}));
    }
    if action == "test-associate" {
        let association = Association {
            id: text(request, "id", 128)?.into(),
            key: canonical_key(text(request, "key", 128)?)?,
        };
        valid_association(vault, &association)?;
        return Ok(success(vault, action, json!({"id":association.id})));
    }
    if !matches!(
        action,
        "get-logins" | "set-login" | "get-totp" | "get-database-groups" | "create-new-group"
    ) {
        return Err((12, "Browser action is not supported"));
    }
    let association = association(vault, outer, request)?;
    match action {
        "get-database-groups" => Ok(success(
            vault,
            action,
            json!({"groups":{"groups":[groups(vault,vault.db.root().id(),0)?]}}),
        )),
        "get-logins" => {
            let (site, submit) = origins(request)?;
            let mut candidates: Vec<_> = vault
                .db
                .iter_all_entries()
                .map(|entry| entry.id())
                .filter(|id| matches(vault, *id, &site, &submit))
                .collect();
            candidates.sort_by_key(|id| id.to_string());
            candidates.truncate(100);
            if candidates.is_empty() {
                return Err((15, "No matching logins found"));
            }
            Ok(login_response(vault, &association, &candidates))
        }
        "set-login" => {
            let (site, submit) = origins(request)?;
            text(request, "login", 4096)?;
            text(request, "password", 16384)?;
            let mut candidates = Vec::new();
            if let Some(id) = optional(request, "uuid", 64)?.filter(|id| !id.is_empty()) {
                let id = EntryId::from_uuid(uuid(id)?);
                if !matches(vault, id, &site, &submit) {
                    return Err((15, "Update entry does not match the requested origins"));
                }
                candidates.push(id);
            }
            let requested_group = optional(request, "groupUuid", 64)?
                .filter(|id| !id.is_empty())
                .map(uuid)
                .transpose()?
                .map(GroupId::from_uuid)
                .unwrap_or(vault.db.root().id());
            if !group_safe(vault, requested_group) {
                return Err((17, "Destination group is unavailable"));
            }
            let group = candidates
                .first()
                .map(|id| vault.db.entry(*id).unwrap().parent().id())
                .unwrap_or(requested_group);
            let group_name = vault.db.group(group).unwrap().name.clone();
            let summaries: Vec<_> = candidates
                .iter()
                .map(|id| summary(vault, *id, Some(&site)))
                .collect();
            let title = if let Some(id) = candidates.first() {
                vault
                    .db
                    .entry(*id)
                    .unwrap()
                    .get_title()
                    .unwrap_or("")
                    .to_owned()
            } else {
                optional(request, "title", 1024)?
                    .unwrap_or(&site)
                    .to_owned()
            };
            pending(
                vault,
                request,
                Some(association),
                "save",
                candidates,
                json!({"origin":site,"submit_origin":submit,
                "username":text(request,"login",4096)?,"title":title,"update":!summaries.is_empty(),"entries":summaries,
                "group_id":group.to_string(),"group_name":group_name}),
            )
        }
        "get-totp" => {
            let id = EntryId::from_uuid(uuid(text(request, "uuid", 64)?)?);
            let entry = vault
                .db
                .entry(id)
                .filter(|entry| eligible(vault, entry))
                .ok_or((18, "OTP entry is unavailable"))?;
            otp::from_entry(&entry)
                .map_err(|_| (18, "OTP configuration is unavailable"))?
                .ok_or((18, "OTP configuration is unavailable"))?;
            pending(
                vault,
                request,
                Some(association),
                "totp",
                vec![id],
                json!({"entries":[summary(vault,id,None)]}),
            )
        }
        "create-new-group" => {
            let name = text(request, "groupName", 1024)?;
            validate_group_path(name)?;
            pending(
                vault,
                request,
                Some(association),
                "create_group",
                vec![],
                json!({"group_name":name}),
            )
        }
        _ => Err((12, "Browser action is not supported")),
    }
}
fn validate_group_path(name: &str) -> Outcome<Vec<&str>> {
    let parts: Vec<_> = name.split('/').collect();
    if parts.len() > 32
        || parts.iter().any(|part| {
            part.trim().is_empty()
                || matches!(*part, "." | "..")
                || part.len() > 256
                || part.chars().any(char::is_control)
        })
    {
        return Err((17, "Invalid group name or path"));
    }
    Ok(parts)
}
pub fn complete(vault: &mut Vault, outer: &Value) -> Value {
    let token = match text(outer, "token", 128) {
        Ok(token) => token,
        Err(_) => return error("", 6, "Approval token is invalid or expired"),
    };
    let Some(pending) = vault.browser.pending.remove(token) else {
        return error("", 6, "Approval token is invalid or expired");
    };
    let action = action(&pending.request);
    if pending.issued.elapsed() >= TTL {
        return error(action, 6, "Approval token is invalid or expired");
    }
    if outer.get("approved").and_then(Value::as_bool) != Some(true) {
        return error(action, 6, "Action cancelled or denied");
    }
    if vault.dirty {
        return error(action, 6, "Vault changed while approval was pending");
    }
    match complete_inner(vault, outer, &pending) {
        Ok(value) => value,
        Err((code, message)) => error(action, code, message),
    }
}
fn save(vault: &mut Vault) -> Outcome<()> {
    vault.browser.pending.clear();
    vault.dirty = true;
    vault.save().map_err(|error| {
        if error.code == "conflict" {
            (
                6,
                "Vault changed on disk; encrypted save was not acknowledged",
            )
        } else {
            (
                6,
                "Encrypted save failed; authorized changes remain in the app",
            )
        }
    })
}
fn complete_inner(vault: &mut Vault, outer: &Value, pending: &Pending) -> Outcome<Value> {
    let request = &pending.request;
    let action = action(request);
    if action == "associate" {
        let name = optional(outer, "name", 128)?.unwrap_or("Browser").trim();
        if name.is_empty() || name.chars().any(char::is_control) {
            return Err((6, "A unique pairing name is required"));
        }
        let key = format!("v1:{}", canonical_key(text(request, "idKey", 128)?)?);
        let field = format!("{KEY_PREFIX}{name}");
        if let Some(item) = vault.db.meta.custom_data.get(&field) {
            if !matches!(&item.value,Some(CustomDataValue::String(value)) if value==&key) {
                return Err((6, "Pairing name already exists. Remove the old connection in Settings → Browser or choose another name"));
            }
        } else {
            vault.db.meta.custom_data.insert(
                field,
                CustomDataItem {
                    value: Some(CustomDataValue::String(key)),
                    last_modification_time: Some(Times::now()),
                },
            );
            save(vault)?;
        }
        return Ok(success(vault, action, json!({"id":name})));
    }
    let association = pending
        .association
        .as_ref()
        .ok_or((8, "Browser association required"))?;
    valid_association(vault, association)?;
    match action {
        "get-totp" => {
            let id = *pending
                .candidates
                .first()
                .ok_or((18, "OTP entry is unavailable"))?;
            let entry = vault
                .db
                .entry(id)
                .filter(|entry| eligible(vault, entry))
                .ok_or((18, "OTP entry is unavailable"))?;
            let config = otp::from_entry(&entry)
                .map_err(|_| (18, "OTP configuration is unavailable"))?
                .ok_or((18, "OTP configuration is unavailable"))?;
            let mut code = config
                .code(otp::now().map_err(|_| (18, "OTP clock unavailable"))?)
                .map_err(|_| (18, "OTP code unavailable"))?;
            let mut fields = json!({});
            fields["totp"] = code["code"].take();
            crate::wipe(&mut code);
            Ok(success(vault, action, fields))
        }
        "set-login" => {
            let (site, submit) = origins(request)?;
            let login = text(request, "login", 4096)?;
            let password = text(request, "password", 16384)?;
            let title = optional(outer, "title", 1024)?
                .or(optional(request, "title", 1024)?)
                .unwrap_or(&site);
            let id = if let Some(id) = pending.candidates.first() {
                if !matches(vault, *id, &site, &submit) {
                    return Err((6, "Update entry is no longer eligible"));
                }
                let mut entry = vault.db.entry_mut(*id).unwrap();
                let mut tracked = entry.track_changes();
                tracked.set_protected(fields::USERNAME, login);
                tracked.set_protected(fields::PASSWORD, password);
                if outer.get("title").is_some() {
                    tracked.set_protected(fields::TITLE, title);
                }
                tracked.set_protected(SUBMIT, submit);
                *id
            } else {
                let group = optional(outer, "group_id", 64)?
                    .or(optional(request, "groupUuid", 64)?)
                    .filter(|id| !id.is_empty())
                    .map(uuid)
                    .transpose()?
                    .map(GroupId::from_uuid)
                    .unwrap_or(vault.db.root().id());
                if !group_safe(vault, group) {
                    return Err((17, "Destination group is unavailable"));
                }
                let mut group = vault
                    .db
                    .group_mut(group)
                    .ok_or((17, "Destination group is unavailable"))?;
                let mut entry = group.add_entry();
                entry.set_protected(fields::TITLE, title);
                entry.set_protected(fields::USERNAME, login);
                entry.set_protected(fields::PASSWORD, password);
                entry.set_protected(fields::URL, text(request, "url", 8192)?);
                entry.set_protected(SUBMIT, submit);
                entry.id()
            };
            save(vault)?;
            Ok(success(
                vault,
                action,
                json!({"count":null,"entries":null,"error":"","uuid":id.uuid().simple().to_string()}),
            ))
        }
        "create-new-group" => {
            let parts = validate_group_path(text(request, "groupName", 1024)?)?;
            let mut id = vault.db.root().id();
            let mut changed = false;
            for name in &parts {
                let existing = vault
                    .db
                    .group(id)
                    .unwrap()
                    .group_ids()
                    .find(|id| vault.db.group(*id).is_some_and(|group| group.name == *name));
                id = if let Some(existing) = existing {
                    if !group_safe(vault, existing) {
                        return Err((17, "Destination group is unavailable"));
                    }
                    existing
                } else {
                    let mut parent = vault.db.group_mut(id).unwrap();
                    let mut group = parent.add_group();
                    group.name = (*name).to_owned();
                    changed = true;
                    group.id()
                };
            }
            if changed {
                save(vault)?;
            }
            Ok(success(
                vault,
                action,
                json!({"name":parts.last().unwrap(),"uuid":id.uuid().simple().to_string()}),
            ))
        }
        _ => Err((12, "Browser action is not supported")),
    }
}

#[cfg(test)]
#[path = "browser_tests.rs"]
mod tests;
