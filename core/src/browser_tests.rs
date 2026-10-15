use super::*;
use crate::vault::Vault;
use keepass::config::{DatabaseVersion, KdfConfig};

const IDKEY: &str = "AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE=";
const TRANSPORT: &str = "AgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgI=";
const OTP: &str = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ";
struct Fixture {
    _directory: tempfile::TempDir,
    vault: Vault,
    id: EntryId,
}
fn fixture() -> Fixture {
    let directory = tempfile::tempdir().unwrap();
    let path = directory.path().join("browser.kdbx");
    std::fs::write(
        &path,
        include_bytes!("../tests/fixtures/test_db_kdbx3_with_attachments.kdbx"),
    )
    .unwrap();
    let mut vault = Vault::open(&json!({"path":path,"password":"demopass"})).unwrap();
    vault.db.config.version = DatabaseVersion::KDB4(1);
    vault.db.config.kdf_config = KdfConfig::Aes { rounds: 1000 };
    let id = {
        let mut root = vault.db.root_mut();
        let mut entry = root.add_entry();
        entry.set_protected(fields::TITLE, "Disposable browser account");
        entry.set_protected(fields::USERNAME, "alice");
        entry.set_protected(fields::PASSWORD, "disposable password");
        entry.set_protected(fields::URL, "https://example.org/login");
        entry.set_protected("custom secret", "never return this private custom field");
        entry.id()
    };
    vault
        .otp_set(&json!({"id":id.to_string(),"config":{"secret":OTP}}))
        .unwrap();
    vault.save().unwrap();
    Fixture {
        _directory: directory,
        vault,
        id,
    }
}
fn pair(vault: &mut Vault) -> Value {
    let request =
        json!({"request":{"action":"associate","key":TRANSPORT,"idKey":IDKEY},"association":null});
    let approval = super::request(vault, &request)["approval"].clone();
    assert_eq!(approval["kind"], "associate");
    let result = complete(
        vault,
        &json!({"token":approval["token"],"approved":true,"name":"test browser"}),
    );
    assert_eq!(result["response"]["success"], "true", "{result}");
    assert!(!vault.dirty);
    json!({"id":result["response"]["id"],"key":IDKEY})
}
fn browser_request(vault: &mut Vault, association: &Value, request: Value) -> Value {
    super::request(vault, &json!({"request":request,"association":association}))
}

#[test]
fn pair_persists_and_fill_requires_approved_bound_single_use_token() {
    let mut f = fixture();
    let association = pair(&mut f.vault);
    let on_disk = std::fs::read(&f.vault.path).unwrap();
    assert!(!on_disk
        .windows(IDKEY.len())
        .any(|bytes| bytes == IDKEY.as_bytes()));
    let path = f.vault.path.clone();
    f.vault = Vault::open(&json!({"path":path,"password":"demopass"})).unwrap();
    let tested = browser_request(
        &mut f.vault,
        &Value::Null,
        json!({"action":"test-associate","id":association["id"],"key":IDKEY}),
    );
    assert_eq!(tested["response"]["success"], "true");
    let approval=browser_request(&mut f.vault,&association,json!({"action":"get-logins","url":"https://example.org/path","submitUrl":"https://example.org:443/form"}))["approval"].clone();
    assert_eq!(approval["entries"][0]["id"], f.id.to_string());
    assert!(!approval.to_string().contains("disposable password"));
    assert!(!approval.to_string().contains(OTP));
    let result = complete(
        &mut f.vault,
        &json!({"token":approval["token"],"approved":true,"entry_ids":[f.id.to_string()]}),
    );
    assert_eq!(
        result["response"]["entries"][0]["password"],
        "disposable password"
    );
    assert_eq!(
        result["response"]["entries"][0]["uuid"],
        f.id.uuid().simple().to_string()
    );
    assert!(!result.to_string().contains(OTP));
    assert!(!result.to_string().contains("never return"));
    assert_eq!(
        result["response"]["entries"][0]["totp"]
            .as_str()
            .unwrap()
            .len(),
        6
    );
    assert_eq!(
        complete(
            &mut f.vault,
            &json!({"token":approval["token"],"approved":true})
        )["response"]["errorCode"],
        6
    );
}

#[test]
fn forged_associations_mismatched_keys_and_unsupported_actions_fail_closed() {
    let mut f = fixture();
    let association = pair(&mut f.vault);
    let fill = json!({"action":"get-logins","url":"https://example.org"});
    for forged in [
        Value::Null,
        json!({"id":"unknown","key":IDKEY}),
        json!({"id":association["id"],"key":TRANSPORT}),
    ] {
        assert_eq!(
            browser_request(&mut f.vault, &forged, fill.clone())["response"]["errorCode"],
            8
        );
    }
    assert_eq!(
        browser_request(
            &mut f.vault,
            &association,
            json!({"action":"get-logins","url":"https://example.org","keys":[{"id":"forged","key":IDKEY}]})
        )["response"]["errorCode"],
        8
    );
    for request in [
        json!({"action":"passkeys-get"}),
        json!({"action":"request-autotype"}),
        json!({"action":1}),
        json!([]),
    ] {
        assert_eq!(
            browser_request(&mut f.vault, &association, request)["response"]["success"],
            "false"
        );
    }
    let mut other = fixture();
    assert_eq!(
        browser_request(&mut other.vault, &association, fill)["response"]["errorCode"],
        8
    );
}

#[test]
fn strict_origins_ports_submit_origins_and_update_uuid_guards_are_enforced() {
    let mut f = fixture();
    let association = pair(&mut f.vault);
    for url in [
        "http://example.org",
        "https://example.org:444",
        "https://example.org.evil.test",
        "https://evil.example.org",
    ] {
        assert_eq!(
            browser_request(
                &mut f.vault,
                &association,
                json!({"action":"get-logins","url":url})
            )["response"]["errorCode"],
            15
        );
    }
    for url in [
        "file:///tmp/x",
        "javascript:alert(1)",
        "https://user:password@example.org",
        "https://example.org@evil.test",
        "not a URL",
    ] {
        assert_eq!(
            browser_request(
                &mut f.vault,
                &association,
                json!({"action":"get-logins","url":url})
            )["response"]["errorCode"],
            14
        );
    }
    assert_eq!(
        browser_request(
            &mut f.vault,
            &association,
            json!({"action":"get-logins","url":"https://example.org","submitUrl":"https://evil.test/form"})
        )["response"]["errorCode"],
        15
    );
    assert_eq!(
        browser_request(
            &mut f.vault,
            &association,
            json!({"action":"set-login","url":"https://evil.test","uuid":f.id.to_string(),"login":"changed","password":"changed"})
        )["response"]["errorCode"],
        15
    );
    let before = f.vault.db.clone();
    assert_eq!(
        browser_request(
            &mut f.vault,
            &association,
            json!({"action":"set-login","url":"https://example.org","uuid":"invalid","login":"changed","password":"changed"})
        )["response"]["errorCode"],
        18
    );
    assert_eq!(before, f.vault.db);
    assert!(!f.vault.dirty);
}

#[test]
fn denial_expiry_replay_selection_forgery_and_pending_limit_release_nothing() {
    let mut f = fixture();
    let association = pair(&mut f.vault);
    let fill = json!({"action":"get-logins","url":"https://example.org"});
    let approval = browser_request(&mut f.vault, &association, fill.clone())["approval"].clone();
    let denied = complete(
        &mut f.vault,
        &json!({"token":approval["token"],"approved":false}),
    );
    assert_eq!(denied["response"]["errorCode"], 6);
    assert!(denied["response"].get("entries").is_none());
    assert_eq!(
        complete(
            &mut f.vault,
            &json!({"token":approval["token"],"approved":true})
        )["response"]["errorCode"],
        6
    );
    let approval = browser_request(&mut f.vault, &association, fill.clone())["approval"].clone();
    f.vault
        .browser
        .pending
        .get_mut(approval["token"].as_str().unwrap())
        .unwrap()
        .issued = Instant::now() - Duration::from_secs(91);
    assert_eq!(
        complete(
            &mut f.vault,
            &json!({"token":approval["token"],"approved":true,"entry_ids":[f.id.to_string()]})
        )["response"]["errorCode"],
        6
    );
    let approval = browser_request(&mut f.vault, &association, fill.clone())["approval"].clone();
    assert_eq!(
        complete(
            &mut f.vault,
            &json!({"token":approval["token"],"approved":true,"entry_ids":[Uuid::new_v4().to_string()]})
        )["response"]["errorCode"],
        6
    );
    for _ in 0..16 {
        assert!(browser_request(&mut f.vault, &association, fill.clone())
            .get("approval")
            .is_some());
    }
    assert_eq!(
        browser_request(&mut f.vault, &association, fill)["response"]["errorCode"],
        6
    );
}

#[test]
fn expired_recycled_templates_and_hidden_entries_are_not_released() {
    let mut f = fixture();
    let parent = {
        let mut root = f.vault.db.root_mut();
        let mut group = root.add_group();
        group.name = "excluded".into();
        group.id()
    };
    let association = pair(&mut f.vault);
    let fill = json!({"action":"get-logins","url":"https://example.org"});
    f.vault.db.entry_mut(f.id).unwrap().times.expiry = Some(Times::epoch());
    f.vault.db.entry_mut(f.id).unwrap().times.expires = Some(true);
    assert_eq!(
        browser_request(&mut f.vault, &association, fill.clone())["response"]["errorCode"],
        15
    );
    f.vault.db.entry_mut(f.id).unwrap().times.expires = Some(false);
    f.vault.db.entry_mut(f.id).unwrap().move_to(parent).unwrap();
    f.vault.db.meta.recyclebin_uuid = Some(parent.uuid());
    assert_eq!(
        browser_request(&mut f.vault, &association, fill.clone())["response"]["errorCode"],
        15
    );
    f.vault.db.meta.recyclebin_uuid = None;
    f.vault.db.meta.entry_templates_group = Some(parent.uuid());
    assert_eq!(
        browser_request(&mut f.vault, &association, fill.clone())["response"]["errorCode"],
        15
    );
    f.vault.db.meta.entry_templates_group = None;
    f.vault.db.group_mut(parent).unwrap().custom_data.insert(
        "BrowserHideEntry".into(),
        CustomDataItem {
            value: Some(CustomDataValue::String("true".into())),
            ..Default::default()
        },
    );
    assert_eq!(
        browser_request(&mut f.vault, &association, fill)["response"]["errorCode"],
        15
    );
    assert_eq!(
        browser_request(
            &mut f.vault,
            &association,
            json!({"action":"get-totp","uuid":f.id.to_string()})
        )["response"]["errorCode"],
        18
    );
}

#[test]
fn approved_create_update_totp_and_group_tree_preserve_fields_and_save_before_ack() {
    let mut f = fixture();
    let association = pair(&mut f.vault);
    let group_tree = browser_request(
        &mut f.vault,
        &association,
        json!({"action":"get-database-groups"}),
    );
    assert!(group_tree["response"]["groups"]["groups"].is_array());
    assert!(group_tree["response"].get("entries").is_none());
    let approval = browser_request(
        &mut f.vault,
        &association,
        json!({"action":"create-new-group","groupName":"Browser/Nested"}),
    )["approval"]
        .clone();
    let group = complete(
        &mut f.vault,
        &json!({"token":approval["token"],"approved":true}),
    )["response"]
        .clone();
    assert_eq!(group["success"], "true");
    assert_eq!(group["name"], "Nested");
    assert!(!f.vault.dirty);
    let root_override=browser_request(&mut f.vault,&association,json!({"action":"set-login","url":"https://root.example.org/login","login":"root user","password":"root disposable value","groupUuid":group["uuid"]}))["approval"].clone();
    let root_saved = complete(
        &mut f.vault,
        &json!({"token":root_override["token"],"approved":true,"group_id":""}),
    );
    assert_eq!(root_saved["response"]["success"], "true");
    let root_saved_id =
        EntryId::from_uuid(uuid(root_saved["response"]["uuid"].as_str().unwrap()).unwrap());
    assert_eq!(
        f.vault.db.entry(root_saved_id).unwrap().parent().id(),
        f.vault.db.root().id()
    );
    let request = json!({"action":"set-login","url":"https://new.example.org/login?x=1","submitUrl":"https://forms.example.org/post","login":"new user","password":"new disposable value","groupUuid":group["uuid"]});
    let approval = browser_request(&mut f.vault, &association, request)["approval"].clone();
    assert_eq!(
        approval["group_id"],
        uuid(group["uuid"].as_str().unwrap()).unwrap().to_string()
    );
    assert_eq!(approval["group_name"], "Nested");
    assert!(!approval.to_string().contains("new disposable value"));
    let response = complete(
        &mut f.vault,
        &json!({"token":approval["token"],"approved":true,"title":"Saved by browser"}),
    )["response"]
        .clone();
    assert_eq!(response["success"], "true");
    let new = EntryId::from_uuid(uuid(response["uuid"].as_str().unwrap()).unwrap());
    assert_eq!(
        f.vault.db.entry(new).unwrap().get_url(),
        Some("https://new.example.org/login?x=1")
    );
    assert_eq!(
        f.vault
            .db
            .entry(new)
            .unwrap()
            .parent()
            .id()
            .uuid()
            .simple()
            .to_string(),
        group["uuid"]
    );
    assert!(browser_request(&mut f.vault,&association,json!({"action":"get-logins","url":"https://new.example.org","submitUrl":"https://forms.example.org/new"})).get("approval").is_some());
    assert_eq!(
        browser_request(
            &mut f.vault,
            &association,
            json!({"action":"get-logins","url":"https://new.example.org","submitUrl":"https://evil.test"})
        )["response"]["errorCode"],
        15
    );
    let before = f.vault.db.entry(f.id).unwrap().fields.clone();
    let history = f
        .vault
        .db
        .entry(f.id)
        .unwrap()
        .history
        .as_ref()
        .unwrap()
        .get_entries()
        .len();
    let approval=browser_request(&mut f.vault,&association,json!({"action":"set-login","url":"https://example.org/form","uuid":f.id.uuid().simple().to_string(),"login":"updated user","password":"updated value"}))["approval"].clone();
    assert_eq!(approval["title"], "Disposable browser account");
    assert_eq!(approval["group_id"], f.vault.db.root().id().to_string());
    assert_eq!(
        complete(
            &mut f.vault,
            &json!({"token":approval["token"],"approved":true})
        )["response"]["success"],
        "true"
    );
    let entry = f.vault.db.entry(f.id).unwrap();
    assert_eq!(
        entry.get("custom secret"),
        Some("never return this private custom field")
    );
    assert_eq!(entry.get("otp").unwrap(), before["otp"].get());
    assert_eq!(entry.get_title(), Some("Disposable browser account"));
    assert_eq!(
        entry.history.as_ref().unwrap().get_entries().len(),
        history + 1
    );
    let approval = browser_request(
        &mut f.vault,
        &association,
        json!({"action":"get-totp","uuid":f.id.to_string()}),
    )["approval"]
        .clone();
    let totp = complete(
        &mut f.vault,
        &json!({"token":approval["token"],"approved":true}),
    );
    assert_eq!(totp["response"]["totp"].as_str().unwrap().len(), 6);
    assert!(!totp.to_string().contains(OTP));
    let reopened = Vault::open(&json!({"path":f.vault.path,"password":"demopass"})).unwrap();
    assert_eq!(
        reopened.db.entry(new).unwrap().get_password(),
        Some("new disposable value")
    );
    assert_eq!(
        reopened.db.entry(f.id).unwrap().get_password(),
        Some("updated value")
    );
}

#[test]
fn imported_hidden_flags_retain_upstream_text_and_exclude_entries_and_groups() {
    let mut f = fixture();
    let association = pair(&mut f.vault);
    let flag = CustomDataItem {
        value: Some(CustomDataValue::String("true".into())),
        ..Default::default()
    };
    let group = {
        let mut root = f.vault.db.root_mut();
        let mut group = root.add_group();
        group.name = "Hidden group".into();
        group
            .custom_data
            .insert("BrowserHideEntry".into(), flag.clone());
        group.id()
    };
    f.vault.db.entry_mut(f.id).unwrap().move_to(group).unwrap();
    let hidden_id = {
        let mut root = f.vault.db.root_mut();
        let mut entry = root.add_entry();
        entry.set_protected(fields::URL, "https://example.org");
        entry.custom_data.insert("BrowserHideEntry".into(), flag);
        entry.id()
    };
    // Emulate an external KeePass writer producing the literal XML flag text.
    let mut bytes = Vec::new();
    f.vault
        .db
        .save(
            &mut bytes,
            keepass::DatabaseKey::new().with_password("demopass"),
        )
        .unwrap();
    std::fs::write(&f.vault.path, bytes).unwrap();
    f.vault = Vault::open(&json!({"path":f.vault.path,"password":"demopass"})).unwrap();
    assert!(matches!(
        f.vault.db.entry(hidden_id).unwrap().custom_data["BrowserHideEntry"].value,
        Some(CustomDataValue::Binary(_))
    ));
    assert!(!group_safe(&f.vault, group));
    assert!(!eligible(&f.vault, &f.vault.db.entry(hidden_id).unwrap()));
    assert_eq!(
        browser_request(
            &mut f.vault,
            &association,
            json!({"action":"get-logins","url":"https://example.org"})
        )["response"]["errorCode"],
        15
    );
    f.vault.save().unwrap();
}

#[test]
fn save_conflict_is_not_acknowledged_and_authorized_dirty_state_is_retained() {
    let mut f = fixture();
    let association = pair(&mut f.vault);
    let mut request = json!({"action":"set-login","url":"https://example.org","uuid":f.id.to_string(),"login":"alice","password":"approved immutable value"});
    let approval = browser_request(&mut f.vault, &association, request.clone())["approval"].clone();
    request["password"] = json!("forged later replacement");
    std::fs::write(&f.vault.path, b"external conflict test").unwrap();
    let response = complete(
        &mut f.vault,
        &json!({"token":approval["token"],"approved":true,"request":request}),
    );
    assert_eq!(response["response"]["errorCode"], 6);
    assert!(f.vault.dirty);
    assert_eq!(
        f.vault.db.entry(f.id).unwrap().get_password(),
        Some("approved immutable value")
    );
    assert_eq!(
        std::fs::read(&f.vault.path).unwrap(),
        b"external conflict test"
    );
    assert_eq!(
        browser_request(
            &mut f.vault,
            &association,
            json!({"action":"get-logins","url":"https://example.org"})
        )["response"]["errorCode"],
        6
    );
}
