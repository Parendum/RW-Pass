use super::*;
use keepass::db::{CustomIconId, Icon};

fn png() -> Vec<u8> {
    // Public one-pixel PNG fixture; no downloaded image or network dependency.
    STANDARD.decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+ip1sAAAAASUVORK5CYII=").unwrap()
}
fn database() -> Database {
    let mut db = Database::new();
    // Fast derivation is confined to public test fixtures.
    db.config.kdf_config = KdfConfig::Aes { rounds: 1000 };
    db
}
fn write_fixture(db: &Database, path: &Path) {
    let mut bytes = Vec::new();
    db.save(
        &mut bytes,
        DatabaseKey::new().with_password("icon-test-only"),
    )
    .unwrap();
    std::fs::write(path, bytes).unwrap();
}
fn row<'a>(snapshot: &'a Value, kind: &str, id: &str) -> &'a Value {
    snapshot[kind]
        .as_array()
        .unwrap()
        .iter()
        .find(|row| row["id"] == id)
        .unwrap()
}
fn add_custom(db: &mut Database, image: Vec<u8>) -> (EntryId, CustomIconId) {
    let mut root = db.root_mut();
    let mut entry = root.add_entry();
    let id = entry.id();
    entry.set_protected(fields::TITLE, "Custom image");
    let mut icon = entry.set_icon_custom_new(image);
    icon.name = Some("saved thumbnail.png".into());
    (id, icon.id())
}

#[test]
fn embedded_icons_export_once_and_survive_edit_save_reopen_with_history() {
    let directory = tempfile::tempdir().unwrap();
    let path = directory.path().join("icons.kdbx");
    let mut db = database();
    let image = png();
    let (custom_entry, custom_id) = add_custom(&mut db, image.clone());
    let shared_entry = {
        let mut root = db.root_mut();
        let mut entry = root.add_entry();
        entry.set_protected(fields::TITLE, "Same image");
        entry.set_icon_custom(custom_id).unwrap();
        entry.id()
    };
    let builtin_entry = {
        let mut root = db.root_mut();
        let mut entry = root.add_entry();
        entry.set_protected(fields::TITLE, "Built-in image");
        entry.set_icon_builtin(37);
        entry.id()
    };
    let custom_group = {
        let mut root = db.root_mut();
        root.set_icon_builtin(48);
        let mut group = root.add_group();
        group.name = "Custom group".into();
        group.set_icon_custom(custom_id).unwrap();
        group.id()
    };
    // Unreferenced images must remain in KDBX while not consuming UI payload.
    let (unused_entry, unused_icon) = add_custom(&mut db, png());
    db.entry_mut(unused_entry).unwrap().set_icon_none();
    write_fixture(&db, &path);
    let mut vault = Vault::open(&json!({"path":path,"password":"icon-test-only"})).unwrap();
    let snapshot = vault.json();
    assert_eq!(snapshot["custom_icons"].as_object().unwrap().len(), 1);
    assert_eq!(snapshot["custom_icons_omitted"], 0);
    assert_eq!(
        STANDARD
            .decode(
                snapshot["custom_icons"][custom_id.to_string()]
                    .as_str()
                    .unwrap()
            )
            .unwrap(),
        image
    );
    for id in [custom_entry, shared_entry] {
        let entry = row(&snapshot, "entries", &id.to_string());
        assert!(entry["icon_id"].is_null());
        assert_eq!(entry["custom_icon_uuid"], custom_id.to_string());
    }
    assert_eq!(
        row(&snapshot, "entries", &builtin_entry.to_string())["icon_id"],
        37
    );
    assert!(row(&snapshot, "entries", &builtin_entry.to_string())["custom_icon_uuid"].is_null());
    assert_eq!(
        row(&snapshot, "groups", &custom_group.to_string())["custom_icon_uuid"],
        custom_id.to_string()
    );
    assert_eq!(
        row(&snapshot, "groups", &vault.db.root().id().to_string())["icon_id"],
        48
    );
    assert!(snapshot["custom_icons"]
        .get(unused_icon.to_string())
        .is_none());
    vault
        .upsert(
            &json!({"id":custom_entry.to_string(),"title":"Edited title","password":"new value"}),
        )
        .unwrap();
    vault
        .upsert(&json!({"id":builtin_entry.to_string(),"notes":"Edited notes"}))
        .unwrap();
    vault
        .update_group(&json!({"id":custom_group.to_string(),"name":"Renamed group"}))
        .unwrap();
    vault.save().unwrap();
    let reopened = Vault::open(&json!({"path":path,"password":"icon-test-only"})).unwrap();
    assert!(equivalent(&vault.db, &reopened.db));
    assert_eq!(reopened.db.num_custom_icons(), 2);
    assert_eq!(reopened.db.custom_icon(custom_id).unwrap().data, image);
    assert_eq!(
        reopened.db.custom_icon(custom_id).unwrap().name.as_deref(),
        Some("saved thumbnail.png")
    );
    assert!(reopened.db.custom_icon(unused_icon).is_some());
    assert_eq!(
        reopened.db.entry(builtin_entry).unwrap().icon(),
        Some(&Icon::BuiltIn(37))
    );
    let entry = reopened.db.entry(custom_entry).unwrap();
    assert_eq!(entry.icon(), Some(&Icon::Custom(custom_id)));
    assert_eq!(
        entry.historical(0).unwrap().icon(),
        Some(&Icon::Custom(custom_id))
    );
    assert_eq!(reopened.json()["custom_icons"], snapshot["custom_icons"]);
}

#[test]
fn export_caps_images_and_total_bytes_without_changing_stored_icons() {
    let directory = tempfile::tempdir().unwrap();
    let path = directory.path().join("oversized-icons.kdbx");
    let mut db = database();
    let (oversized_entry, oversized_icon) = add_custom(&mut db, vec![42; MAX_ICON_BYTES + 1]);
    let (_, empty_icon) = add_custom(&mut db, Vec::new());
    for _ in 0..9 {
        add_custom(&mut db, vec![17; MAX_ICON_BYTES]);
    }
    write_fixture(&db, &path);
    let mut vault = Vault::open(&json!({"path":path,"password":"icon-test-only"})).unwrap();
    let before = vault.db.clone();
    let snapshot = vault.json();
    assert_eq!(snapshot["custom_icons"].as_object().unwrap().len(), 8);
    assert_eq!(snapshot["custom_icons_omitted"], 3);
    assert!(snapshot["custom_icons"]
        .get(oversized_icon.to_string())
        .is_none());
    assert!(snapshot["custom_icons"]
        .get(empty_icon.to_string())
        .is_none());
    assert_eq!(
        row(&snapshot, "entries", &oversized_entry.to_string())["custom_icon_uuid"],
        oversized_icon.to_string()
    );
    let exported: usize = snapshot["custom_icons"]
        .as_object()
        .unwrap()
        .values()
        .map(|value| STANDARD.decode(value.as_str().unwrap()).unwrap().len())
        .sum();
    assert_eq!(exported, MAX_SNAPSHOT_ICON_BYTES);
    assert_eq!(
        vault.db, before,
        "snapshot export must never alter the loaded KDBX model"
    );
    assert_eq!(
        vault.json()["custom_icons"],
        snapshot["custom_icons"],
        "budget order must be deterministic"
    );
    vault.upsert(&json!({"id":oversized_entry.to_string(),"notes":"Edited without changing its large icon"})).unwrap();
    vault.save().unwrap();
    let reopened = Vault::open(&json!({"path":path,"password":"icon-test-only"})).unwrap();
    assert!(equivalent(&vault.db, &reopened.db));
    assert_eq!(
        reopened.db.custom_icon(oversized_icon).unwrap().data.len(),
        MAX_ICON_BYTES + 1
    );
    assert!(reopened.db.custom_icon(empty_icon).unwrap().data.is_empty());
    assert_eq!(reopened.db.num_custom_icons(), 11);
}
