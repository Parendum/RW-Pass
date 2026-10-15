use super::*;

struct Fixture {
    _directory: tempfile::TempDir,
    vault: Vault,
    root: GroupId,
    source_a: GroupId,
    source_b: GroupId,
    target: GroupId,
    a: EntryId,
    b: EntryId,
    stay: EntryId,
}
fn group(db: &mut Database, parent: GroupId, name: &str) -> GroupId {
    let mut parent = db.group_mut(parent).unwrap();
    let mut group = parent.add_group();
    group.name = name.into();
    group.id()
}
fn add_entry(db: &mut Database, parent: GroupId, title: &str) -> EntryId {
    let mut parent = db.group_mut(parent).unwrap();
    let mut entry = parent.add_entry();
    entry.set_protected(fields::TITLE, title);
    entry.set_protected(fields::USERNAME, "fixture user");
    entry.set_protected(fields::PASSWORD, "old value");
    entry.set_protected("custom secret field", "custom value");
    entry.set_icon_builtin(19);
    let id = entry.id();
    entry
        .track_changes()
        .set_protected(fields::PASSWORD, "current value");
    id
}
fn fixture() -> Fixture {
    let directory = tempfile::tempdir().unwrap();
    let path = directory.path().join("entry-moves.kdbx");
    std::fs::write(
        &path,
        include_bytes!("../tests/fixtures/test_db_kdbx3_with_attachments.kdbx"),
    )
    .unwrap();
    let mut vault = Vault::open(&json!({"path":path,"password":"demopass"})).unwrap();
    vault.db.config.version = DatabaseVersion::KDB4(1);
    vault.db.config.kdf_config = KdfConfig::Aes { rounds: 1000 };
    let root = vault.db.root().id();
    let source_a = group(&mut vault.db, root, "First source");
    let source_b = group(&mut vault.db, root, "Second source");
    let target = group(&mut vault.db, root, "Destination");
    let a = vault
        .db
        .iter_all_entries()
        .find(|entry| entry.attachments().count() > 0)
        .unwrap()
        .id();
    {
        let mut entry = vault.db.entry_mut(a).unwrap();
        entry.move_to(source_a).unwrap();
        entry.set_icon_custom_new(STANDARD.decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+ip1sAAAAASUVORK5CYII=").unwrap());
    }
    let b = add_entry(&mut vault.db, source_b, "Second moved entry");
    let stay = add_entry(&mut vault.db, target, "Existing target entry");
    let past = Times::now() - std::time::Duration::from_secs(3600);
    vault.db.foreach_entry_mut(|mut entry| {
        entry.times.location_changed = Some(past);
        entry.times.last_modification = Some(past);
    });
    vault.dirty = true;
    vault.save().unwrap();
    let vault = Vault::open(&json!({"path":path,"password":"demopass"})).unwrap();
    Fixture {
        _directory: directory,
        vault,
        root,
        source_a,
        source_b,
        target,
        a,
        b,
        stay,
    }
}
fn entry_order(db: &Database, group: GroupId) -> Vec<EntryId> {
    db.group(group).unwrap().entry_ids().collect()
}
fn move_to(vault: &mut Vault, ids: &[EntryId], group: GroupId) -> Result<()> {
    vault.move_entries(&json!({"ids":ids.iter().map(ToString::to_string).collect::<Vec<_>>(),"group_id":group.to_string()}))
}
fn assert_content(a: &keepass::db::EntryRef<'_>, b: &keepass::db::EntryRef<'_>) {
    assert_eq!(a.id(), b.id());
    assert_eq!(a.fields, b.fields);
    assert_eq!(a.autotype, b.autotype);
    assert_eq!(a.tags, b.tags);
    assert_eq!(a.custom_data, b.custom_data);
    assert_eq!(a.icon(), b.icon());
    assert_eq!(a.foreground_color, b.foreground_color);
    assert_eq!(a.background_color, b.background_color);
    assert_eq!(a.override_url, b.override_url);
    assert_eq!(a.quality_check, b.quality_check);
    let mut times = a.times.clone();
    times.location_changed = b.times.location_changed;
    assert_eq!(times, b.times, "moving must change no other timestamp");
    assert_eq!(a.attachments().count(), b.attachments().count());
    for (name, attachment) in a.attachments_named() {
        assert_eq!(attachment.data, b.attachment_by_name(name).unwrap().data);
    }
    let ah = a.history.as_ref().map_or(0, |h| h.get_entries().len());
    let bh = b.history.as_ref().map_or(0, |h| h.get_entries().len());
    assert_eq!(ah, bh, "moving must not append a content history revision");
    for i in 0..ah {
        assert!(entry_equivalent(
            &a.historical(i).unwrap(),
            &b.historical(i).unwrap(),
            true
        ));
    }
}
fn save_reopen(vault: &mut Vault) -> Vault {
    vault.save().unwrap();
    let reopened = Vault::open(&json!({"path":vault.path,"password":"demopass"})).unwrap();
    assert!(equivalent(&vault.db, &reopened.db));
    reopened
}

#[test]
fn batch_moves_append_in_deduplicated_payload_order_and_preserve_all_content() {
    let mut f = fixture();
    let before = f.vault.db.clone();
    let icon_count = before.num_custom_icons();
    let attachment_count = before.num_attachments();
    assert_eq!(entry_order(&before, f.target), [f.stay]);
    // Duplicate UUID spellings/columns collapse to the first payload occurrence;
    // an already-present entry is skipped rather than reinserted at the end.
    f.vault.move_entries(&json!({"ids":[f.b.to_string(),f.stay.to_string(),f.a.to_string(),f.b.to_string(),f.a.to_string().to_uppercase()],"group_id":f.target.to_string()})).unwrap();
    assert_eq!(entry_order(&f.vault.db, f.target), [f.stay, f.b, f.a]);
    assert!(entry_order(&f.vault.db, f.source_a).is_empty());
    assert!(entry_order(&f.vault.db, f.source_b).is_empty());
    assert!(f.vault.dirty);
    assert_eq!(f.vault.db.meta, before.meta);
    assert_eq!(f.vault.db.deleted_objects, before.deleted_objects);
    assert_eq!(f.vault.db.num_custom_icons(), icon_count);
    assert_eq!(f.vault.db.num_attachments(), attachment_count);
    for entry in before.iter_all_entries() {
        let moved = f.vault.db.entry(entry.id()).unwrap();
        if [f.a, f.b].contains(&entry.id()) {
            assert_content(&entry, &moved);
            assert_eq!(moved.parent().id(), f.target);
            assert_eq!(moved.previous_parent().unwrap().id(), entry.parent().id());
            assert!(moved.times.location_changed > entry.times.location_changed);
        } else {
            assert!(entry_equivalent(&entry, &moved, false));
        }
    }
    for group in before.iter_all_groups() {
        let current = f.vault.db.group(group.id()).unwrap();
        assert_eq!(group.times, current.times);
        assert!(group.group_ids().eq(current.group_ids()));
    }
    for icon in before.iter_all_custom_icons() {
        let current = f.vault.db.custom_icon(icon.id()).unwrap();
        assert_eq!(icon.data, current.data);
        assert_eq!(icon.name, current.name);
        assert_eq!(icon.last_modification_time, current.last_modification_time);
    }
    let reopened = save_reopen(&mut f.vault);
    assert_eq!(entry_order(&reopened.db, f.target), [f.stay, f.b, f.a]);
    assert_content(
        &before.entry(f.a).unwrap(),
        &reopened.db.entry(f.a).unwrap(),
    );
    assert_content(
        &before.entry(f.b).unwrap(),
        &reopened.db.entry(f.b).unwrap(),
    );
    let snapshot = reopened.json();
    for id in [f.a, f.b, f.stay] {
        let entry = snapshot["entries"]
            .as_array()
            .unwrap()
            .iter()
            .find(|e| e["id"] == id.to_string())
            .unwrap();
        assert_eq!(entry["group_id"], f.target.to_string());
    }
}

#[test]
fn invalid_batches_are_atomic_even_when_a_valid_entry_comes_first() {
    let mut f = fixture();
    let before = f.vault.db.clone();
    let hash = f.vault.disk_hash.clone();
    let missing = EntryId::from_uuid(Uuid::new_v4()).to_string();
    let mut requests = vec![
        json!({"ids":[f.a.to_string(),missing],"group_id":f.target.to_string()}),
        json!({"ids":[f.stay.to_string(),missing],"group_id":f.target.to_string()}),
        json!({"ids":[],"group_id":f.target.to_string()}),
        json!({"ids":[f.a.to_string()]}),
        json!({"ids":[f.a.to_string()],"group_id":GroupId::new().to_string()}),
        json!({"ids":[f.a.to_string()],"group_id":null}),
        json!({"ids":[f.a.to_string()],"group_id":"invalid"}),
        json!({"group_id":f.target.to_string()}),
        json!({"ids":"not-an-array","group_id":f.target.to_string()}),
        json!({"ids":null,"group_id":f.target.to_string()}),
    ];
    for invalid in [
        json!(null),
        json!(true),
        json!(1),
        json!({}),
        json!("invalid"),
        json!(""),
    ] {
        requests.push(json!({"ids":[f.a.to_string(),invalid],"group_id":f.target.to_string()}));
    }
    for request in requests {
        assert!(f.vault.move_entries(&request).is_err(), "{request}");
        assert!(equivalent(&f.vault.db, &before), "{request}");
        assert!(!f.vault.dirty, "{request}");
        assert_eq!(f.vault.disk_hash, hash);
    }
    // An invalid call must also retain an existing dirty edit, rather than
    // clearing it or partially moving the otherwise valid entries.
    f.vault
        .upsert(&json!({"id":f.a.to_string(),"notes":"Unsaved edit"}))
        .unwrap();
    let dirty = f.vault.db.clone();
    assert!(f
        .vault
        .move_entries(&json!({"ids":[f.a.to_string(),missing],"group_id":f.target.to_string()}))
        .is_err());
    assert!(equivalent(&f.vault.db, &dirty));
    assert!(f.vault.dirty);
}

#[test]
fn same_group_batches_are_exact_noops_and_retain_existing_dirty_state() {
    let mut f = fixture();
    let before = f.vault.db.clone();
    move_to(&mut f.vault, &[f.stay, f.stay], f.target).unwrap();
    assert!(equivalent(&f.vault.db, &before));
    assert!(!f.vault.dirty);
    // Establish a real previous parent, then prove a later no-op keeps it.
    move_to(&mut f.vault, &[f.a], f.target).unwrap();
    f.vault = save_reopen(&mut f.vault);
    let before = f.vault.db.clone();
    move_to(&mut f.vault, &[f.a, f.stay, f.a], f.target).unwrap();
    assert!(equivalent(&f.vault.db, &before));
    assert!(!f.vault.dirty);
    assert_eq!(
        f.vault
            .db
            .entry(f.a)
            .unwrap()
            .previous_parent()
            .unwrap()
            .id(),
        f.source_a
    );
    f.vault
        .upsert(&json!({"id":f.stay.to_string(),"notes":"Unsaved target edit"}))
        .unwrap();
    let dirty = f.vault.db.clone();
    move_to(&mut f.vault, &[f.stay, f.a], f.target).unwrap();
    assert!(equivalent(&f.vault.db, &dirty));
    assert!(f.vault.dirty);
}

#[test]
fn root_destination_and_repeated_moves_update_only_actual_previous_parent() {
    let mut f = fixture();
    let before = f.vault.db.clone();
    let existing = entry_order(&before, f.root);
    move_to(&mut f.vault, &[f.b, f.a], f.root).unwrap();
    let mut expected = existing;
    expected.extend([f.b, f.a]);
    assert_eq!(entry_order(&f.vault.db, f.root), expected);
    move_to(&mut f.vault, &[f.b, f.a], f.source_a).unwrap();
    assert_eq!(entry_order(&f.vault.db, f.source_a), [f.b, f.a]);
    for id in [f.a, f.b] {
        assert_eq!(
            f.vault
                .db
                .entry(id)
                .unwrap()
                .previous_parent()
                .unwrap()
                .id(),
            f.root
        );
        assert_content(&before.entry(id).unwrap(), &f.vault.db.entry(id).unwrap());
    }
    let reopened = save_reopen(&mut f.vault);
    assert_eq!(entry_order(&reopened.db, f.source_a), [f.b, f.a]);
    assert_content(
        &before.entry(f.a).unwrap(),
        &reopened.db.entry(f.a).unwrap(),
    );
}
