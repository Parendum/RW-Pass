use super::*;

fn fixture() -> (tempfile::TempDir, Vault) {
    let dir = tempfile::tempdir().unwrap();
    let mut v =
        Vault::create(&json!({"path":dir.path().join("mcp.kdbx"),"password":"synthetic"})).unwrap();
    v.db.config.kdf_config = keepass::config::KdfConfig::Aes { rounds: 1000 };
    (dir, v)
}

fn rule(v: &mut Vault, kind: &str, id: impl ToString, mode: &str) {
    let r =
        json!({"session_id":v.session_id.to_string(),"kind":kind,"id":id.to_string(),"mode":mode});
    set_access(v, &r).unwrap();
}
fn tool(v: &mut Vault, tool: &str, args: Value) -> Result<Value> {
    let r = json!({"session_id":v.session_id.to_string(),"tool":tool,"arguments":args});
    call(v, &r)
}
#[test]
fn permissions_inherit_with_denials_and_never_serialize_otp_settings() {
    let (_dir, mut v) = fixture();
    let parent = v.db.root_mut().add_group().id();
    let nested = v.db.group_mut(parent).unwrap().add_group().id();
    let id = v.db.group_mut(nested).unwrap().add_entry().id();
    {
        let mut e = v.db.entry_mut(id).unwrap();
        e.set_protected(fields::TITLE, "example.org");
        e.set_protected(fields::PASSWORD, "synthetic password");
        e.set_protected(fields::NOTES, "private notes");
        e.set_protected(
            "otp",
            "otpauth://totp/demo?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ",
        );
        e.set_protected("private field", "confidential");
    }
    let args = json!({"id":id.to_string()});
    assert!(tool(&mut v, "get_entry", args.clone()).is_err());
    assert!(tool(&mut v, "get_totp", args.clone()).is_err());
    assert_eq!(
        tool(&mut v, "search_entries", json!({})).unwrap()["items"],
        json!([])
    );
    rule(&mut v, "group", parent, "allow");
    let search = tool(&mut v, "search_entries", json!({"query":"EXAMPLE"})).unwrap();
    assert_eq!(search["items"][0]["id"], args["id"]);
    assert!(!search.to_string().contains("password"));
    assert!(!search.to_string().contains("notes"));
    let entry = tool(&mut v, "get_entry", args.clone()).unwrap();
    assert_eq!(entry["notes"], "private notes");
    assert_eq!(entry["password"], "synthetic password");
    assert!(!entry.to_string().contains("confidential"));
    let code = tool(&mut v, "get_totp", args.clone()).unwrap();
    assert_eq!(code["code"].as_str().unwrap().len(), 6);
    for result in [code, search, entry] {
        assert!(!result.to_string().contains("GEZDG"));
    }
    v.db.entry_mut(id)
        .unwrap()
        .set_protected(fields::NOTES, "Copy: gezdgnbvgy3tqojq gezdgnbvgy3tqojq");
    assert_eq!(
        tool(&mut v, "get_entry", args.clone()).unwrap()["notes"],
        "[OTP data hidden]"
    );
    assert_eq!(
        field(Some("OTPAuth://totp/example"), None),
        "[OTP data hidden]"
    );
    rule(&mut v, "entry", id, "deny");
    assert!(tool(&mut v, "get_entry", args.clone()).is_err());
    rule(&mut v, "entry", id, "allow");
    rule(&mut v, "group", nested, "deny");
    // Individual grants override the folder. Resetting restores inheritance.
    assert!(tool(&mut v, "get_totp", args.clone()).is_ok());
    rule(&mut v, "entry", id, "inherit");
    assert!(tool(&mut v, "get_totp", args.clone()).is_err());
    assert!(tool(
        &mut v,
        "create_entry",
        json!({"title":"test","group_id":nested.to_string()})
    )
    .is_err());
    rule(&mut v, "group", nested, "inherit");
    assert!(tool(&mut v, "get_entry", args.clone()).is_ok());
    rule(&mut v, "group", parent, "deny");
    assert!(tool(&mut v, "get_entry", args.clone()).is_err());
    rule(&mut v, "group", nested, "allow");
    assert!(tool(&mut v, "get_entry", args.clone()).is_ok());
    v.db.meta.recyclebin_uuid = Some(parent.uuid());
    assert!(tool(&mut v, "get_entry", args.clone()).is_err());
    v.db.meta.recyclebin_uuid = None;
    v.db.meta.entry_templates_group = Some(nested.uuid());
    assert!(tool(&mut v, "get_entry", args).is_err());
}
#[test]
fn insert_is_create_only_uses_private_inbox_and_survives_reopen() {
    let (_dir, mut v) = fixture();
    let other = v.db.root_mut().add_group().id();
    v.db.group_mut(other).unwrap().name = "MCP".into();
    let existing = v.db.group_mut(other).unwrap().add_entry().id();
    for args in [
        json!({"id":existing.to_string(),"title":"overwrite"}),
        json!({"group_id":other.to_string(),"title":"private"}),
        json!({"title":" "}),
        json!({"title":"new","mcp":true}),
        json!({"title":"new","otp":"forbidden"}),
    ] {
        assert!(tool(&mut v, "create_entry", args).is_err());
    }
    let one = tool(
        &mut v,
        "create_entry",
        json!({"title":"New","password":"one"}),
    )
    .unwrap();
    let two = tool(
        &mut v,
        "create_entry",
        json!({"title":"New","password":"two"}),
    )
    .unwrap();
    assert_ne!(one, two);
    assert_eq!(v.db.num_groups(), 3);
    assert_eq!(
        tool(&mut v, "list_folders", json!({})).unwrap()["items"],
        json!([])
    );
    rule(&mut v, "group", other, "allow");
    let three = tool(
        &mut v,
        "create_entry",
        json!({"title":"New","group_id":other.to_string()}),
    )
    .unwrap();
    rule(&mut v, "group", other, "inherit");
    let old = v.session_id.to_string();
    let mut opened = Vault::open(&json!({"path":v.path,"password":"synthetic"})).unwrap();
    assert!(call(
        &mut opened,
        &json!({"session_id":old,"tool":"search_entries","arguments":{}})
    )
    .is_err());
    assert_eq!(
        tool(&mut opened, "get_entry", one).unwrap()["password"],
        "one"
    );
    assert_eq!(
        tool(&mut opened, "get_entry", two).unwrap()["password"],
        "two"
    );
    assert_eq!(
        tool(&mut opened, "get_entry", three).unwrap()["title"],
        "New"
    );
    assert!(tool(&mut opened, "get_entry", json!({"id":existing.to_string()})).is_err());
    assert!(tool(&mut opened, "mcp_access", json!({})).is_err());
}
#[test]
fn failed_write_rolls_back_entry_folder_and_permission() {
    let (_dir, mut v) = fixture();
    let before = v.json();
    std::fs::write(&v.path, b"concurrent external edit").unwrap();
    assert!(tool(&mut v, "create_entry", json!({"title":"test"})).is_err());
    let r = json!({"session_id":v.session_id.to_string(),"kind":"group","id":v.db.root().id().to_string(),"mode":"allow"});
    assert!(set_access(&mut v, &r).is_err());
    assert_eq!(v.json(), before);
    assert!(!v.dirty);
}

#[test]
fn editor_saves_fields_and_access_together_and_rolls_back_on_conflict() {
    let (_dir, mut v) = fixture();
    let root = v.db.root().id();
    rule(&mut v, "group", root, "deny");
    let session = v.session_id.to_string();
    let add = json!({"session_id":session,"kind":"entry","mode":"allow",
        "entry":{"title":"Private folder exception","password":"one","group_id":root.to_string()}});
    set_access(&mut v, &add).unwrap();
    let id = v.db.iter_all_entries().next().unwrap().id().to_string();
    let args = json!({"id":id});
    assert_eq!(
        tool(&mut v, "get_entry", args.clone()).unwrap()["password"],
        "one"
    );
    let edit = json!({"session_id":session,"kind":"entry","mode":"deny",
        "entry":{"id":id,"title":"Updated","password":"two"}});
    set_access(&mut v, &edit).unwrap();
    assert!(tool(&mut v, "get_entry", args.clone()).is_err());
    let mut reopened = Vault::open(&json!({"path":v.path,"password":"synthetic"})).unwrap();
    let row = &reopened.json()["entries"][0];
    assert_eq!(row["title"], "Updated");
    assert_eq!(row["password"], "two");
    assert_eq!(row["mcp"]["mode"], "deny");
    let change = json!({"session_id":reopened.session_id.to_string(),"kind":"entry",
        "mode":"allow","entry":{"id":id,"title":"Unsaved"}});
    std::fs::write(&reopened.path, b"concurrent external edit").unwrap();
    assert!(set_access(&mut reopened, &change).is_err());
    assert_eq!(reopened.json()["entries"][0], *row);
    assert!(tool(&mut reopened, "get_entry", args).is_err());
}

#[test]
fn auto_type_is_scoped_and_only_the_private_dispatch_can_resolve_a_plan() {
    let (_dir, mut v) = fixture();
    let group = v.db.root_mut().add_group().id();
    let id = v.db.group_mut(group).unwrap().add_entry().id();
    {
        let mut e = v.db.entry_mut(id).unwrap();
        e.set_protected(fields::USERNAME, "demo");
        e.set_protected(fields::PASSWORD, "¡test{ENTER}🔐");
        e.set_protected(fields::URL, "https://Example.org:443/login");
        e.set_protected(fields::NOTES, "not part of typing");
    }
    let args = json!({"id":id.to_string()});
    let mut req = json!({"session_id":v.session_id.to_string(),"arguments":args});
    assert!(crate::auto_type::prepare(&v, &req).is_err());
    rule(&mut v, "group", group, "allow");
    let plan = crate::auto_type::prepare(&v, &req).unwrap();
    assert_eq!(
        plan,
        json!({"origin":"https://example.org","steps":[{"kind":"USERNAME","value":"demo"},{"kind":"TAB"},{"kind":"PASSWORD","value":"¡test{ENTER}🔐"}]})
    );
    rule(&mut v, "entry", id, "type");
    assert!(tool(&mut v, "get_entry", args.clone()).is_err());
    assert!(tool(&mut v, "get_totp", args.clone()).is_err());
    assert!(tool(&mut v, "auto_type", args.clone()).is_err());
    assert!(tool(&mut v, "mcp_auto_type", args.clone()).is_err());
    assert_eq!(
        tool(&mut v, "search_entries", json!({})).unwrap()["items"][0]["auto_type_only"],
        true
    );
    assert_eq!(crate::auto_type::prepare(&v, &req).unwrap(), plan);
    req["arguments"]["pattern"] = json!("password");
    let single = crate::auto_type::prepare(&v, &req).unwrap();
    assert_eq!(single["steps"], json!([plan["steps"][2]]));
    for bad in [
        json!("totp"),
        json!("raw"),
        json!("{PASSWORD}{ENTER}"),
        json!(false),
    ] {
        req["arguments"]["pattern"] = bad;
        assert!(crate::auto_type::prepare(&v, &req).is_err());
    }
    req["arguments"] = json!({"id":id.to_string(),"origin":"https://other.example"});
    assert!(crate::auto_type::prepare(&v, &req).is_err());
    req["arguments"] = args;
    rule(&mut v, "entry", id, "deny");
    assert!(crate::auto_type::prepare(&v, &req).is_err());
    rule(&mut v, "entry", id, "allow");
    v.db.meta.recyclebin_uuid = Some(group.uuid());
    assert!(crate::auto_type::prepare(&v, &req).is_err());
    v.db.meta.recyclebin_uuid = None;
    v.db.group_mut(group).unwrap().enable_autotype = Some(false);
    assert!(crate::auto_type::prepare(&v, &req).is_err());
    v.db.group_mut(group).unwrap().enable_autotype = None;
    v.db.entry_mut(id)
        .unwrap()
        .set_protected(fields::PASSWORD, "typed\ncommand");
    assert!(crate::auto_type::prepare(&v, &req).is_err());
}

#[test]
fn auto_type_patterns_survive_kdbx_and_reject_keyboard_macros() {
    let (_dir, mut v) = fixture();
    let session = v.session_id.to_string();
    let seq = "{USERNAME}{TAB}{TAB}{PASSWORD}";
    let r = json!({"session_id":session,"kind":"entry","mode":"type","entry":{
        "title":"example","username":"user","password":"fixture","url":"https://example.org:8443",
        "auto_type_edit":seq}});
    set_access(&mut v, &r).unwrap();
    let mut reopened = Vault::open(&json!({"path":v.path,"password":"synthetic"})).unwrap();
    let row = &reopened.json()["entries"][0];
    assert_eq!(row["auto_type"], seq);
    assert_eq!(row["mcp"]["mode"], "type");
    let mut req = json!({"session_id":session,"arguments":{"id":row["id"]}});
    assert!(crate::auto_type::prepare(&reopened, &req).is_err());
    req["session_id"] = json!(reopened.session_id.to_string());
    let plan = crate::auto_type::prepare(&reopened, &req).unwrap();
    assert_eq!(plan["origin"], "https://example.org:8443");
    assert_eq!(plan["steps"].as_array().unwrap().len(), 4);
    for seq in [
        "{TAB}",
        "{CMD}",
        "{PASSWORD}{ENTER}",
        "{USERNAME}{PASSWORD}",
        "{TAB}{PASSWORD}",
        "{USERNAME}{TAB}",
        "{TOTP}{TAB}{TOTP}",
        "{USERNAME}{TAB}{TAB}{TAB}{TAB}{PASSWORD}",
        "literal",
    ] {
        assert!(reopened
            .upsert(&json!({"id":row["id"],"auto_type_edit":seq}))
            .is_err());
    }
    reopened
        .upsert(&json!({"id":row["id"],"auto_type_edit":"off"}))
        .unwrap();
    assert!(crate::auto_type::prepare(&reopened, &req).is_err());
}

#[test]
fn auto_type_respects_folder_sequences_and_never_resolves_otp_seeds() {
    let (_dir, mut v) = fixture();
    let group = v.db.root_mut().add_group().id();
    let id = v.db.group_mut(group).unwrap().add_entry().id();
    let sequence = "{username}{TAB}{password}{ENTER}";
    v.db.group_mut(group).unwrap().default_autotype_sequence = Some(sequence.to_owned());
    let seed = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ";
    {
        let mut e = v.db.entry_mut(id).unwrap();
        e.set_protected(fields::USERNAME, "demo");
        e.set_protected(fields::PASSWORD, "fixture");
        e.set_protected(fields::URL, "https://example.test");
        e.set_protected("otp", format!("otpauth://totp/demo?secret={seed}"));
    }
    rule(&mut v, "entry", id, "type");
    let mut request =
        json!({"session_id":v.session_id.to_string(),"arguments":{"id":id.to_string()}});
    let plan = crate::auto_type::prepare(&v, &request).unwrap();
    assert_eq!(plan["steps"].as_array().unwrap().len(), 3);
    assert_eq!(plan["steps"][2]["kind"], "PASSWORD");
    assert!(tool(&mut v, "get_totp", request["arguments"].clone()).is_err());
    v.db.entry_mut(id)
        .unwrap()
        .set_protected(fields::PASSWORD, seed);
    assert!(crate::auto_type::prepare(&v, &request).is_err());
    request["arguments"]["pattern"] = json!("totp");
    match crate::auto_type::prepare(&v, &request) {
        Ok(plan) => {
            assert!(!plan.to_string().contains(seed));
            assert_eq!(plan["steps"][0]["kind"], "TOTP");
            assert_eq!(plan["steps"][0]["value"].as_str().unwrap().len(), 6);
            assert!(plan["steps"][0]["expires"].is_u64());
        }
        Err(e) => assert_eq!(e.code, "auto_type_expiring"),
    }
    for bad in [
        "http://example.test",
        "https://user@example.test",
        "file:///test",
        "",
    ] {
        v.db.entry_mut(id).unwrap().set_protected(fields::URL, bad);
        assert!(crate::auto_type::prepare(&v, &request).is_err());
    }
}
