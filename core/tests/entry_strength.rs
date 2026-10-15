use keepass::{config::KdfConfig, db::fields, Database, DatabaseKey};
use serde_json::{json, Value};
fn invoke(value: Value) -> Value {
    serde_json::from_str(&rw_pass_core::call(&value.to_string())).unwrap()
}
fn ok(value: Value) -> Value {
    let result = invoke(value);
    assert_eq!(result["ok"], true);
    result["data"].clone()
}

#[test]
fn strength_is_session_only_lazy_private_read_only_and_respects_empty_unsupported_excluded() {
    let directory = tempfile::tempdir().unwrap();
    let path = directory.path().join("strength.kdbx");
    let mut db = Database::new();
    db.config.kdf_config = KdfConfig::Aes { rounds: 1000 };
    let mut ids = Vec::new();
    for (name, password, enabled) in [
        ("Weak", "password", true),
        (
            "Strong",
            "zzW-zBsAM8K$EZLR=3I]+gUvM}o}D4k_:#7Cc*Jkl,tn0nydF4",
            true,
        ),
        ("Empty", "", true),
        ("Nul", "private\0suffix", true),
        ("Excluded", "excluded fixture password", false),
    ] {
        let mut root = db.root_mut();
        let mut entry = root.add_entry();
        entry.set_protected(fields::TITLE, name);
        entry.set_protected(fields::PASSWORD, password);
        entry.quality_check = enabled;
        ids.push(entry.id().to_string());
    }
    {
        let mut root = db.root_mut();
        let mut entry = root.add_entry();
        entry.set_protected(fields::PASSWORD, "x".repeat(1025));
        ids.push(entry.id().to_string());
    }
    let mut bytes = Vec::new();
    db.save(
        &mut bytes,
        DatabaseKey::new().with_password("disposable fixture master"),
    )
    .unwrap();
    std::fs::write(&path, &bytes).unwrap();
    assert_eq!(
        invoke(json!({"op":"entry_strength","id":ids[0]}))["code"],
        "locked"
    );
    let before = ok(json!({"op":"open","path":path,"password":"disposable fixture master"}));
    assert!(before["entries"]
        .as_array()
        .unwrap()
        .iter()
        .all(|entry| entry.get("entropy_bits").is_none()));
    let weak = ok(json!({"op":"entry_strength","id":ids[0]}));
    assert_eq!(
        weak,
        json!({"empty":false,"entropy_bits":1.0,"quality":"Poor"})
    );
    let strong = ok(json!({"op":"entry_strength","id":ids[1]}));
    assert!(strong["entropy_bits"].as_f64().unwrap() > 250.0);
    assert_eq!(strong["quality"], "Excellent");
    assert!(strong.get("password").is_none());
    assert_eq!(
        ok(json!({"op":"entry_strength","id":ids[2]})),
        json!({"empty":true,"entropy_bits":null,"quality":null})
    );
    for index in [3, 5] {
        assert_eq!(
            ok(json!({"op":"entry_strength","id":ids[index]})),
            json!({"empty":false,"entropy_bits":null,"quality":null,"error":"Strength unavailable"})
        );
    }
    assert_eq!(
        ok(json!({"op":"entry_strength","id":ids[4]})),
        json!({"empty":false,"excluded":true,"entropy_bits":null,"quality":null})
    );
    assert_eq!(
        invoke(json!({"op":"entry_strength","id":"invalid"}))["code"],
        "invalid_id"
    );
    assert_eq!(
        invoke(json!({"op":"entry_strength","id":uuid::Uuid::new_v4().to_string()}))["code"],
        "not_found"
    );
    assert_eq!(ok(json!({"op":"list"})), before);
    assert_eq!(std::fs::read(&path).unwrap(), bytes);
    assert_eq!(ok(json!({"op":"status"}))["dirty"], false);
    ok(json!({"op":"lock"}));
    assert_eq!(
        invoke(json!({"op":"entry_strength","id":ids[1]}))["code"],
        "locked"
    );
}
