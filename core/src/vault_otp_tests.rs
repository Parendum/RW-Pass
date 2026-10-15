use super::*;

const SEED: &str = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ";
struct Fixture {
    _directory: tempfile::TempDir,
    vault: Vault,
    id: EntryId,
}
fn fixture() -> Fixture {
    let directory = tempfile::tempdir().unwrap();
    let path = directory.path().join("otp.kdbx");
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
        .find(|e| e.attachments().count() > 0)
        .unwrap()
        .id();
    {
        let mut entry = vault.db.entry_mut(id).unwrap();
        entry.set_protected("unrelated custom secret", "retain this field");
        entry.set_protected("HmacOtp-Secret-Base32", "MY======");
        entry.set_unprotected("HmacOtp-Counter", "42");
    }
    vault.dirty = true;
    vault.save().unwrap();
    Fixture {
        _directory: directory,
        vault,
        id,
    }
}
fn reopen(vault: &mut Vault) -> Vault {
    vault.save().unwrap();
    let reopened = Vault::open(&json!({"path":vault.path,"password":"demopass"})).unwrap();
    assert!(equivalent(&vault.db, &reopened.db));
    reopened
}
fn request(id: EntryId) -> Value {
    json!({"id":id.to_string()})
}

#[test]
fn otp_set_edit_remove_preserves_unrelated_fields_history_and_encrypted_roundtrip() {
    let mut f = fixture();
    let before = f.vault.db.clone();
    f.vault.otp_set(&json!({"id":f.id.to_string(),"config":{"secret":SEED,"algorithm":"SHA256","digits":8,"period":60}})).unwrap();
    let entry = f.vault.db.entry(f.id).unwrap();
    let original = before.entry(f.id).unwrap();
    assert!(entry.fields["otp"].is_protected());
    assert_eq!(
        entry.get("unrelated custom secret"),
        original.get("unrelated custom secret")
    );
    assert_eq!(entry.get("HmacOtp-Secret-Base32"), Some("MY======"));
    assert_eq!(entry.get("HmacOtp-Counter"), Some("42"));
    assert_eq!(entry.attachments().count(), original.attachments().count());
    assert_eq!(
        entry.history.as_ref().unwrap().get_entries().len(),
        original
            .history
            .as_ref()
            .map_or(0, |h| h.get_entries().len())
            + 1
    );
    let snapshot = f.vault.json();
    assert!(!snapshot.to_string().contains(SEED));
    let shown = snapshot["entries"]
        .as_array()
        .unwrap()
        .iter()
        .find(|e| e["id"] == f.id.to_string())
        .unwrap();
    assert_eq!(shown["otp"], json!({"configured":true,"valid":true}));
    assert_eq!(
        f.vault.otp_get(&request(f.id)).unwrap()["algorithm"],
        "SHA256"
    );
    assert!(!f
        .vault
        .otp_code(&request(f.id))
        .unwrap()
        .to_string()
        .contains("secret"));
    f.vault = reopen(&mut f.vault);
    assert!(!std::fs::read(&f.vault.path)
        .unwrap()
        .windows(SEED.len())
        .any(|bytes| bytes == SEED.as_bytes()));
    f.vault
        .upsert(
            &json!({"id":f.id.to_string(),"title":"Renamed entry","password":"edited password"}),
        )
        .unwrap();
    assert_eq!(f.vault.otp_get(&request(f.id)).unwrap()["secret"], SEED);
    f.vault = reopen(&mut f.vault);
    f.vault.otp_remove(&request(f.id)).unwrap();
    assert!(otp::FIELDS
        .iter()
        .all(|field| f.vault.db.entry(f.id).unwrap().get(field).is_none()));
    let entry = f.vault.db.entry(f.id).unwrap();
    assert_eq!(entry.get("HmacOtp-Counter"), Some("42"));
    assert_eq!(
        entry.get("unrelated custom secret"),
        Some("retain this field")
    );
    assert!(entry
        .history
        .as_ref()
        .unwrap()
        .get_entries()
        .iter()
        .any(|old| old.get("otp").is_some()));
    f.vault = reopen(&mut f.vault);
    // HOTP remains an independent credential, visibly unsupported rather than erased.
    assert_eq!(
        f.vault.otp_get(&request(f.id)).unwrap_err().code,
        "unsupported_otp"
    );
}

#[test]
fn polling_invalid_mutations_and_unchanged_updates_preserve_model_and_dirty_state() {
    let mut f = fixture();
    let empty_before = f.vault.db.clone();
    f.vault.otp_remove(&request(f.id)).unwrap();
    assert!(!f.vault.dirty);
    assert!(equivalent(&empty_before, &f.vault.db));
    let set = json!({"id":f.id.to_string(),"config":{"secret":SEED}});
    f.vault.otp_set(&set).unwrap();
    f.vault.save().unwrap();
    let before = f.vault.db.clone();
    for _ in 0..4 {
        f.vault.otp_get(&request(f.id)).unwrap();
        f.vault.otp_code(&request(f.id)).unwrap();
        f.vault.json();
    }
    f.vault.otp_set(&set).unwrap();
    assert!(!f.vault.dirty);
    assert!(equivalent(&before, &f.vault.db));
    for request in [
        json!({"id":f.id.to_string(),"config":{"secret":"invalid!"}}),
        json!({"id":f.id.to_string(),"config":{"secret":SEED,"period":0}}),
        json!({"id":Uuid::new_v4().to_string(),"config":{"secret":SEED}}),
        json!({"id":"invalid","config":{"secret":SEED}}),
    ] {
        assert!(f.vault.otp_set(&request).is_err());
        assert!(equivalent(&before, &f.vault.db));
        assert!(!f.vault.dirty);
    }
    // No OTP and no HOTP returns null, with removal a no-op.
    let other = f
        .vault
        .db
        .iter_all_entries()
        .find(|entry| entry.id() != f.id)
        .unwrap()
        .id();
    assert!(f.vault.otp_get(&request(other)).unwrap().is_null());
    assert_eq!(
        f.vault.otp_code(&request(other)).unwrap_err().code,
        "otp_not_configured"
    );
}

#[test]
fn legacy_formats_normalize_and_conflicts_require_explicit_replacement() {
    let mut f = fixture();
    for fields in [
        vec![("TOTP Seed", SEED), ("TOTP Settings", "60;8")],
        vec![("otp", "key=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&size=8&step=60")],
        vec![
            ("TimeOtp-Secret-Base32", SEED),
            ("TimeOtp-Length", "8"),
            ("TimeOtp-Period", "60"),
            ("TimeOtp-Algorithm", "HMAC-SHA-1"),
        ],
        vec![
            ("TimeOtp-Secret", "12345678901234567890"),
            ("TimeOtp-Length", "8"),
            ("TimeOtp-Period", "60"),
        ],
        vec![
            (
                "TimeOtp-Secret-Hex",
                "3132333435363738393031323334353637383930",
            ),
            ("TimeOtp-Length", "8"),
            ("TimeOtp-Period", "60"),
        ],
        vec![
            ("TimeOtp-Secret-Base64", "MTIzNDU2Nzg5MDEyMzQ1Njc4OTA="),
            ("TimeOtp-Length", "8"),
            ("TimeOtp-Period", "60"),
        ],
    ] {
        {
            let mut entry = f.vault.db.entry_mut(f.id).unwrap();
            for name in otp::FIELDS {
                entry.fields.remove(name);
            }
            for (name, value) in fields {
                entry.set_protected(name, value);
            }
        }
        let config = f.vault.otp_get(&request(f.id)).unwrap();
        assert_eq!(
            config,
            json!({"secret":SEED,"digits":8,"period":60,"algorithm":"SHA1","steam":false})
        );
        f.vault
            .otp_set(&json!({"id":f.id.to_string(),"config":config}))
            .unwrap();
        assert!(otp::FIELDS[1..].iter().all(|field| f
            .vault
            .db
            .entry(f.id)
            .unwrap()
            .get(field)
            .is_none()));
        f.vault = reopen(&mut f.vault);
    }
    {
        let mut entry = f.vault.db.entry_mut(f.id).unwrap();
        entry.set_protected("TOTP Seed", "MY");
        entry.set_unprotected("TOTP Settings", "30;6");
    }
    assert_eq!(
        f.vault.otp_get(&request(f.id)).unwrap_err().code,
        "invalid_otp"
    );
    f.vault
        .otp_set(&json!({"id":f.id.to_string(),"config":{"secret":SEED}}))
        .unwrap();
    assert_eq!(f.vault.otp_get(&request(f.id)).unwrap()["secret"], SEED);
    f.vault = reopen(&mut f.vault);
    assert!(f.vault.db.entry(f.id).unwrap().get("TOTP Seed").is_none());
}
