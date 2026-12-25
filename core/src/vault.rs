use crate::{
    error::{Error, Result},
    otp, password, storage,
};
use base64::{engine::general_purpose::STANDARD, Engine as _};
use keepass::{
    config::{DatabaseVersion, KdfConfig},
    db::{fields, EntryId, GroupId, Icon, Times},
    Database, DatabaseKey,
};
use serde_json::{json, Value};
use std::{
    collections::{BTreeSet, HashSet},
    io::Cursor,
    path::{Path, PathBuf},
};
use uuid::Uuid;
use zeroize::Zeroizing;

// These bound snapshot transport only. The database model and saved KDBX retain
// every icon, including images too large to export to the UI.
const MAX_ICON_BYTES: usize = 1024 * 1024;
const MAX_SNAPSHOT_ICON_BYTES: usize = 8 * 1024 * 1024;
fn icon_reference(icon: Option<&Icon>) -> (Option<usize>, Option<String>) {
    match icon {
        Some(Icon::BuiltIn(id)) => (Some(*id), None),
        Some(Icon::Custom(id)) => (None, Some(id.to_string())),
        None => (None, None),
    }
}

// KeePassXC Entry::size() counts current content, not structure, icons or history.
// Original Rust calculation; no intermediate copies of protected field values.
fn entry_size(entry: &keepass::db::EntryRef<'_>) -> u64 {
    use keepass::db::CustomDataValue;
    let fields = entry
        .fields
        .iter()
        .map(|(name, value)| name.len() as u64 + value.get().len() as u64)
        .sum::<u64>();
    let associations = entry.autotype.as_ref().map_or(0, |autotype| {
        autotype
            .associations
            .iter()
            .map(|association| association.window.len() as u64 + association.sequence.len() as u64)
            .sum::<u64>()
    });
    let attachments = entry
        .attachments_named()
        .map(|(name, attachment)| name.len() as u64 + attachment.data.get().len() as u64)
        .sum::<u64>();
    let custom_data = entry
        .custom_data
        .iter()
        .map(|(name, item)| {
            name.len() as u64
                + match &item.value {
                    Some(CustomDataValue::String(value)) => value.len() as u64,
                    Some(CustomDataValue::Binary(value)) => value.len() as u64,
                    None => 0,
                }
        })
        .sum::<u64>();
    let tags = entry
        .tags
        .iter()
        .flat_map(|tag| tag.split([',', ';', '\t']))
        .map(|tag| tag.len() as u64)
        .sum::<u64>();
    fields + associations + attachments + custom_data + tags
}

pub struct Vault {
    // A reopen of the same path must not inherit a pending SFTP transfer.
    pub session_id: Uuid,
    pub db: Database,
    pub path: PathBuf,
    key: DatabaseKey,
    pub disk_hash: String,
    pub dirty: bool,
    pub(crate) browser: crate::browser::State,
}
fn key(request: &Value) -> Result<DatabaseKey> {
    let mut key = DatabaseKey::new();
    if let Some(password) = request.get("password").and_then(Value::as_str) {
        key = key.with_password(password);
    }
    if let Some(path) = request
        .get("key_file_path")
        .and_then(Value::as_str)
        .filter(|s| !s.is_empty())
    {
        let data = Zeroizing::new(storage::read(Path::new(path))?);
        key = key.with_keyfile(&mut Cursor::new(data.as_slice()))?;
    }
    if key.is_empty() {
        return Err(Error::new(
            "invalid_request",
            "A password or key file is required",
        ));
    }
    Ok(key)
}
pub fn required<'a>(v: &'a Value, name: &str) -> Result<&'a str> {
    v.get(name)
        .and_then(Value::as_str)
        .ok_or_else(|| Error::new("invalid_request", format!("Missing string: {name}")))
}
pub fn uuid(value: &str) -> Result<Uuid> {
    Uuid::parse_str(value).map_err(|_| Error::new("invalid_id", "Invalid UUID"))
}
impl Vault {
    pub fn open(request: &Value) -> Result<Self> {
        let path = storage::resolve(Path::new(required(request, "path")?))?;
        let bytes = storage::read(&path)?;
        let key = key(request)?;
        let db = Database::parse(&bytes, key.clone()).map_err(|_| {
            Error::new(
                "unlock_failed",
                "Cannot unlock vault: incorrect key, damaged data, or unsupported database",
            )
        })?;
        match db.config.version {
            DatabaseVersion::KDB3(_) | DatabaseVersion::KDB4(_) => (),
            _ => {
                return Err(Error::new(
                    "unsupported_format",
                    "Use a KDBX 3 or 4 database",
                ))
            }
        }
        crate::schema::validate(&bytes, &key)?;
        Ok(Self {
            db,
            path,
            key,
            disk_hash: storage::hash(&bytes),
            dirty: false,
            session_id: Uuid::new_v4(),
            browser: Default::default(),
        })
    }
    pub fn create(request: &Value) -> Result<Self> {
        let path = storage::resolve(Path::new(required(request, "path")?))?;
        let key = key(request)?;
        let mut db = Database::new();
        // 64 MiB Argon2id, three passes; KDBX memory values are bytes.
        let version = match db.config.kdf_config {
            KdfConfig::Argon2 { version, .. } => version,
            _ => unreachable!(),
        };
        db.config.kdf_config = KdfConfig::Argon2id {
            memory: 64 * 1024 * 1024,
            iterations: 3,
            parallelism: 2,
            version,
        };
        let name = request
            .get("name")
            .and_then(Value::as_str)
            .unwrap_or("RW Pass");
        db.meta.database_name = Some(name.to_owned());
        db.root_mut().name = name.to_owned();
        let mut vault = Self {
            db,
            path,
            key,
            disk_hash: String::new(),
            dirty: true,
            session_id: Uuid::new_v4(),
            browser: Default::default(),
        };
        let _guard = storage::lock(&vault.path)?;
        let bytes = vault.encode()?;
        storage::atomic_write(&vault.path, &bytes, true)?;
        vault.disk_hash = storage::hash(&bytes);
        vault.dirty = false;
        Ok(vault)
    }
    pub fn encode(&self) -> Result<Vec<u8>> {
        let mut db;
        let source = if !matches!(self.db.config.version, DatabaseVersion::KDB4(1)) {
            db = self.db.clone();
            db.config.version = DatabaseVersion::KDB4(1);
            &db
        } else {
            &self.db
        };
        let mut bytes = Vec::new();
        source
            .save(&mut bytes, self.key.clone())
            .map_err(|e| Error::new("save_failed", e.to_string()))?;
        // Never replace the original unless the serialized vault can be reopened.
        let verified = Database::parse(&bytes, self.key.clone())
            .map_err(|_| Error::new("save_failed", "Saved vault failed verification"))?;
        if !equivalent(source, &verified) {
            return Err(Error::new("preservation_failed","Saved vault changed unsupported data. Original file and unlocked changes retained."));
        }
        Ok(bytes)
    }
    pub fn save_as(&mut self, path: &Path) -> Result<()> {
        let resolved = storage::resolve(path)?;
        let path = resolved.as_path();
        let _guard = storage::lock(path)?;
        let bytes = self.encode()?;
        storage::atomic_write(path, &bytes, true)?;
        self.path = path.to_owned();
        self.disk_hash = storage::hash(&bytes);
        self.dirty = false;
        Ok(())
    }
    pub fn save(&mut self) -> Result<()> {
        let _guard = storage::lock(&self.path)?;
        storage::check_hash(&self.path, &self.disk_hash)?;
        if !self.dirty {
            return Ok(());
        }
        let bytes = self.encode()?;
        storage::atomic_write_if_unchanged(&self.path, &bytes, Some(&self.disk_hash))?;
        self.disk_hash = storage::hash(&bytes);
        self.dirty = false;
        Ok(())
    }
    pub fn replace_from_encrypted(&mut self, bytes: &[u8]) -> Result<()> {
        self.browser.pending.clear();
        let db = Database::parse(bytes, self.key.clone()).map_err(|_| {
            Error::new(
                "unlock_failed",
                "Remote vault uses a different key or is damaged",
            )
        })?;
        crate::schema::validate(bytes, &self.key)?;
        storage::check_hash(&self.path, &self.disk_hash)?;
        storage::atomic_write_if_unchanged(&self.path, bytes, Some(&self.disk_hash))?;
        self.db = db;
        self.session_id = Uuid::new_v4();
        self.disk_hash = storage::hash(bytes);
        self.dirty = false;
        Ok(())
    }
    pub fn snapshot(&self) -> Value {
        let mut snapshot = self.json();
        snapshot["session_id"] = json!(self.session_id.to_string());
        snapshot
    }
    pub fn json(&self) -> Value {
        let policy = crate::mcp::Policy::new(self);
        let mut referenced_icons = BTreeSet::new();
        let groups: Vec<Value> = self.group_order(self.db.root().id()).into_iter().map(|id| {
            let g = self.db.group(id).expect("Group tree references valid groups");
            let (icon_id, custom_icon_uuid) = icon_reference(g.icon());
            if let Some(id) = &custom_icon_uuid {
                referenced_icons.insert(id.clone());
            }
            json!({"mcp":policy.group(id),"id":g.id().to_string(),"name":g.name,"parent_id":g.parent().map(|p|p.id().to_string()),"icon_id":icon_id,"custom_icon_uuid":custom_icon_uuid})
        }).collect();
        let mut entries: Vec<Value> = self.db.iter_all_entries().map(|e| {
            let (icon_id, custom_icon_uuid) = icon_reference(e.icon());
            if let Some(id) = &custom_icon_uuid {
                referenced_icons.insert(id.clone());
            }
            let mut attachment_names: Vec<_> = e.attachments_named().map(|(name,_)|name).collect();
            attachment_names.sort_unstable();
            json!({"auto_type":crate::auto_type::editor_value(&e),"mcp":policy.entry(&e),"id":e.id().to_string(),"group_id":e.parent().id().to_string(),"title":e.get_title().unwrap_or(""),"username":e.get_username().unwrap_or(""),"password":e.get_password().unwrap_or(""),"url":e.get_url().unwrap_or(""),"notes":e.get(fields::NOTES).unwrap_or(""),"history_count":e.history.as_ref().map(|h| h.get_entries().len()).unwrap_or(0),"attachment_count":attachment_names.len(),"attachment_names":attachment_names,"created_at":e.times.creation.map(|time|time.format("%Y-%m-%dT%H:%M:%SZ").to_string()),"modified_at":e.times.last_modification.map(|time|time.format("%Y-%m-%dT%H:%M:%SZ").to_string()),"expires_at":e.times.expiry.map(|time|time.format("%Y-%m-%dT%H:%M:%SZ").to_string()),"expires":e.times.expires.unwrap_or(false),"background_color":e.background_color.as_ref().map(ToString::to_string),"size_bytes":entry_size(&e),"icon_id":icon_id,"custom_icon_uuid":custom_icon_uuid,"otp":otp::status(&e)})
        }).collect();
        entries.sort_by_key(|e| e["title"].as_str().unwrap_or("").to_lowercase());
        let (custom_icons, custom_icons_omitted) = self.snapshot_icons(&referenced_icons);
        json!({"name":self.db.meta.database_name.as_deref().unwrap_or(&self.db.root().name),"path":self.path,"dirty":self.dirty,"groups":groups,"entries":entries,"custom_icons":custom_icons,"custom_icons_omitted":custom_icons_omitted})
    }
    fn snapshot_icons(
        &self,
        referenced: &BTreeSet<String>,
    ) -> (serde_json::Map<String, Value>, usize) {
        let mut icons: Vec<_> = self
            .db
            .iter_all_custom_icons()
            .filter(|icon| referenced.contains(&icon.id().to_string()))
            .collect();
        icons.sort_by_key(|icon| icon.id().to_string());
        let mut output = serde_json::Map::new();
        let mut remaining = MAX_SNAPSHOT_ICON_BYTES;
        for icon in icons {
            let bytes = icon.data.as_slice();
            if bytes.is_empty() || bytes.len() > MAX_ICON_BYTES || bytes.len() > remaining {
                continue;
            }
            remaining -= bytes.len();
            output.insert(icon.id().to_string(), Value::String(STANDARD.encode(bytes)));
        }
        let omitted = referenced.len() - output.len();
        (output, omitted)
    }
    pub fn entry_strength(&self, request: &Value) -> Result<Value> {
        let id = EntryId::from_uuid(uuid(required(request, "id")?)?);
        let entry = self
            .db
            .entry(id)
            .ok_or_else(|| Error::new("not_found", "Entry not found"))?;
        let secret = entry.get_password().unwrap_or("");
        if !entry.quality_check {
            return Ok(
                json!({"empty":secret.is_empty(),"excluded":true,"entropy_bits":null,"quality":null}),
            );
        }
        Ok(password::estimate(secret))
    }
    pub fn otp_get(&self, request: &Value) -> Result<Value> {
        let id = EntryId::from_uuid(uuid(required(request, "id")?)?);
        let entry = self
            .db
            .entry(id)
            .ok_or_else(|| Error::new("not_found", "Entry not found"))?;
        Ok(otp::from_entry(&entry)?.map_or(Value::Null, |config| config.json()))
    }
    pub fn otp_code(&self, request: &Value) -> Result<Value> {
        let id = EntryId::from_uuid(uuid(required(request, "id")?)?);
        let entry = self
            .db
            .entry(id)
            .ok_or_else(|| Error::new("not_found", "Entry not found"))?;
        otp::from_entry(&entry)?
            .ok_or_else(|| Error::new("otp_not_configured", "Entry has no OTP configuration"))?
            .code(otp::now()?)
    }
    pub fn otp_set(&mut self, request: &Value) -> Result<()> {
        let config = otp::Config::parse(
            request
                .get("config")
                .ok_or_else(|| Error::new("invalid_request", "Missing OTP config"))?,
        )?;
        let id = EntryId::from_uuid(uuid(required(request, "id")?)?);
        let entry = self
            .db
            .entry(id)
            .ok_or_else(|| Error::new("not_found", "Entry not found"))?;
        let canonical = entry
            .get("otp")
            .is_some_and(|value| value.starts_with("otpauth://totp/"))
            && entry
                .fields
                .get("otp")
                .is_some_and(|value| value.is_protected())
            && otp::FIELDS[1..]
                .iter()
                .all(|field| entry.get(field).is_none());
        if canonical && otp::from_entry(&entry).is_ok_and(|old| old.as_ref() == Some(&config)) {
            return Ok(());
        }
        let uri = config.uri(
            entry.get_title().unwrap_or(""),
            entry.get_username().unwrap_or(""),
        );
        {
            let mut entry = self.db.entry_mut(id).unwrap();
            let mut tracked = entry.track_changes();
            for field in otp::FIELDS {
                tracked.fields.remove(field);
            }
            tracked.set_protected("otp", uri.as_str());
        }
        self.dirty = true;
        Ok(())
    }
    pub fn otp_remove(&mut self, request: &Value) -> Result<()> {
        let id = EntryId::from_uuid(uuid(required(request, "id")?)?);
        let entry = self
            .db
            .entry(id)
            .ok_or_else(|| Error::new("not_found", "Entry not found"))?;
        if !otp::has_totp(&entry) {
            return Ok(());
        }
        {
            let mut entry = self.db.entry_mut(id).unwrap();
            let mut tracked = entry.track_changes();
            for field in otp::FIELDS {
                tracked.fields.remove(field);
            }
            tracked.times.last_modification = Some(Times::now());
        }
        self.dirty = true;
        Ok(())
    }
    pub fn upsert(&mut self, v: &Value) -> Result<EntryId> {
        if !v.is_object() {
            return Err(Error::new("invalid_request", "Entry must be an object"));
        }
        for key in ["id", "group_id"] {
            if v.get(key).is_some_and(|x| !x.is_null() && !x.is_string()) {
                return Err(Error::new(
                    "invalid_request",
                    format!("{key} must be a string or null"),
                ));
            }
        }
        let mut group = v
            .get("group_id")
            .and_then(Value::as_str)
            .filter(|s| !s.is_empty())
            .map(uuid)
            .transpose()?
            .map(GroupId::from_uuid);
        if v.get("group_id").is_some_and(Value::is_null) {
            group = Some(self.db.root().id());
        }
        if let Some(g) = group {
            if self.db.group(g).is_none() {
                return Err(Error::new("not_found", "Group not found"));
            }
        }
        let existing = v
            .get("id")
            .and_then(Value::as_str)
            .filter(|s| !s.is_empty())
            .map(uuid)
            .transpose()?
            .map(EntryId::from_uuid);
        if let Some(id) = existing {
            if self.db.entry(id).is_none() {
                return Err(Error::new("not_found", "Entry not found"));
            }
        }
        for name in ["title", "username", "password", "url", "notes"] {
            if v.get(name).is_some() && !v[name].is_string() {
                return Err(Error::new(
                    "invalid_request",
                    format!("{name} must be a string"),
                ));
            }
        }
        let auto_type = v
            .get("auto_type_edit")
            .map(|x| -> Result<&str> {
                let seq = x
                    .as_str()
                    .ok_or_else(|| Error::new("invalid_request", "Invalid Auto-Type sequence"))?;
                crate::auto_type::validate_edit(seq)?;
                Ok(seq)
            })
            .transpose()?;
        let id = existing.unwrap_or_else(|| {
            self.db
                .group_mut(group.unwrap_or(self.db.root().id()))
                .unwrap()
                .add_entry()
                .id()
        });
        let mut entry = self.db.entry_mut(id).unwrap();
        if existing.is_some() {
            let mut tracked = entry.track_changes();
            for (input, field) in [
                ("title", fields::TITLE),
                ("username", fields::USERNAME),
                ("password", fields::PASSWORD),
                ("url", fields::URL),
                ("notes", fields::NOTES),
            ] {
                if let Some(value) = v.get(input).and_then(Value::as_str) {
                    tracked.set_protected(field, value);
                }
            }
            if let Some(group) = group {
                tracked
                    .move_to(group)
                    .map_err(|e| Error::new("invalid_group", e.to_string()))?;
            }
        } else {
            for (input, field) in [
                ("title", fields::TITLE),
                ("username", fields::USERNAME),
                ("password", fields::PASSWORD),
                ("url", fields::URL),
                ("notes", fields::NOTES),
            ] {
                entry.set_protected(field, v.get(input).and_then(Value::as_str).unwrap_or(""));
            }
        }
        if let Some(seq) = auto_type {
            let settings = entry.autotype.get_or_insert_with(Default::default);
            settings.enabled = seq != "off";
            if settings.enabled {
                settings.default_sequence = (!seq.is_empty()).then(|| seq.to_owned());
            }
        }
        self.dirty = true;
        Ok(id)
    }
    pub fn delete_entry(&mut self, id: &str) -> Result<()> {
        let id = EntryId::from_uuid(uuid(id)?);
        self.db
            .entry_mut(id)
            .ok_or_else(|| Error::new("not_found", "Entry not found"))?
            .track_changes()
            .remove();
        self.dirty = true;
        Ok(())
    }
    pub fn move_entries(&mut self, v: &Value) -> Result<()> {
        let values = v
            .get("ids")
            .and_then(Value::as_array)
            .filter(|ids| !ids.is_empty())
            .ok_or_else(|| {
                Error::new("invalid_request", "A nonempty entry ID array is required")
            })?;
        let target = GroupId::from_uuid(uuid(required(v, "group_id")?)?);
        self.db
            .group(target)
            .ok_or_else(|| Error::new("not_found", "Destination group not found"))?;
        let mut seen = HashSet::new();
        let mut moves = Vec::new();
        // Read/validate the entire batch before acquiring any mutable entry.
        // Deduplicate like KeePassXC's MIME payload, keeping first occurrence.
        for value in values {
            let id = EntryId::from_uuid(uuid(value.as_str().ok_or_else(|| {
                Error::new("invalid_request", "Entry IDs must be UUID strings")
            })?)?);
            let entry = self
                .db
                .entry(id)
                .ok_or_else(|| Error::new("not_found", "Entry not found"))?;
            let parent = entry.parent();
            if !parent.entry_ids().any(|child| child == id) {
                return Err(Error::new(
                    "invalid_group",
                    "Entry is missing from its parent",
                ));
            }
            if seen.insert(id) && parent.id() != target {
                moves.push(id);
            }
        }
        if moves.is_empty() {
            return Ok(());
        }
        let now = Times::now();
        for id in moves {
            let mut entry = self
                .db
                .entry_mut(id)
                .expect("Batch entries checked before mutation");
            // EntryTrack snapshots history; a pure location change must not add
            // a content-history revision. This setter updates previous parent.
            entry
                .move_to(target)
                .expect("Destination checked before mutation");
            entry.times.location_changed = Some(now);
        }
        self.dirty = true;
        Ok(())
    }
    pub fn create_group(&mut self, v: &Value) -> Result<()> {
        let name = required(v, "name")?;
        if name.trim().is_empty() {
            return Err(Error::new("invalid_request", "Group name cannot be empty"));
        }
        let parent = v
            .get("parent_id")
            .and_then(Value::as_str)
            .filter(|s| !s.is_empty())
            .map(uuid)
            .transpose()?
            .map(GroupId::from_uuid)
            .unwrap_or(self.db.root().id());
        self.db
            .group_mut(parent)
            .ok_or_else(|| Error::new("not_found", "Parent group not found"))?
            .add_group()
            .name = name.into();
        self.dirty = true;
        Ok(())
    }
    pub fn update_group(&mut self, v: &Value) -> Result<()> {
        let id = GroupId::from_uuid(uuid(required(v, "id")?)?);
        let name = required(v, "name")?;
        if name.trim().is_empty() {
            return Err(Error::new("invalid_request", "Group name cannot be empty"));
        }
        let mut g = self
            .db
            .group_mut(id)
            .ok_or_else(|| Error::new("not_found", "Group not found"))?;
        g.name = name.into();
        g.times.last_modification = Some(Times::now());
        self.dirty = true;
        Ok(())
    }
    pub fn delete_group(&mut self, v: &Value) -> Result<()> {
        let id = GroupId::from_uuid(uuid(required(v, "id")?)?);
        self.db
            .group_mut(id)
            .ok_or_else(|| Error::new("not_found", "Group not found"))?
            .track_changes()
            .remove()
            .map_err(|e| Error::new("invalid_group", e.to_string()))?;
        self.dirty = true;
        Ok(())
    }
    pub(crate) fn group_order(&self, root: GroupId) -> Vec<GroupId> {
        let mut pending = vec![root];
        let mut order = Vec::new();
        while let Some(id) = pending.pop() {
            order.push(id);
            let children: Vec<_> = self
                .db
                .group(id)
                .expect("Group tree references valid groups")
                .group_ids()
                .collect();
            pending.extend(children.into_iter().rev());
        }
        order
    }
    pub fn move_group(&mut self, v: &Value) -> Result<()> {
        let id = GroupId::from_uuid(uuid(required(v, "id")?)?);
        let parent = GroupId::from_uuid(uuid(required(v, "parent_id")?)?);
        let source = self
            .db
            .group(id)
            .ok_or_else(|| Error::new("not_found", "Group not found"))?;
        let previous = source
            .parent()
            .ok_or_else(|| Error::new("invalid_group", "Cannot move the root group"))?
            .id();
        let target = self
            .db
            .group(parent)
            .ok_or_else(|| Error::new("not_found", "Parent group not found"))?;
        // Validate the entire ancestor chain and insertion slot before touching
        // either ordered child set. No invalid request changes the model.
        let mut ancestors = HashSet::new();
        let mut ancestor = Some(parent);
        while let Some(current) = ancestor {
            if current == id || !ancestors.insert(current) {
                return Err(Error::new(
                    "invalid_group",
                    "Cannot move a group into itself or its descendants",
                ));
            }
            ancestor = self
                .db
                .group(current)
                .ok_or_else(|| Error::new("invalid_group", "Invalid group hierarchy"))?
                .parent()
                .map(|g| g.id());
        }
        let mut order: Vec<_> = target.group_ids().collect();
        let slot = match v.get("index") {
            None => order.len(),
            Some(value) => match value.as_i64() {
                Some(-1) => order.len(),
                Some(n) if n >= 0 && (n as u64) <= order.len() as u64 => n as usize,
                _ => {
                    return Err(Error::new(
                        "invalid_request",
                        "Index must be -1 or an integer insertion slot within the target group",
                    ))
                }
            },
        };
        let old_position = self
            .db
            .group(previous)
            .ok_or_else(|| Error::new("invalid_group", "Invalid source parent"))?
            .group_ids()
            .position(|child| child == id)
            .ok_or_else(|| Error::new("invalid_group", "Group is missing from its parent"))?;
        let insertion = if previous == parent {
            let corrected = if slot > old_position { slot - 1 } else { slot };
            if corrected == old_position {
                return Ok(());
            }
            order.remove(old_position);
            corrected
        } else {
            slot
        };
        order.insert(insertion, id);
        if previous != parent {
            self.db
                .group_mut(id)
                .expect("Source group checked")
                .track_changes()
                .move_to(parent)
                .map_err(|e| Error::new("invalid_group", e.to_string()))?;
        }
        self.db
            .group_mut(parent)
            .expect("Target group checked")
            .reorder_children(&order)
            .map_err(|e| Error::new("invalid_group", e.to_string()))?;
        // KeePassXC updates location only, including a same-parent reorder;
        // previous-parent metadata changes only when the parent actually changes.
        self.db
            .group_mut(id)
            .expect("Source group checked")
            .times
            .location_changed = Some(Times::now());
        self.dirty = true;
        Ok(())
    }
    pub fn sort_groups(&mut self, v: &Value) -> Result<()> {
        let root = GroupId::from_uuid(uuid(required(v, "id")?)?);
        self.db
            .group(root)
            .ok_or_else(|| Error::new("not_found", "Group not found"))?;
        let descending = v
            .get("descending")
            .and_then(Value::as_bool)
            .ok_or_else(|| Error::new("invalid_request", "Descending must be a boolean"))?;
        let recycle_bin = self.db.meta.recyclebin_uuid.map(GroupId::from_uuid);
        // Build every requested permutation before applying any changes. Sorting
        // sibling vectors leaves all groups, entries and timestamps intact.
        let mut plans = Vec::new();
        for id in self.group_order(root) {
            let group = self
                .db
                .group(id)
                .expect("Group tree references valid groups");
            let before: Vec<_> = group.group_ids().collect();
            let mut children: Vec<_> = group
                .groups()
                .map(|child| (child.id(), child.name.to_lowercase()))
                .collect();
            children.sort_by(|(a, an), (b, bn)| {
                match (Some(*a) == recycle_bin, Some(*b) == recycle_bin) {
                    (true, false) => std::cmp::Ordering::Greater,
                    (false, true) => std::cmp::Ordering::Less,
                    _ if descending => bn.cmp(an),
                    _ => an.cmp(bn),
                }
            });
            let order: Vec<_> = children.into_iter().map(|(id, _)| id).collect();
            if order != before {
                plans.push((id, order));
            }
        }
        let changed = !plans.is_empty();
        for (id, order) in plans {
            self.db
                .group_mut(id)
                .expect("Group tree references valid groups")
                .reorder_children(&order)
                .map_err(|e| Error::new("invalid_group", e.to_string()))?;
        }
        self.dirty |= changed;
        Ok(())
    }
}

// Compare persisted domain data while allowing the writer to compact attachment IDs
// and rebuild derived attachment/custom-icon reference indexes.
fn equivalent(a: &Database, b: &Database) -> bool {
    if a.config != b.config
        || a.meta != b.meta
        || a.deleted_objects != b.deleted_objects
        || a.root().id() != b.root().id()
        || a.num_entries() != b.num_entries()
        || a.num_groups() != b.num_groups()
        || a.num_attachments() != b.num_attachments()
        || a.num_custom_icons() != b.num_custom_icons()
    {
        return false;
    }
    for group in a.iter_all_groups() {
        if !b.group(group.id()).is_some_and(|other| {
            *group == *other
                && group.group_ids().eq(other.group_ids())
                && group.entry_ids().eq(other.entry_ids())
        }) {
            return false;
        }
    }
    let mut aa: Vec<_> = a.iter_all_attachments().collect();
    aa.sort_by_key(|x| x.id().id());
    let mut ba: Vec<_> = b.iter_all_attachments().collect();
    ba.sort_by_key(|x| x.id().id());
    if !aa.iter().zip(ba.iter()).all(|(a, b)| a.data == b.data) {
        return false;
    }
    for icon in a.iter_all_custom_icons() {
        let Some(other) = b.custom_icon(icon.id()) else {
            return false;
        };
        if icon.data != other.data
            || icon.name != other.name
            || icon.last_modification_time != other.last_modification_time
        {
            return false;
        }
    }
    for entry in a.iter_all_entries() {
        let Some(other) = b.entry(entry.id()) else {
            return false;
        };
        if !entry_equivalent(&entry, &other, false) {
            return false;
        }
    }
    true
}
fn entry_equivalent(
    a: &keepass::db::EntryRef<'_>,
    b: &keepass::db::EntryRef<'_>,
    historical: bool,
) -> bool {
    if a.id() != b.id()
        || (!historical && a.parent().id() != b.parent().id())
        || a.previous_parent().map(|p| p.id()) != b.previous_parent().map(|p| p.id())
        || a.fields != b.fields
        || a.autotype != b.autotype
        || a.tags != b.tags
        || a.times != b.times
        || a.custom_data != b.custom_data
        || a.icon() != b.icon()
        || a.foreground_color != b.foreground_color
        || a.background_color != b.background_color
        || a.override_url != b.override_url
        || a.quality_check != b.quality_check
        || a.attachments().count() != b.attachments().count()
    {
        return false;
    }
    for (name, attachment) in a.attachments_named() {
        if !b
            .attachment_by_name(name)
            .is_some_and(|other| attachment.data == other.data)
        {
            return false;
        }
    }
    let ah = a.history.as_ref().map_or(0, |h| h.get_entries().len());
    let bh = b.history.as_ref().map_or(0, |h| h.get_entries().len());
    if ah != bh {
        return false;
    }
    for i in 0..ah {
        if !entry_equivalent(&a.historical(i).unwrap(), &b.historical(i).unwrap(), true) {
            return false;
        }
    }
    true
}

#[cfg(test)]
#[path = "vault_icon_tests.rs"]
mod icon_tests;

#[cfg(test)]
#[path = "vault_group_tests.rs"]
mod group_tests;

#[cfg(test)]
#[path = "vault_entry_move_tests.rs"]
mod entry_move_tests;

#[cfg(test)]
#[path = "vault_otp_tests.rs"]
mod otp_tests;

#[cfg(test)]
#[path = "vault_metadata_tests.rs"]
mod metadata_tests;
