use keepass::{config::KdfConfig, db::fields, Database, DatabaseKey};
use serde_json::{json, Value};

const KEY: &str = "AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE=";
fn call(value: Value) -> Value {
    let result: Value = serde_json::from_str(&rw_pass_core::call(&value.to_string())).unwrap();
    assert_eq!(result["ok"], true);
    result["data"].clone()
}
fn request(association: &Value, value: Value) -> Value {
    call(json!({"op":"browser_request","association":association,"request":value}))
}
fn approve(token: &Value) -> Value {
    call(json!({"op":"browser_complete","token":token,"approved":true}))
}

#[test]
fn protocol_session_guards_lock_reopen_cancel_and_mutations_invalidate_approvals() {
    let directory = tempfile::tempdir().unwrap();
    let path = directory.path().join("browser-session.kdbx");
    let mut db = Database::new();
    db.config.kdf_config = KdfConfig::Aes { rounds: 1000 };
    let id = {
        let mut root = db.root_mut();
        let mut entry = root.add_entry();
        entry.set_protected(fields::TITLE, "Disposable session test");
        entry.set_protected(fields::PASSWORD, "never return before approval");
        entry.set_protected(fields::URL, "https://example.org/path");
        entry.id().to_string()
    };
    let mut bytes = Vec::new();
    db.save(
        &mut bytes,
        DatabaseKey::new().with_password("disposable master"),
    )
    .unwrap();
    std::fs::write(&path, bytes).unwrap();
    assert_eq!(
        request(&Value::Null, json!({"action":"get-databasehash"}))["response"]["errorCode"],
        1
    );
    call(json!({"op":"open","path":path,"password":"disposable master"}));
    let pending = request(
        &Value::Null,
        json!({"action":"associate","key":KEY,"idKey":KEY}),
    );
    let result = call(
        json!({"op":"browser_complete","token":pending["approval"]["token"],"approved":true,"name":"session browser"}),
    );
    assert_eq!(result["response"]["success"], "true");
    let association = json!({"id":"session browser","key":KEY});
    let login = json!({"action":"get-logins","url":"https://example.org"});
    let pending = request(&association, login.clone());
    call(json!({"op":"list"}));
    let result = call(
        json!({"op":"browser_complete","token":pending["approval"]["token"],"approved":true,"entry_ids":[id]}),
    );
    assert_eq!(
        result["response"]["entries"][0]["password"],
        "never return before approval"
    );
    let pending = request(&association, login.clone());
    call(json!({"op":"browser_cancel"}));
    assert_eq!(
        approve(&pending["approval"]["token"])["response"]["errorCode"],
        6
    );
    let pending = request(&association, login.clone());
    call(json!({"op":"upsert_entry","entry":{"id":id,"notes":"unrelated edit"}}));
    call(json!({"op":"save"}));
    assert_eq!(
        approve(&pending["approval"]["token"])["response"]["errorCode"],
        6
    );
    let pending = request(&association, login.clone());
    call(json!({"op":"lock"}));
    assert_eq!(
        approve(&pending["approval"]["token"])["response"]["errorCode"],
        1
    );
    call(json!({"op":"open","path":path,"password":"disposable master"}));
    assert_eq!(
        approve(&pending["approval"]["token"])["response"]["errorCode"],
        6
    );
    assert_eq!(
        request(
            &Value::Null,
            json!({"action":"test-associate","id":"session browser","key":KEY})
        )["response"]["success"],
        "true"
    );
    let pending = request(&association, login);
    call(json!({"op":"open","path":path,"password":"disposable master"}));
    assert_eq!(
        approve(&pending["approval"]["token"])["response"]["errorCode"],
        6
    );
    call(json!({"op":"lock"}));
}
