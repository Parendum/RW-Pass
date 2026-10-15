use keepass::{config::DatabaseVersion, db::fields, Database, DatabaseKey};
use serde_json::{json, Value};
use std::{
    ffi::{CStr, CString},
    fs,
    path::PathBuf,
};
fn invoke(v: Value) -> Value {
    serde_json::from_str(&rw_pass_core::call(&v.to_string())).unwrap()
}
fn ok(v: Value) -> Value {
    let op = v["op"].as_str().unwrap_or("").to_owned();
    let safe_path = v.get("path").cloned();
    let out = invoke(v);
    assert_eq!(out["ok"], true, "{op} {safe_path:?}: {out}");
    out["data"].clone()
}
fn fixture(name: &str) -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("tests/fixtures")
        .join(name)
}
#[test]
fn external_keepass_fixtures_roundtrip_all_model_fields() {
    for filename in [
        "test_db_with_password.kdbx",
        "test_db_kdbx3_with_attachments.kdbx",
        "test_db_kdbx4_with_password_argon2id.kdbx",
        "test_db_kdbx41_features.kdbx",
    ] {
        let key = DatabaseKey::new().with_password("demopass");
        let mut db = Database::parse(&fs::read(fixture(filename)).unwrap(), key.clone())
            .unwrap_or_else(|e| panic!("{filename}: {e:?}"));
        assert!(db.num_entries() > 0);
        if !matches!(db.config.version, DatabaseVersion::KDB4(1)) {
            db.config.version = DatabaseVersion::KDB4(1);
        }
        let mut bytes = Vec::new();
        db.save(&mut bytes, key.clone()).unwrap();
        let reopened = Database::parse(&bytes, key).unwrap();
        assert_eq!(db,reopened,"All represented fields, history, attachments, timestamps and icons must roundtrip for {filename}");
    }
}
#[test]
fn json_crud_save_wrong_password_keyfile_conflicts_and_ffi() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("test.kdbx");
    let created =
        ok(json!({"op":"create","path":path,"password":"test-master-secret","name":"Test vault"}));
    assert_eq!(created["name"], "Test vault");
    let raw = fs::read(&path).unwrap();
    assert!(!raw.windows(18).any(|b| b == b"test-master-secret"));
    ok(json!({"op":"create_group","name":"Web"}));
    let view = ok(json!({"op":"list"}));
    let group = view["groups"]
        .as_array()
        .unwrap()
        .iter()
        .find(|g| g["name"] == "Web")
        .unwrap()["id"]
        .clone();
    let view = ok(
        json!({"op":"upsert_entry","entry":{"group_id":group,"title":"Mail","username":"ana","password":"old secret","url":"https://example.org","notes":"private"}}),
    );
    assert_eq!(view["dirty"], true);
    let id = view["entries"][0]["id"].clone();
    assert_eq!(invoke(json!({"op":"lock"}))["code"], "dirty_vault");
    assert_eq!(
        invoke(json!({"op":"open","path":path,"password":"test-master-secret"}))["code"],
        "dirty_vault"
    );
    assert_eq!(
        invoke(
            json!({"op":"upsert_entry","entry":{"id":id,"group_id":"00000000-0000-0000-0000-000000000000","password":"lost"}})
        )["code"],
        "not_found"
    );
    let view = ok(json!({"op":"upsert_entry","entry":{"id":id,"password":"new secret"}}));
    assert_eq!(view["entries"][0]["title"], "Mail");
    assert_eq!(view["entries"][0]["history_count"], 1);
    ok(json!({"op":"save"}));
    ok(json!({"op":"lock"}));
    assert_eq!(
        invoke(json!({"op":"open","path":path,"password":"wrong"}))["code"],
        "unlock_failed"
    );
    let view = ok(json!({"op":"open","path":path,"password":"test-master-secret"}));
    assert_eq!(view["entries"][0]["password"], "new secret");
    ok(json!({"op":"upsert_entry","entry":{"id":id,"password":"unsaved secret"}}));
    let external = fs::read(fixture("test_db_with_password.kdbx")).unwrap();
    fs::write(&path, &external).unwrap();
    assert_eq!(invoke(json!({"op":"save"}))["code"], "conflict");
    assert_eq!(fs::read(&path).unwrap(), external);
    assert_eq!(
        ok(json!({"op":"list"}))["entries"][0]["password"],
        "unsaved secret"
    );
    let recovered = dir.path().join("recovered.kdbx");
    let recovery = ok(json!({"op":"save_as","path":recovered}));
    assert_eq!(recovery["dirty"], false);
    assert_eq!(
        recovery["path"],
        recovered.canonicalize().unwrap().to_str().unwrap()
    );
    assert_eq!(fs::read(&path).unwrap(), external);
    assert_eq!(invoke(json!({"op":"save_as","path":path}))["ok"], false);
    ok(json!({"op":"lock"}));
    ok(json!({"op":"open","path":recovered,"password":"test-master-secret"}));
    assert_eq!(
        ok(json!({"op":"list"}))["entries"][0]["password"],
        "unsaved secret"
    );
    ok(json!({"op":"lock"}));
    // Composite password+keyfile vaults preserve their key semantics.
    let keypath = fixture("test_db_kdbx4_with_keyfile_v2.keyx");
    let keyvault = dir.path().join("keyfile.kdbx");
    fs::copy(fixture("test_db_kdbx4_with_keyfile_v2.kdbx"), &keyvault).unwrap();
    let view =
        ok(json!({"op":"open","path":keyvault,"password":"demopass","key_file_path":keypath}));
    assert!(!view["entries"].as_array().unwrap().is_empty());
    ok(json!({"op":"create_group","name":"Keyfile group"}));
    ok(json!({"op":"save"}));
    ok(json!({"op":"lock"}));
    ok(json!({"op":"open","path":keyvault,"password":"demopass","key_file_path":keypath}));
    ok(json!({"op":"lock"}));
    let keyonly = dir.path().join("key-only.kdbx");
    ok(json!({"op":"create","path":keyonly,"key_file_path":keypath}));
    ok(json!({"op":"lock"}));
    ok(json!({"op":"open","path":keyonly,"key_file_path":keypath}));
    ok(json!({"op":"lock"}));
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        assert_eq!(
            fs::metadata(&keyonly).unwrap().permissions().mode() & 0o777,
            0o600
        );
    }
    // Public fixtures, not generated by this library, retain attachments/history through CRUD.
    let fixturepath = dir.path().join("attachments.kdbx");
    fs::copy(fixture("test_db_kdbx3_with_attachments.kdbx"), &fixturepath).unwrap();
    let old = Database::parse(
        &fs::read(&fixturepath).unwrap(),
        DatabaseKey::new().with_password("demopass"),
    )
    .unwrap();
    let oldentry = old
        .iter_all_entries()
        .find(|e| e.attachments().count() > 0)
        .unwrap();
    let eid = oldentry.id();
    let old_attach = old.num_attachments();
    ok(json!({"op":"open","path":fixturepath,"password":"demopass"}));
    ok(json!({"op":"upsert_entry","entry":{"id":eid.to_string(),"password":"changed"}}));
    ok(json!({"op":"save"}));
    ok(json!({"op":"lock"}));
    let new = Database::parse(
        &fs::read(&fixturepath).unwrap(),
        DatabaseKey::new().with_password("demopass"),
    )
    .unwrap();
    assert_eq!(new.num_attachments(), old_attach);
    let entry = new.entry(eid).unwrap();
    assert_eq!(entry.get(fields::TITLE), oldentry.get(fields::TITLE));
    let historical = entry.history.as_ref().unwrap().get_entries();
    assert!(historical
        .iter()
        .any(|e| e.get_password() == oldentry.get_password()));
    for (name, attachment) in oldentry.attachments_named() {
        assert_eq!(
            attachment.data.get(),
            entry.attachment_by_name(name).unwrap().data.get()
        );
    }
    ok(json!({"op":"open","path":fixturepath,"password":"demopass"}));
    ok(json!({"op":"delete_entry","id":eid.to_string()}));
    ok(json!({"op":"save"}));
    ok(json!({"op":"lock"}));
    let deleted = Database::parse(
        &fs::read(&fixturepath).unwrap(),
        DatabaseKey::new().with_password("demopass"),
    )
    .unwrap();
    assert!(deleted.entry(eid).is_none());
    assert!(deleted.deleted_objects.contains_key(&eid.uuid()));
    let generated = ok(json!({"op":"generate","length":64}))["password"]
        .as_str()
        .unwrap()
        .to_owned();
    assert_eq!(generated.len(), 64);
    assert!(generated.bytes().any(|c| c.is_ascii_uppercase()));
    assert!(generated.bytes().any(|c| c.is_ascii_lowercase()));
    assert!(generated.bytes().any(|c| c.is_ascii_digit()));
    assert!(generated.bytes().any(|c| !c.is_ascii_alphanumeric()));
    assert_eq!(
        invoke(
            json!({"op":"generate","uppercase":false,"lowercase":false,"digits":false,"symbols":false})
        )["code"],
        "invalid_request"
    );
    assert_eq!(
        invoke(json!({"op":"generate","length":-1}))["code"],
        "invalid_request"
    );
    unsafe {
        let req = CString::new("{\"op\":\"status\"}").unwrap();
        let result = rw_pass_core::rw_call(req.as_ptr());
        assert!(!result.is_null());
        let parsed: Value = serde_json::from_slice(CStr::from_ptr(result).to_bytes()).unwrap();
        assert_eq!(parsed["ok"], true);
        rw_pass_core::rw_free(result);
        let result = rw_pass_core::rw_call(std::ptr::null());
        assert!(!result.is_null());
        rw_pass_core::rw_free(result);
        rw_pass_core::rw_free(std::ptr::null_mut());
    }
    assert_eq!(
        serde_json::from_str::<Value>(&rw_pass_core::call("invalid")).unwrap()["code"],
        "invalid_json"
    );
}
