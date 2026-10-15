use super::*;
use keepass::db::{AutoType, AutoTypeAssociation, Color, CustomDataItem, CustomDataValue};

fn row(snapshot: &Value, id: EntryId) -> &Value {
    snapshot["entries"]
        .as_array()
        .unwrap()
        .iter()
        .find(|row| row["id"] == id.to_string())
        .unwrap()
}

#[test]
fn snapshot_metadata_from_real_fixture_is_sorted_utc_private_and_preserved() {
    let directory = tempfile::tempdir().unwrap();
    let path = directory.path().join("metadata.kdbx");
    std::fs::write(
        &path,
        include_bytes!("../tests/fixtures/test_db_kdbx3_with_attachments.kdbx"),
    )
    .unwrap();
    let mut vault = Vault::open(&json!({"path":path,"password":"demopass"})).unwrap();
    vault.db.config.version = DatabaseVersion::KDB4(1);
    vault.db.config.kdf_config = KdfConfig::Aes { rounds: 1000 };
    let id = vault
        .db
        .iter_all_entries()
        .find(|entry| entry.attachments().count() > 0)
        .unwrap()
        .id();
    {
        let mut entry = vault.db.entry_mut(id).unwrap();
        entry.times.creation = Some(Times::epoch() + std::time::Duration::from_secs(3600));
        entry.times.last_modification = Some(Times::epoch() + std::time::Duration::from_secs(7200));
        entry.times.expiry = Some(Times::epoch() + std::time::Duration::from_secs(172800));
        entry.times.expires = Some(true);
        entry.background_color = Some(Color {
            r: 0x12,
            g: 0xab,
            b: 0xff,
        });
        entry.set_protected("custom secret column", "private fixture value");
        entry.add_attachment(
            "z-🔐.bin",
            keepass::db::Value::protected(b"attachment-private-payload".to_vec()),
        );
        entry.add_attachment(
            "A-first.txt",
            keepass::db::Value::unprotected(b"public test payload".to_vec()),
        );
    }
    let null_id = {
        let mut root = vault.db.root_mut();
        let mut entry = root.add_entry();
        entry.set_protected(fields::TITLE, "No dates");
        entry.times = Times::default();
        entry.id()
    };
    vault.dirty = true;
    vault.save().unwrap();
    let before = vault.db.clone();
    let disk = std::fs::read(&path).unwrap();
    let snapshot = vault.json();
    let entry = row(&snapshot, id);
    assert_eq!(entry["created_at"], "1970-01-01T01:00:00Z");
    assert_eq!(entry["modified_at"], "1970-01-01T02:00:00Z");
    assert_eq!(entry["expires_at"], "1970-01-03T00:00:00Z");
    assert_eq!(entry["expires"], true);
    assert_eq!(entry["background_color"], "#12ABFF");
    let mut names: Vec<_> = before
        .entry(id)
        .unwrap()
        .attachments_named()
        .map(|(name, _)| name.to_owned())
        .collect();
    names.sort_unstable();
    assert_eq!(entry["attachment_names"], json!(names));
    assert_eq!(entry["attachment_count"], names.len());
    assert!(entry["size_bytes"].as_u64().unwrap() > 0);
    for name in [
        "created_at",
        "modified_at",
        "expires_at",
        "background_color",
    ] {
        assert!(row(&snapshot, null_id)[name].is_null());
    }
    assert_eq!(row(&snapshot, null_id)["expires"], false);
    assert_eq!(row(&snapshot, null_id)["attachment_names"], json!([]));
    assert!(entry.get("entropy_bits").is_none());
    assert!(entry.get("quality").is_none());
    let serialized = snapshot.to_string();
    assert!(!serialized.contains("private fixture value"));
    assert!(!serialized.contains("attachment-private-payload"));
    assert!(equivalent(&before, &vault.db));
    assert!(!vault.dirty);
    assert_eq!(std::fs::read(&path).unwrap(), disk);
    let reopened = Vault::open(&json!({"path":path,"password":"demopass"})).unwrap();
    assert!(equivalent(&before, &reopened.db));
    assert_eq!(snapshot, reopened.json());
}

#[test]
fn size_matches_keepassxc_current_content_sum_excluding_history_icons_and_structure() {
    let mut db = Database::new();
    let id = {
        let mut root = db.root_mut();
        let mut entry = root.add_entry();
        entry.set_protected(fields::TITLE, "α");
        entry.set_protected(fields::PASSWORD, "old");
        entry.set_protected("Extra", "private");
        entry.add_attachment("b.bin", keepass::db::Value::protected(vec![1, 2, 3, 4]));
        entry.add_attachment("a.txt", keepass::db::Value::unprotected(vec![1, 2, 3]));
        entry.tags = vec!["é;z".into(), "x,y\tq".into()];
        entry.autotype = Some(AutoType {
            default_sequence: Some("excluded default sequence".into()),
            associations: vec![AutoTypeAssociation {
                window: "界".into(),
                sequence: "{PASSWORD}".into(),
            }],
            ..AutoType::default()
        });
        entry.custom_data.insert(
            "k".into(),
            CustomDataItem {
                value: Some(CustomDataValue::String("ø".into())),
                ..Default::default()
            },
        );
        entry.custom_data.insert(
            "binary".into(),
            CustomDataItem {
                value: Some(CustomDataValue::Binary(vec![7, 8, 9])),
                ..Default::default()
            },
        );
        entry.set_icon_custom_new(vec![0; 256]);
        entry
            .track_changes()
            .set_protected(fields::PASSWORD, "hidden");
        entry.id()
    };
    assert_eq!(entry_size(&db.entry(id).unwrap()), 81);
    assert_eq!(
        db.entry(id)
            .unwrap()
            .history
            .as_ref()
            .unwrap()
            .get_entries()
            .len(),
        1
    );
}
