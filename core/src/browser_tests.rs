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
fn pair_persists_and_all_matching_logins_return_directly_for_the_browser_chooser() {
    let mut f = fixture();
    let association = pair(&mut f.vault);
    let second = {
        let mut root = f.vault.db.root_mut();
        let mut entry = root.add_entry();
        entry.set_protected(fields::TITLE, "Second disposable account");
        entry.set_protected(fields::USERNAME, "bob");
        entry.set_protected(fields::PASSWORD, "second disposable password");
        entry.set_protected(fields::URL, "https://accounts.example.org");
        entry.id()
    };
    f.vault.dirty = true;
    f.vault.save().unwrap();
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
    let result = browser_request(
        &mut f.vault,
        &association,
        json!({"action":"get-logins","url":"https://example.org/path","submitUrl":"https://example.org:443/form"}),
    );
    assert!(result.get("approval").is_none());
    assert!(f.vault.browser.pending.is_empty());
    assert!(!f.vault.dirty);
    assert_eq!(result["response"]["count"], 2);
    assert_eq!(result["response"]["id"], association["id"]);
    let entries = result["response"]["entries"].as_array().unwrap();
    assert_eq!(entries.len(), 2);
    for (id, username, title, password) in [
        (
            f.id,
            "alice",
            "Disposable browser account",
            "disposable password",
        ),
        (
            second,
            "bob",
            "Second disposable account",
            "second disposable password",
        ),
    ] {
        let entry = entries
            .iter()
            .find(|entry| entry["uuid"] == id.uuid().simple().to_string())
            .unwrap();
        assert_eq!(entry["login"], username);
        assert_eq!(entry["name"], title);
        assert_eq!(entry["password"], password);
        assert!(entry["groupUuid"].is_string());
    }
    let first = entries
        .iter()
        .find(|entry| entry["uuid"] == f.id.uuid().simple().to_string())
        .unwrap();
    assert_eq!(first["totp"].as_str().unwrap().len(), 6);
    assert!(!result.to_string().contains(OTP));
    assert!(!result.to_string().contains("never return"));
    assert_eq!(
        complete(
            &mut f.vault,
            &json!({"token":"no-fill-token","approved":true})
        )["response"]["errorCode"],
        6
    );
}

#[test]
fn direct_login_results_are_sorted_capped_and_do_not_allocate_approvals() {
    let mut f = fixture();
    let association = pair(&mut f.vault);
    let mut ids = vec![f.id];
    for index in 0..105 {
        let mut root = f.vault.db.root_mut();
        let mut entry = root.add_entry();
        entry.set_protected(fields::URL, "https://example.org");
        entry.set_protected(fields::USERNAME, format!("disposable user {index}"));
        entry.set_protected(fields::PASSWORD, "disposable bounded response");
        ids.push(entry.id());
    }
    let unrelated = {
        let mut root = f.vault.db.root_mut();
        let mut entry = root.add_entry();
        entry.set_protected(fields::URL, "https://unrelated.net");
        entry.set_protected(fields::PASSWORD, "unrelated secret must never escape");
        entry.id()
    };
    ids.sort_by_key(|id| id.to_string());
    // The browser chooses from the result. Untrusted selection fields cannot
    // narrow the list or introduce an entry from another website.
    let result = super::request(
        &mut f.vault,
        &json!({"association":association,"entry_ids":[unrelated.to_string()],
            "request":{"action":"get-logins","url":"https://example.org",
                "uuid":unrelated.to_string(),"entry_ids":[ids[0].to_string(),unrelated.to_string()]}}),
    );
    assert_eq!(result["response"]["count"], 100);
    let actual: Vec<_> = result["response"]["entries"]
        .as_array()
        .unwrap()
        .iter()
        .map(|entry| entry["uuid"].as_str().unwrap().to_owned())
        .collect();
    let expected: Vec<_> = ids
        .iter()
        .take(100)
        .map(|id| id.uuid().simple().to_string())
        .collect();
    assert_eq!(actual, expected);
    assert!(!result.to_string().contains("unrelated secret"));
    assert!(result.get("approval").is_none());
    assert!(f.vault.browser.pending.is_empty());
}

#[test]
fn dirty_or_revoked_connections_cannot_retrieve_direct_credentials() {
    let mut f = fixture();
    let association = pair(&mut f.vault);
    let login = json!({"action":"get-logins","url":"https://example.org"});
    f.vault.dirty = true;
    let dirty = browser_request(&mut f.vault, &association, login.clone());
    assert_eq!(dirty["response"]["errorCode"], 6);
    assert!(dirty["response"].get("entries").is_none());
    f.vault.dirty = false;
    crate::browser_connections::remove(&mut f.vault, association["id"].as_str().unwrap()).unwrap();
    f.vault.save().unwrap();
    let revoked = browser_request(&mut f.vault, &association, login);
    assert_eq!(revoked["response"]["errorCode"], 8);
    assert!(revoked["response"].get("entries").is_none());
    assert!(f.vault.browser.pending.is_empty());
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
fn strict_schemes_ports_submit_origins_and_update_uuid_guards_are_enforced() {
    let mut f = fixture();
    let association = pair(&mut f.vault);
    for url in [
        "http://example.org",
        "https://example.org:444",
        "https://example.org.evil.test",
        "https://unrelated.org",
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
fn site_matching_uses_registered_domains_and_private_suffixes_without_widening_transports() {
    for (saved, requested, allowed) in [
        (
            "https://myaccount.google.com/path",
            "https://accounts.google.com/login",
            true,
        ),
        (
            "https://example.com/old?query=1#fragment",
            "https://example.com/new",
            true,
        ),
        ("https://example.com", "https://login.example.com", true),
        ("https://login.example.com", "https://example.com", true),
        ("https://one.example.com", "https://two.example.com", true),
        ("https://example.com", "https://example.com.evil.com", false),
        ("https://example.com", "https://notexample.com", false),
        (
            "https://one.example.co.uk",
            "https://two.example.co.uk",
            true,
        ),
        ("https://example.co.uk", "https://evil.co.uk", false),
        ("https://co.uk", "https://example.co.uk", false),
        ("https://co.uk", "https://co.uk", true),
        ("https://one..com", "https://two..com", false),
        (
            "https://one.-example.com",
            "https://two.-example.com",
            false,
        ),
        ("https://alice.github.io", "https://bob.github.io", false),
        (
            "https://alice.github.io",
            "https://login.alice.github.io",
            true,
        ),
        ("https://github.io", "https://alice.github.io", false),
        (
            "https://alice.appspot.com",
            "https://bob.appspot.com",
            false,
        ),
        (
            "https://one.s3.amazonaws.com",
            "https://two.s3.amazonaws.com",
            false,
        ),
        (
            "https://one.office.internal",
            "https://two.office.internal",
            false,
        ),
        ("https://office.internal", "https://office.internal", true),
        ("https://localhost", "https://localhost", true),
        ("https://localhost", "https://other.localhost", false),
        ("https://127.0.0.1", "https://127.0.0.1/path", true),
        ("https://127.0.0.1", "https://127.0.0.2", false),
        ("https://[::1]", "https://[0:0:0:0:0:0:0:1]/path", true),
        ("https://[::1]", "https://[::2]", false),
        ("https://one.example.com", "http://two.example.com", false),
        ("http://one.example.com", "https://two.example.com", false),
        (
            "https://one.example.com:443",
            "https://two.example.com",
            true,
        ),
        (
            "https://one.example.com",
            "https://two.example.com:444",
            false,
        ),
        (
            "https://one.example.com:8443",
            "https://two.example.com:8443",
            true,
        ),
        (
            "https://one.example.com:8443",
            "https://two.example.com",
            false,
        ),
        (
            "accounts.google.com/old",
            "https://myaccount.google.com/new",
            true,
        ),
        (
            "//accounts.google.com/old",
            "https://myaccount.google.com/new",
            true,
        ),
        ("accounts.google.com", "http://accounts.google.com", false),
        ("https://bücher.de", "https://login.xn--bcher-kva.de", true),
        ("https://example.com.", "https://login.example.com", true),
        ("ftp://example.com", "https://example.com", false),
        (
            "https://user:secret@example.com",
            "https://example.com",
            false,
        ),
        ("https://example.com@evil.com", "https://evil.com", false),
        ("https://*.example.com", "https://login.example.com", false),
        ("https://example.com/path*", "https://example.com", false),
        ("{REF:A@I:disposable}", "https://example.com", false),
        ("javascript:alert(1)", "https://example.com", false),
        (
            "https://example.com/\nprivate",
            "https://example.com",
            false,
        ),
    ] {
        let candidate = stored_url(saved);
        let requested = url::Url::parse(requested).unwrap();
        assert_eq!(
            candidate
                .as_ref()
                .is_some_and(|saved| same_site(saved, &requested)),
            allowed,
            "saved={saved}, requested={requested}"
        );
    }
    assert!(stored_url(&format!("https://example.com/{}", "a".repeat(8192))).is_none());
}

#[test]
fn google_sibling_domain_logins_return_directly_with_exact_submission_origin() {
    let mut f = fixture();
    let association = pair(&mut f.vault);
    f.vault.db.entry_mut(f.id).unwrap().set_protected(
        fields::URL,
        "https://myaccount.google.com/u/1/signinoptions/password",
    );
    let request = json!({"action":"get-logins",
        "url":"https://accounts.google.com/v3/signin/identifier",
        "submitUrl":"https://accounts.google.com/login"});
    let result = browser_request(&mut f.vault, &association, request.clone());
    assert!(result.get("approval").is_none());
    assert!(f.vault.browser.pending.is_empty());
    assert_eq!(
        result["response"]["entries"][0]["uuid"],
        f.id.uuid().simple().to_string()
    );
    assert_eq!(
        result["response"]["entries"][0]["password"],
        "disposable password"
    );
    // Same-site matching never grants a form a different destination.
    let mut cross_origin = request.clone();
    cross_origin["submitUrl"] = json!("https://myaccount.google.com/post");
    assert_eq!(
        browser_request(&mut f.vault, &association, cross_origin)["response"]["errorCode"],
        15
    );
    f.vault
        .db
        .entry_mut(f.id)
        .unwrap()
        .set_protected(SUBMIT, "https://accounts.google.com");
    let mut other_sibling = request.clone();
    other_sibling["url"] = json!("https://mail.google.com/login");
    other_sibling["submitUrl"] = json!("https://mail.google.com/post");
    assert_eq!(
        browser_request(&mut f.vault, &association, other_sibling)["response"]["errorCode"],
        15
    );
    assert_eq!(
        browser_request(&mut f.vault, &association, request)["response"]["success"],
        "true"
    );
}

#[test]
fn additional_url_fields_match_directly_and_updates_revalidate_without_exposing_custom_data() {
    let mut f = fixture();
    let association = pair(&mut f.vault);
    {
        let mut entry = f.vault.db.entry_mut(f.id).unwrap();
        entry.set_protected("KP2A_URL", "unrelated.invalid");
        entry.set_protected("KP2A_URL_2", "myaccount.google.com/disposable-path");
        entry.set_protected("custom secret", "https://never-return-secret.example.com");
    }
    let request = json!({"action":"get-logins","url":"https://accounts.google.com/login"});
    let result = browser_request(&mut f.vault, &association, request.clone());
    assert_eq!(
        result["response"]["entries"][0]["uuid"],
        f.id.uuid().simple().to_string()
    );
    assert!(result.get("approval").is_none());
    assert!(!result.to_string().contains("never-return"));
    let update = browser_request(
        &mut f.vault,
        &association,
        json!({
        "action":"set-login","uuid":f.id.to_string(),"url":"https://accounts.google.com/login",
        "login":"alice","password":"disposable update"}),
    );
    assert_eq!(
        update["approval"]["entries"][0]["url"],
        "https://myaccount.google.com"
    );
    // A changed alias invalidates a new lookup and a pending write approval.
    f.vault
        .db
        .entry_mut(f.id)
        .unwrap()
        .set_protected("KP2A_URL_2", "unrelated.example.net");
    let result = complete(
        &mut f.vault,
        &json!({"token":update["approval"]["token"],"approved":true}),
    );
    assert_eq!(result["response"]["errorCode"], 6);
    assert!(result["response"].get("entries").is_none());
    assert_eq!(
        f.vault.db.entry(f.id).unwrap().get_password(),
        Some("disposable password")
    );
    assert_eq!(
        browser_request(&mut f.vault, &association, request)["response"]["errorCode"],
        15
    );
    // Primary and additional matches deduplicate one saved entry.
    f.vault
        .db
        .entry_mut(f.id)
        .unwrap()
        .set_protected("KP2A_URL_2", "https://login.example.org");
    let result = browser_request(
        &mut f.vault,
        &association,
        json!({"action":"get-logins","url":"https://example.org/login"}),
    );
    assert_eq!(result["response"]["entries"].as_array().unwrap().len(), 1);
}

#[test]
fn write_approval_denial_expiry_replay_forgery_and_pending_limit_are_enforced() {
    let mut f = fixture();
    let association = pair(&mut f.vault);
    let write = json!({"action":"create-new-group","groupName":"Disposable approval test"});
    let approval = browser_request(&mut f.vault, &association, write.clone())["approval"].clone();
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
    let approval = browser_request(&mut f.vault, &association, write.clone())["approval"].clone();
    f.vault
        .browser
        .pending
        .get_mut(approval["token"].as_str().unwrap())
        .unwrap()
        .issued = Instant::now() - Duration::from_secs(91);
    assert_eq!(
        complete(
            &mut f.vault,
            &json!({"token":approval["token"],"approved":true})
        )["response"]["errorCode"],
        6
    );
    assert_eq!(
        complete(
            &mut f.vault,
            &json!({"token":Uuid::new_v4().to_string(),"approved":true})
        )["response"]["errorCode"],
        6
    );
    for _ in 0..16 {
        assert!(browser_request(&mut f.vault, &association, write.clone())
            .get("approval")
            .is_some());
    }
    assert_eq!(
        browser_request(&mut f.vault, &association, write)["response"]["errorCode"],
        6
    );
    // Read-only lookups need no pending slot even with all write slots occupied.
    let result = browser_request(
        &mut f.vault,
        &association,
        json!({"action":"get-logins","url":"https://example.org"}),
    );
    assert_eq!(result["response"]["success"], "true");
    assert!(result.get("approval").is_none());
    assert_eq!(f.vault.browser.pending.len(), 16);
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
    assert_eq!(
        browser_request(
            &mut f.vault,
            &association,
            json!({"action":"get-logins","url":"https://new.example.org","submitUrl":"https://forms.example.org/new"})
        )["response"]["success"],
        "true"
    );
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
