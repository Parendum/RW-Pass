use super::*;
use keepass::db::{CustomIconId, Value as ProtectedValue};

struct Tree {
    _directory: tempfile::TempDir,
    vault: Vault,
    root: GroupId,
    a: GroupId,
    b: GroupId,
    c: GroupId,
    bin: GroupId,
    a1: GroupId,
    a2: GroupId,
    b1: GroupId,
    b2: GroupId,
    entry: EntryId,
    icon: CustomIconId,
}
fn add_group(db: &mut Database, parent: GroupId, name: &str) -> GroupId {
    let mut parent = db.group_mut(parent).unwrap();
    let mut group = parent.add_group();
    group.name = name.into();
    group.id()
}
fn fixture() -> Tree {
    let directory = tempfile::tempdir().unwrap();
    let path = directory.path().join("ordered-groups.kdbx");
    let mut db = Database::new();
    db.config.kdf_config = KdfConfig::Aes { rounds: 1000 };
    let root = db.root().id();
    let a = add_group(&mut db, root, "Zebra");
    let b = add_group(&mut db, root, "alpha");
    let c = add_group(&mut db, root, "Beta");
    let bin = add_group(&mut db, root, "Recycle Bin");
    let a1 = add_group(&mut db, a, "Zulu");
    let a2 = add_group(&mut db, a, "echo");
    let b1 = add_group(&mut db, b, "childZ");
    let b2 = add_group(&mut db, b, "Childa");
    let icon = {
        let mut group = db.group_mut(a).unwrap();
        group.notes = Some("Preserved group notes".into());
        group.tags = vec!["tag one".into(), "tag two".into()];
        group.set_icon_custom_new(vec![1, 2, 3, 4]).id()
    };
    db.group_mut(a1).unwrap().set_icon_builtin(30);
    let entry = {
        let mut group = db.group_mut(a1).unwrap();
        let mut entry = group.add_entry();
        entry.set_protected(fields::TITLE, "Subtree entry");
        entry.set_protected(fields::PASSWORD, "original private value");
        entry.set_protected("custom field", "custom private value");
        entry.add_attachment(
            "sample.txt",
            ProtectedValue::protected(b"attachment bytes".to_vec()),
        );
        entry.set_icon_custom(icon).unwrap();
        entry.id()
    };
    db.entry_mut(entry)
        .unwrap()
        .track_changes()
        .set_protected(fields::PASSWORD, "current private value");
    db.meta.recyclebin_enabled = Some(true);
    db.meta.recyclebin_uuid = Some(bin.uuid());
    let past = Times::now() - std::time::Duration::from_secs(3600);
    db.foreach_group_mut(|mut group| {
        group.times.location_changed = Some(past);
        group.times.last_modification = Some(past);
    });
    let mut bytes = Vec::new();
    db.save(
        &mut bytes,
        DatabaseKey::new().with_password("group-test-only"),
    )
    .unwrap();
    std::fs::write(&path, bytes).unwrap();
    let vault = Vault::open(&json!({"path":path,"password":"group-test-only"})).unwrap();
    Tree {
        _directory: directory,
        vault,
        root,
        a,
        b,
        c,
        bin,
        a1,
        a2,
        b1,
        b2,
        entry,
        icon,
    }
}
fn children(vault: &Vault, parent: GroupId) -> Vec<GroupId> {
    vault.db.group(parent).unwrap().group_ids().collect()
}
fn ids(snapshot: &Value) -> Vec<String> {
    snapshot["groups"]
        .as_array()
        .unwrap()
        .iter()
        .map(|g| g["id"].as_str().unwrap().to_owned())
        .collect()
}
fn moved(vault: &mut Vault, id: GroupId, parent: GroupId, index: Value) -> Result<()> {
    vault.move_group(&json!({"id":id.to_string(),"parent_id":parent.to_string(),"index":index}))
}
fn reopen(vault: &mut Vault) -> Vault {
    vault.save().unwrap();
    Vault::open(&json!({"path":vault.path,"password":"group-test-only"})).unwrap()
}

#[test]
fn snapshots_follow_saved_preorder_and_same_parent_slots_match_keepassxc() {
    let mut t = fixture();
    let expected = [t.root, t.a, t.a1, t.a2, t.b, t.b1, t.b2, t.c, t.bin];
    assert_eq!(ids(&t.vault.json()), expected.map(|id| id.to_string()));
    // Slot 3 is before Beta's original following sibling, not index 3 after removal.
    moved(&mut t.vault, t.a, t.root, json!(3)).unwrap();
    assert_eq!(children(&t.vault, t.root), [t.b, t.c, t.a, t.bin]);
    assert!(t.vault.db.group(t.a).unwrap().previous_parent().is_none());
    let disk = reopen(&mut t.vault);
    assert_eq!(children(&disk, t.root), [t.b, t.c, t.a, t.bin]);
    assert!(equivalent(&t.vault.db, &disk.db));
    moved(&mut t.vault, t.a, t.root, json!(0)).unwrap();
    assert_eq!(children(&t.vault, t.root), [t.a, t.b, t.c, t.bin]);
    moved(&mut t.vault, t.a, t.root, json!(-1)).unwrap();
    assert_eq!(children(&t.vault, t.root), [t.b, t.c, t.bin, t.a]);
    t.vault
        .move_group(&json!({"id":t.b.to_string(),"parent_id":t.root.to_string()}))
        .unwrap();
    assert_eq!(children(&t.vault, t.root), [t.c, t.bin, t.a, t.b]);
    let disk = reopen(&mut t.vault);
    assert_eq!(children(&disk, t.root), [t.c, t.bin, t.a, t.b]);
}

#[test]
fn moving_subtrees_preserves_entries_history_icons_and_tracks_only_location() {
    let mut t = fixture();
    let before = t.vault.db.clone();
    let old = before.group(t.a).unwrap();
    moved(&mut t.vault, t.a, t.b, json!(1)).unwrap();
    assert_eq!(children(&t.vault, t.root), [t.b, t.c, t.bin]);
    assert_eq!(children(&t.vault, t.b), [t.b1, t.a, t.b2]);
    assert_eq!(children(&t.vault, t.a), [t.a1, t.a2]);
    let group = t.vault.db.group(t.a).unwrap();
    assert_eq!(group.parent().unwrap().id(), t.b);
    assert_eq!(group.previous_parent().unwrap().id(), t.root);
    assert!(group.times.location_changed > old.times.location_changed);
    assert_eq!(group.times.last_modification, old.times.last_modification);
    assert_eq!(group.notes, old.notes);
    assert_eq!(group.tags, old.tags);
    assert_eq!(group.icon(), old.icon());
    assert_eq!(group.custom_data, old.custom_data);
    for entry in before.iter_all_entries() {
        assert!(entry_equivalent(
            &entry,
            &t.vault.db.entry(entry.id()).unwrap(),
            false
        ));
    }
    assert_eq!(
        t.vault.db.custom_icon(t.icon).unwrap().data,
        before.custom_icon(t.icon).unwrap().data
    );
    assert_eq!(t.vault.db.entry(t.entry).unwrap().parent().id(), t.a1);
    let disk = reopen(&mut t.vault);
    assert!(equivalent(&t.vault.db, &disk.db));
    assert_eq!(children(&disk, t.b), [t.b1, t.a, t.b2]);
    assert_eq!(
        disk.db.group(t.a).unwrap().previous_parent().unwrap().id(),
        t.root
    );
    assert_eq!(disk.db.entry(t.entry).unwrap().attachments().count(), 1);
    assert_eq!(
        disk.db
            .entry(t.entry)
            .unwrap()
            .history
            .as_ref()
            .unwrap()
            .get_entries()
            .len(),
        1
    );
    // Reordering within the new parent must retain the previous actual parent.
    moved(&mut t.vault, t.a, t.b, json!(0)).unwrap();
    assert_eq!(
        t.vault
            .db
            .group(t.a)
            .unwrap()
            .previous_parent()
            .unwrap()
            .id(),
        t.root
    );
}

#[test]
fn invalid_moves_and_same_position_noops_do_not_mutate_or_dirty_the_vault() {
    let mut t = fixture();
    let before = t.vault.db.clone();
    let order = ids(&t.vault.json());
    let missing = GroupId::new().to_string();
    let mut invalid = vec![
        json!({"id":t.root.to_string(),"parent_id":t.a.to_string()}),
        json!({"id":t.a.to_string(),"parent_id":t.a.to_string()}),
        json!({"id":t.a.to_string(),"parent_id":t.a1.to_string()}),
        json!({"id":missing,"parent_id":t.root.to_string()}),
        json!({"id":t.a.to_string(),"parent_id":missing}),
        json!({"id":"not-a-uuid","parent_id":t.root.to_string()}),
        json!({"id":t.a.to_string()}),
        json!({"id":t.a.to_string(),"parent_id":null}),
    ];
    for index in [
        json!(-2),
        json!(5),
        json!(1.0),
        json!(null),
        json!(true),
        json!("1"),
        json!(u64::MAX),
    ] {
        invalid.push(json!({"id":t.a.to_string(),"parent_id":t.root.to_string(),"index":index}));
    }
    for request in invalid {
        assert!(t.vault.move_group(&request).is_err(), "{request}");
        assert_eq!(t.vault.db, before, "{request}");
        assert_eq!(ids(&t.vault.json()), order, "{request}");
        assert!(!t.vault.dirty, "{request}");
    }
    for index in [0, 1] {
        moved(&mut t.vault, t.a, t.root, json!(index)).unwrap();
        assert!(equivalent(&t.vault.db, &before));
        assert!(!t.vault.dirty);
    }
    moved(&mut t.vault, t.bin, t.root, json!(-1)).unwrap();
    moved(&mut t.vault, t.bin, t.root, json!(4)).unwrap();
    t.vault
        .move_group(&json!({"id":t.bin.to_string(),"parent_id":t.root.to_string()}))
        .unwrap();
    assert!(equivalent(&t.vault.db, &before));
    assert!(!t.vault.dirty);
}

#[test]
fn recursive_sort_keeps_recycle_bin_last_metadata_intact_and_persists_order() {
    let mut t = fixture();
    let before = t.vault.db.clone();
    t.vault
        .sort_groups(&json!({"id":t.root.to_string(),"descending":false}))
        .unwrap();
    assert_eq!(children(&t.vault, t.root), [t.b, t.c, t.a, t.bin]);
    assert_eq!(children(&t.vault, t.a), [t.a2, t.a1]);
    assert_eq!(children(&t.vault, t.b), [t.b2, t.b1]);
    for group in before.iter_all_groups() {
        let sorted = t.vault.db.group(group.id()).unwrap();
        assert_eq!(group.times, sorted.times);
        assert_eq!(
            group.previous_parent().map(|p| p.id()),
            sorted.previous_parent().map(|p| p.id())
        );
        assert_eq!(group.icon(), sorted.icon());
        assert_eq!(group.notes, sorted.notes);
        assert!(group.entry_ids().eq(sorted.entry_ids()));
    }
    for entry in before.iter_all_entries() {
        assert!(entry_equivalent(
            &entry,
            &t.vault.db.entry(entry.id()).unwrap(),
            false
        ));
    }
    let disk = reopen(&mut t.vault);
    assert!(equivalent(&t.vault.db, &disk.db));
    t.vault
        .sort_groups(&json!({"id":t.root.to_string(),"descending":false}))
        .unwrap();
    assert!(!t.vault.dirty, "already sorted hierarchy is a no-op");
    t.vault
        .sort_groups(&json!({"id":t.root.to_string(),"descending":true}))
        .unwrap();
    assert_eq!(children(&t.vault, t.root), [t.a, t.c, t.b, t.bin]);
    assert_eq!(children(&t.vault, t.a), [t.a1, t.a2]);
    assert_eq!(children(&t.vault, t.b), [t.b1, t.b2]);
    let disk = reopen(&mut t.vault);
    assert_eq!(children(&disk, t.root), [t.a, t.c, t.b, t.bin]);
    assert!(equivalent(&t.vault.db, &disk.db));
    // Sorting a subtree does not reorder its siblings or the other branches.
    t.vault
        .sort_groups(&json!({"id":t.a.to_string(),"descending":false}))
        .unwrap();
    assert_eq!(children(&t.vault, t.root), [t.a, t.c, t.b, t.bin]);
    assert_eq!(children(&t.vault, t.b), [t.b1, t.b2]);
    assert_eq!(children(&t.vault, t.a), [t.a2, t.a1]);
}

#[test]
fn reorder_helper_and_preservation_verifier_validate_exact_sibling_sequences() {
    let mut t = fixture();
    let before = t.vault.db.clone();
    for order in [
        vec![t.a, t.b],
        vec![t.a, t.a, t.c, t.bin],
        vec![t.a, t.b, t.c, t.a1],
    ] {
        assert!(t.vault.db.root_mut().reorder_children(&order).is_err());
        assert!(equivalent(&t.vault.db, &before));
    }
    assert!(!t
        .vault
        .db
        .root_mut()
        .reorder_children(&[t.a, t.b, t.c, t.bin])
        .unwrap());
    assert!(t
        .vault
        .db
        .root_mut()
        .reorder_children(&[t.bin, t.c, t.b, t.a])
        .unwrap());
    assert!(
        !equivalent(&t.vault.db, &before),
        "IndexSet equality alone would miss an order change"
    );
    for request in [
        json!({"id":t.root.to_string()}),
        json!({"id":t.root.to_string(),"descending":"false"}),
        json!({"id":GroupId::new().to_string(),"descending":false}),
    ] {
        let snapshot = t.vault.db.clone();
        assert!(t.vault.sort_groups(&request).is_err());
        assert!(equivalent(&t.vault.db, &snapshot));
    }
}
