//! MCP policy lives in encrypted KDBX custom data. Connection approval lives
//! only in the desktop app. Never return a vault snapshot to the transport.
use crate::{
    error::{Error, Result},
    otp,
    vault::{required, uuid, Vault},
};
use keepass::db::{fields, CustomDataItem, CustomDataValue, EntryId, EntryRef, GroupId, Times};
use serde_json::{json, Value};
use std::collections::HashMap;

const ACCESS: &str = "RWPass.MCP.Access";
const INBOX: &str = "RWPass.MCP.Inbox";
fn item(value: &str) -> CustomDataItem {
    CustomDataItem {
        value: Some(CustomDataValue::String(value.into())),
        last_modification_time: Some(Times::now()),
    }
}
fn value(data: &CustomDataItem) -> Option<&str> {
    match data.value.as_ref()? {
        CustomDataValue::String(s) => Some(s),
        _ => None,
    }
}
fn unavailable() -> Error {
    Error::new("mcp_unavailable", "Item unavailable")
}
fn invalid() -> Error {
    Error::new("invalid_request", "Invalid MCP arguments")
}

#[derive(Clone, Copy, Default, serde::Serialize)]
pub(crate) struct Access {
    mode: Option<&'static str>,
    pub(crate) allowed: bool,
    blocked: bool,
    // Unlike ordinary unmarked folders, an excluded inbox must not receive
    // implicit inserts. An explicit grant lower in the tree clears exclusion.
    #[serde(skip)]
    excluded: bool,
}
impl Access {
    fn child(self, setting: Option<&CustomDataItem>, special: bool) -> Self {
        let (mode, invalid) = match setting.map(value) {
            None => (None, false),
            Some(Some("v1:allow")) => (Some("allow"), false),
            Some(Some("v2:type")) => (Some("type"), false),
            Some(Some("v1:deny")) => (Some("deny"), false),
            _ => (Some("deny"), true),
        };
        // The closest explicit rule wins. System groups and malformed
        // permissions remain blocked even with a more specific grant.
        let blocked = special || self.blocked || invalid;
        Self {
            mode,
            blocked,
            allowed: !blocked && mode.map_or(self.allowed, |m| matches!(m, "allow" | "type")),
            excluded: mode.map_or(self.excluded, |m| m == "deny"),
        }
    }
}

pub(crate) struct Policy(HashMap<GroupId, Access>);
impl Policy {
    pub fn new(v: &Vault) -> Self {
        let mut groups = HashMap::new();
        for id in v.group_order(v.db.root().id()) {
            let g = v.db.group(id).unwrap();
            let parent: Access = match g.parent() {
                Some(p) => groups[&p.id()],
                None => Access::default(),
            };
            let special = v.db.meta.recyclebin_uuid == Some(id.uuid())
                || v.db.meta.entry_templates_group == Some(id.uuid());
            let setting = g.custom_data.get(ACCESS);
            // The type-only permission is valid only on individual entries.
            groups.insert(
                id,
                parent.child(
                    setting,
                    special || setting.and_then(value) == Some("v2:type"),
                ),
            );
        }
        Self(groups)
    }
    pub fn group(&self, id: GroupId) -> Access {
        self.0[&id]
    }
    pub fn entry(&self, e: &EntryRef<'_>) -> Access {
        self.group(e.parent().id())
            .child(e.custom_data.get(ACCESS), false)
    }
}

// UI-only operation. No MCP tool can change an existing rule.
pub fn set_access(v: &mut Vault, r: &Value) -> Result<Value> {
    if r["session_id"] != v.session_id.to_string() {
        return Err(unavailable());
    }
    let rule = match required(r, "mode")? {
        "allow" => Some(item("v1:allow")),
        "type" if r["kind"] == "entry" => Some(item("v2:type")),
        "deny" => Some(item("v1:deny")),
        "inherit" => None,
        _ => return Err(invalid()),
    };
    commit(v, |v| match required(r, "kind")? {
        "group" => {
            let mut g =
                v.db.group_mut(GroupId::from_uuid(uuid(required(r, "id")?)?))
                    .ok_or_else(unavailable)?;
            update(&mut g.custom_data, rule);
            g.times.last_modification = Some(Times::now());
            Ok(Value::Null)
        }
        "entry" => {
            // The editor can save a new entry or update its fields and
            // sharing rule in the same encrypted write, including moves.
            let id = match r.get("entry") {
                Some(entry) => v.upsert(entry)?,
                None => EntryId::from_uuid(uuid(required(r, "id")?)?),
            };
            let mut e = v.db.entry_mut(id).ok_or_else(unavailable)?;
            update(&mut e.custom_data, rule);
            e.times.last_modification = Some(Times::now());
            Ok(Value::Null)
        }
        _ => Err(invalid()),
    })
}
fn update(data: &mut HashMap<String, CustomDataItem>, rule: Option<CustomDataItem>) {
    if let Some(item) = rule {
        data.insert(ACCESS.into(), item);
    } else {
        data.remove(ACCESS);
    }
}

// Commit a new entry and its permission together. A failed write must never
// leave an invisible grant or a pending insert that could be saved on lock.
fn commit(v: &mut Vault, edit: impl FnOnce(&mut Vault) -> Result<Value>) -> Result<Value> {
    if v.dirty {
        return Err(Error::new("dirty_vault", "Save the vault first"));
    }
    let previous = v.db.clone();
    let result = edit(v).and_then(|result| {
        v.dirty = true;
        v.save()?;
        Ok(result)
    });
    if result.is_err() {
        v.db = previous;
        v.dirty = false;
    } else {
        v.browser.pending.clear();
    }
    result
}

fn destination(v: &mut Vault, policy: &Policy, args: &Value) -> Result<GroupId> {
    if args.get("group_id").is_some() {
        let id = GroupId::from_uuid(uuid(required(args, "group_id")?)?);
        return policy
            .0
            .get(&id)
            .filter(|a| a.allowed)
            .map(|_| id)
            .ok_or_else(unavailable);
    }
    // A user folder named MCP is never implicitly shared or repurposed.
    for id in policy.0.keys() {
        let folder = v.db.group(*id).unwrap();
        if folder.custom_data.get(INBOX).and_then(value) == Some("v1:inbox") {
            let a = policy.group(*id);
            if a.blocked || a.excluded {
                return Err(unavailable());
            }
            return Ok(*id);
        }
    }
    let root = policy.group(v.db.root().id());
    if root.blocked || root.excluded {
        return Err(unavailable());
    }
    let mut parent = v.db.root_mut();
    let mut group = parent.add_group();
    group.name = "MCP".into();
    group.custom_data.insert(INBOX.into(), item("v1:inbox"));
    Ok(group.id())
}

fn create(v: &mut Vault, policy: &Policy, args: &Value) -> Result<Value> {
    let title = required(args, "title")?;
    if title.trim().is_empty() || title.len() > 1024 {
        return Err(invalid());
    }
    commit(v, |v| {
        let group = destination(v, policy, args)?;
        let mut parent = v.db.group_mut(group).unwrap();
        let mut e = parent.add_entry();
        for (key, field) in [
            ("title", fields::TITLE),
            ("username", fields::USERNAME),
            ("password", fields::PASSWORD),
            ("url", fields::URL),
            ("notes", fields::NOTES),
        ] {
            e.set_protected(field, args[key].as_str().unwrap_or(""));
        }
        e.custom_data.insert(ACCESS.into(), item("v1:allow"));
        Ok(json!({"id":e.id().to_string()}))
    })
}

// Permit only fixed fields. Hide obvious provisioning URIs and copies of
// the configured Base32 seed even if a user pasted them into e.g. Notes.
pub(crate) fn field<'a>(text: Option<&'a str>, config: Option<&otp::Config>) -> &'a str {
    let text = text.unwrap_or("");
    if text
        .as_bytes()
        .windows(10)
        .any(|s| s.eq_ignore_ascii_case(b"otpauth://"))
        || config.is_some_and(|c| c.contains_seed(text))
    {
        "[OTP data hidden]"
    } else {
        text
    }
}
fn project(e: &EntryRef<'_>, details: bool) -> Value {
    let config = otp::from_entry(e).ok().flatten();
    let safe = |text| field(text, config.as_ref());
    let mut row = json!({
        "id": e.id().to_string(), "title": safe(e.get_title()),
        "username": safe(e.get_username()), "url": safe(e.get_url()),
        "has_totp": config.is_some(),
    });
    if details {
        row["password"] = json!(safe(e.get_password()));
        row["notes"] = json!(safe(e.get(fields::NOTES)));
    }
    row
}

pub fn call(v: &mut Vault, r: &Value) -> Result<Value> {
    if r["session_id"] != v.session_id.to_string() {
        return Err(unavailable());
    }
    let tool = required(r, "tool")?;
    let args = &r["arguments"];
    let keys: &[&str] = match tool {
        "search_entries" => &["query", "offset"],
        "list_folders" => &["offset"],
        "get_entry" | "get_totp" => &["id"],
        "create_entry" => &["title", "username", "password", "url", "notes", "group_id"],
        _ => return Err(invalid()),
    };
    for (name, val) in args.as_object().ok_or_else(invalid)? {
        if !keys.contains(&name.as_str())
            || (if name == "offset" {
                !val.is_u64()
            } else {
                !val.as_str()
                    .is_some_and(|s| s.len() <= 65536 && !s.contains('\0'))
            })
        {
            return Err(invalid());
        }
    }
    let policy = Policy::new(v);
    let offset = usize::try_from(args["offset"].as_u64().unwrap_or(0)).map_err(|_| invalid())?;
    match tool {
        "create_entry" => create(v, &policy, args),
        "list_folders" => {
            let groups = v
                .group_order(v.db.root().id())
                .into_iter()
                .filter(|id| policy.group(*id).allowed)
                .map(|id| json!({"id":id.to_string(),"name":field(Some(&v.db.group(id).unwrap().name),None)}));
            Ok(page(groups, offset))
        }
        "search_entries" => {
            let q = args["query"].as_str().unwrap_or("").trim().to_lowercase();
            let mut entries: Vec<_> =
                v.db.iter_all_entries()
                    .filter(|e| policy.entry(e).allowed)
                    .collect();
            entries.sort_by_key(|e| e.id().uuid());
            let matches = entries
                .into_iter()
                .map(|e| {
                    let mut row = project(&e, false);
                    if policy.entry(&e).mode == Some("type") {
                        row["auto_type_only"] = json!(true);
                    }
                    row
                })
                .filter(|row| {
                    q.is_empty()
                        || ["title", "username", "url"].iter().any(|key| {
                            row[key]
                                .as_str()
                                .is_some_and(|s| s.to_lowercase().contains(&q))
                        })
                });
            Ok(page(matches, offset))
        }
        _ => {
            let id = EntryId::from_uuid(uuid(required(args, "id")?)?);
            let e =
                v.db.entry(id)
                    .filter(|e| {
                        let access = policy.entry(e);
                        access.allowed && access.mode != Some("type")
                    })
                    .ok_or_else(unavailable)?;
            if tool == "get_totp" {
                return v.otp_code(args).map_err(|_| unavailable());
            }
            Ok(project(&e, true))
        }
    }
}
fn page(rows: impl Iterator<Item = Value>, offset: usize) -> Value {
    let mut rows: Vec<_> = rows.skip(offset).take(51).collect();
    let more = rows.len() > 50;
    rows.truncate(50);
    json!({"items":rows,"next_offset":more.then(||offset+50)})
}

#[cfg(test)]
#[path = "mcp_tests.rs"]
mod tests;
