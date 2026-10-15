use keepass::{
    config::{DatabaseVersion, KdfConfig},
    db::{CustomDataItem, CustomDataValue},
    Database, DatabaseKey,
};
use serde_json::{json, Value};
use std::fs;

const PREFIX: &str = "RWPass.Browser.Key.";
const KEY_A: &str = "AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE=";
const KEY_Z: &str = "AgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgI=";

fn call(request: Value) -> Value {
    serde_json::from_str(&rw_pass_core::call(&request.to_string())).unwrap()
}

fn ok(request: Value) -> Value {
    let result = call(request);
    assert_eq!(result["ok"], true, "{result}");
    result["data"].clone()
}

fn pair(name: &str, key: &str) {
    let requested = ok(json!({"op":"browser_request","request":{
        "action":"associate","key":KEY_Z,"idKey":key
    }}));
    let completed = ok(json!({"op":"browser_complete",
        "token":requested["approval"]["token"],"approved":true,"name":name
    }));
    assert_eq!(completed["response"]["success"], "true");
}

fn authenticate(name: &str, key: &str) -> Value {
    ok(json!({"op":"browser_request","request":{
        "action":"test-associate","id":name,"key":key
    }}))["response"]
        .clone()
}

fn pending(name: &str, key: &str) -> Value {
    let result = ok(json!({"op":"browser_request",
        "association":{"id":name,"key":key},
        "request":{"action":"create-new-group","groupName":"Disposable pending group"}
    }));
    assert_eq!(result["approval"]["kind"], "create_group");
    result["approval"]["token"].clone()
}

#[test]
fn registration_management_is_scoped_persistent_and_revokes_pending_access() {
    ok(json!({"op":"lock"}));
    for request in [
        json!({"op":"browser_connections"}),
        json!({"op":"browser_connection_remove","id":"Alpha Browser"}),
    ] {
        assert_eq!(call(request)["code"], "locked");
    }

    let directory = tempfile::tempdir().unwrap();
    let path = directory.path().join("connections.kdbx");
    let key = DatabaseKey::new().with_password("demopass");
    let mut db = Database::parse(
        include_bytes!("fixtures/test_db_kdbx3_with_attachments.kdbx"),
        key.clone(),
    )
    .unwrap();
    db.config.version = DatabaseVersion::KDB4(1);
    db.config.kdf_config = KdfConfig::Aes { rounds: 1000 };
    for (field, value) in [
        (
            "KPXC_BROWSER_upstream",
            "upstream-private-identification-key",
        ),
        (
            "RWPass.Browser.Key.Corrupt registration",
            "invalid-owned-payload",
        ),
        ("RWPass.Browser.Key.", "invalid-name-owned-payload"),
        ("Unrelated.Metadata", "unrelated-private-value"),
    ] {
        db.meta.custom_data.insert(
            field.to_owned(),
            CustomDataItem {
                value: Some(CustomDataValue::String(value.to_owned())),
                last_modification_time: None,
            },
        );
    }
    db.save(&mut fs::File::create(&path).unwrap(), key.clone())
        .unwrap();
    let preserved = db.meta.custom_data.clone();
    ok(json!({"op":"open","path":path,"password":"demopass"}));
    pair("Zulu Browser", KEY_Z);
    pair("Alpha Browser", KEY_A);

    let listed = ok(json!({"op":"browser_connections"}));
    assert_eq!(
        listed,
        json!({"connections":[
            {"id":"Alpha Browser"},{"id":"Corrupt registration"},{"id":"Zulu Browser"}
        ]})
    );
    for private in [
        KEY_A,
        KEY_Z,
        "v1:",
        "upstream-private",
        "invalid-owned-payload",
        "unrelated-private",
    ] {
        assert!(!listed.to_string().contains(private));
    }
    assert_eq!(ok(json!({"op":"status"}))["dirty"], false);

    let token = pending("Alpha Browser", KEY_A);
    assert_eq!(ok(json!({"op":"browser_connections"})), listed);
    for id in [
        "",
        "\n",
        " Alpha Browser",
        "KPXC_BROWSER_upstream",
        &"x".repeat(129),
    ] {
        let rejected = call(json!({"op":"browser_connection_remove","id":id}));
        assert_eq!(rejected["ok"], false);
        assert!(matches!(
            rejected["code"].as_str(),
            Some("invalid_request" | "not_found")
        ));
        assert_eq!(ok(json!({"op":"status"}))["dirty"], false);
    }
    assert_eq!(ok(json!({"op":"browser_connections"})), listed);
    let denied = ok(json!({"op":"browser_complete","token":token,"approved":false}));
    assert_eq!(denied["response"]["error"], "Action cancelled or denied");

    let token_a = pending("Alpha Browser", KEY_A);
    let token_z = pending("Zulu Browser", KEY_Z);
    let removed = ok(json!({"op":"browser_connection_remove","id":"Alpha Browser"}));
    assert_eq!(removed["dirty"], true);
    // Removal participates in the controller's normal mutate-then-save flow.
    let before_save = Database::parse(&fs::read(&path).unwrap(), key.clone()).unwrap();
    assert!(before_save
        .meta
        .custom_data
        .contains_key(&format!("{PREFIX}Alpha Browser")));
    for token in [token_a, token_z] {
        let cancelled = ok(json!({"op":"browser_complete","token":token,"approved":true}));
        assert_eq!(
            cancelled["response"]["error"],
            "Approval token is invalid or expired"
        );
    }
    ok(json!({"op":"save"}));
    assert_eq!(authenticate("Alpha Browser", KEY_A)["errorCode"], 8);
    let old_authenticated_request = ok(json!({"op":"browser_request",
        "association":{"id":"Alpha Browser","key":KEY_A},
        "request":{"action":"get-database-groups"}
    }));
    assert_eq!(old_authenticated_request["response"]["errorCode"], 8);
    let revoked_lookup = ok(json!({"op":"browser_request",
        "association":{"id":"Alpha Browser","key":KEY_A},
        "request":{"action":"get-logins","url":"https://example.org"}
    }));
    assert_eq!(revoked_lookup["response"]["errorCode"], 8);
    assert!(revoked_lookup["response"].get("entries").is_none());
    assert_eq!(authenticate("Zulu Browser", KEY_Z)["success"], "true");
    ok(json!({"op":"lock"}));
    ok(json!({"op":"open","path":path,"password":"demopass"}));
    assert_eq!(authenticate("Alpha Browser", KEY_A)["errorCode"], 8);
    assert_eq!(authenticate("Zulu Browser", KEY_Z)["success"], "true");
    assert_eq!(
        ok(json!({"op":"browser_connections"})),
        json!({"connections":[
            {"id":"Corrupt registration"},{"id":"Zulu Browser"}
        ]})
    );

    ok(json!({"op":"browser_connection_remove","id":"Corrupt registration"}));
    ok(json!({"op":"save"}));
    ok(json!({"op":"lock"}));
    let reopened = Database::parse(&fs::read(&path).unwrap(), key).unwrap();
    assert!(!reopened
        .meta
        .custom_data
        .contains_key(&format!("{PREFIX}Alpha Browser")));
    assert!(!reopened
        .meta
        .custom_data
        .contains_key(&format!("{PREFIX}Corrupt registration")));
    assert!(reopened
        .meta
        .custom_data
        .contains_key(&format!("{PREFIX}Zulu Browser")));
    for field in ["KPXC_BROWSER_upstream", "Unrelated.Metadata", PREFIX] {
        assert_eq!(reopened.meta.custom_data.get(field), preserved.get(field));
    }
}
