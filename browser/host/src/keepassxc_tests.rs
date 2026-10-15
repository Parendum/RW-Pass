use super::*;
fn handshake(protocol: &mut Protocol, client: &SecretKey, id: [u8; 24]) -> Value {
    protocol.handle(&json!({"action":"change-public-keys","clientID":STANDARD.encode(id),"publicKey":STANDARD.encode(client.public_key().as_bytes()),"nonce":STANDARD.encode([1u8;24])}), |_|panic!("Key exchange must not touch app"))
}

#[test]
fn unlock_intent_requires_valid_encrypted_explicit_status_frame_and_never_idle_poll() {
    let mut protocol = Protocol::default();
    let client = SecretKey::generate(&mut OsRng);
    let id = [11; 24];
    let host = handshake(&mut protocol, &client, id);
    let flags = [
        Value::Null,
        json!(false),
        json!("false"),
        json!("TRUE"),
        json!(1),
        json!(true),
        json!("true"),
    ];
    for (index, flag) in flags.into_iter().enumerate() {
        let mut frame = encrypted(
            &client,
            &host,
            id,
            [index as u8 + 4; 24],
            json!({"action":"get-databasehash","triggerUnlock":true,"requestUnlock":true}),
        );
        frame["triggerUnlock"] = flag.clone();
        let expected = flag == true || flag == "true";
        let response = protocol.handle(&frame, |bytes| {
            let request: Value = serde_json::from_slice(bytes).unwrap();
            assert_eq!(
                request.get("requestUnlock").and_then(Value::as_bool),
                if expected { Some(true) } else { None }
            );
            Ok(Zeroizing::new(
                serde_json::to_vec(&json!({"ok":false,"errorCode":"vault_locked"})).unwrap(),
            ))
        });
        assert_eq!(response["errorCode"], "1");
        assert_eq!(
            protocol.handle(&frame, |_| panic!("Replay cannot request activation"))["errorCode"],
            "4"
        );
    }
    let mut tampered = encrypted(
        &client,
        &host,
        id,
        [40; 24],
        json!({"action":"get-databasehash"}),
    );
    tampered["triggerUnlock"] = json!("true");
    tampered["message"] = STANDARD.encode([0; 64]).into();
    assert_eq!(
        protocol.handle(&tampered, |_| panic!(
            "Unauthenticated message cannot activate"
        ))["errorCode"],
        "4"
    );
    tampered["clientID"] = STANDARD.encode([99; 24]).into();
    assert_eq!(
        protocol.handle(&tampered, |_| panic!("Unknown client cannot activate"))["errorCode"],
        "3"
    );
    let mut mismatch = encrypted(&client, &host, id, [41; 24], json!({"action":"associate"}));
    mismatch["action"] = "get-databasehash".into();
    mismatch["triggerUnlock"] = true.into();
    assert_eq!(
        protocol.handle(&mismatch, |_| panic!("Mismatched action cannot activate"))["errorCode"],
        "4"
    );
    let mut pair = encrypted(
        &client,
        &host,
        id,
        [42; 24],
        json!({"action":"associate","key":STANDARD.encode(client.public_key().as_bytes()),"idKey":STANDARD.encode([1;32])}),
    );
    pair["triggerUnlock"] = true.into();
    protocol.handle(&pair, |bytes| {
        let request: Value = serde_json::from_slice(bytes).unwrap();
        assert!(
            request.get("requestUnlock").is_none(),
            "Only explicit status triggers activation"
        );
        Ok(Zeroizing::new(
            serde_json::to_vec(&json!({"ok":false,"errorCode":"6"})).unwrap(),
        ))
    });
    protocol.poll(|bytes| {
        let request: Value = serde_json::from_slice(bytes).unwrap();
        assert!(request.get("requestUnlock").is_none());
        assert!(request["request"].get("triggerUnlock").is_none());
        Ok(Zeroizing::new(
            serde_json::to_vec(&json!({"ok":false,"errorCode":"vault_locked"})).unwrap(),
        ))
    });
}
fn encrypted(
    client: &SecretKey,
    host: &Value,
    id: [u8; 24],
    nonce: [u8; 24],
    payload: Value,
) -> Value {
    let public = PublicKey::from(decode::<32>(&host["publicKey"]).unwrap());
    let cipher = SalsaBox::new(&public, client);
    json!({"action":payload["action"],"clientID":STANDARD.encode(id),"nonce":STANDARD.encode(nonce),"message":STANDARD.encode(cipher.encrypt((&nonce).into(),serde_json::to_vec(&payload).unwrap().as_ref()).unwrap())})
}
#[test]
fn encrypted_session_approval_and_replay() {
    let mut protocol = Protocol::default();
    let client = SecretKey::generate(&mut OsRng);
    let id = [3; 24];
    let host = handshake(&mut protocol, &client, id);
    assert_eq!(host["success"], "true");
    let public = STANDARD.encode(client.public_key().as_bytes());
    let request = encrypted(
        &client,
        &host,
        id,
        [4; 24],
        json!({"action":"associate","key":public,"idKey":public}),
    );
    let denied = protocol.handle(&request, |_| {
        Ok(Zeroizing::new(
            serde_json::to_vec(&json!({"ok":false,"errorCode":"6"})).unwrap(),
        ))
    });
    assert_eq!(denied["errorCode"], "6");
    assert!(protocol.clients[&STANDARD.encode(id)].association.is_none());
    let reply = protocol.handle(&request, |_| panic!("Replay must not touch app"));
    assert_eq!(reply["errorCode"], "4");
    let request = encrypted(
        &client,
        &host,
        id,
        [6; 24],
        json!({"action":"associate","key":public,"idKey":public}),
    );
    let reply = protocol.handle(&request, |bytes| {
        let request: Value = serde_json::from_slice(bytes).unwrap();
        assert_eq!(request["op"], "keepassxc");
        assert!(request["association"].is_null());
        Ok(Zeroizing::new(
            serde_json::to_vec(&json!({"ok":true,"data":{"id":"test","hash":"hash"}})).unwrap(),
        ))
    });
    let cipher = SalsaBox::new(
        &PublicKey::from(decode::<32>(&host["publicKey"]).unwrap()),
        &client,
    );
    let plaintext = cipher
        .decrypt(
            (&decode::<24>(&reply["nonce"]).unwrap()).into(),
            STANDARD
                .decode(reply["message"].as_str().unwrap())
                .unwrap()
                .as_ref(),
        )
        .unwrap();
    let plain: Value = serde_json::from_slice(&plaintext).unwrap();
    assert_eq!(plain["id"], "test");
    assert_eq!(plain["nonce"], STANDARD.encode(increment([6; 24]).unwrap()));
    assert_eq!(
        protocol.clients[&STANDARD.encode(id)]
            .association
            .as_ref()
            .unwrap()["id"],
        "test"
    );
    assert_eq!(handshake(&mut protocol, &client, id)["success"], "true");
    assert!(protocol.clients[&STANDARD.encode(id)].association.is_none());
}
#[test]
fn rejects_bad_key_nonce_tamper_mismatch_and_unsupported() {
    let mut protocol = Protocol::default();
    let client = SecretKey::generate(&mut OsRng);
    let id = [3; 24];
    let host = handshake(&mut protocol, &client, id);
    let mut request = encrypted(
        &client,
        &host,
        id,
        [4; 24],
        json!({"action":"associate","key":STANDARD.encode([9;32]),"idKey":STANDARD.encode([5;32])}),
    );
    assert_eq!(protocol.handle(&request, |_| panic!())["errorCode"], "8");
    request["message"] = STANDARD.encode([0; 64]).into();
    assert_eq!(protocol.handle(&request, |_| panic!())["errorCode"], "4");
    request["nonce"] = STANDARD.encode([9; 23]).into();
    assert_eq!(protocol.handle(&request, |_| panic!())["errorCode"], "4");
    request["action"] = "passkeys-get".into();
    request["nonce"] = STANDARD.encode([9; 24]).into();
    assert_eq!(protocol.handle(&request, |_| panic!())["errorCode"], "12");
    request = json!({"action":"change-public-keys","clientID":STANDARD.encode(id),"publicKey":STANDARD.encode([0;32]),"nonce":STANDARD.encode([4;24])});
    assert_eq!(protocol.handle(&request, |_| panic!())["errorCode"], "3");
    assert_eq!(increment([255; 24]), None);
    assert_eq!(increment([0; 24]).unwrap()[0], 1);
}
#[test]
fn bounds_clients_and_nonces_without_evicting_replay_memory() {
    let mut protocol = Protocol::default();
    let client = SecretKey::generate(&mut OsRng);
    for n in 0..MAX_CLIENTS {
        assert_eq!(
            handshake(&mut protocol, &client, [n as u8; 24])["success"],
            "true"
        );
    }
    assert_eq!(
        handshake(&mut protocol, &client, [99; 24])["errorCode"],
        "10"
    );
    let host = handshake(&mut protocol, &client, [0; 24]);
    let slot = protocol.clients.get_mut(&STANDARD.encode([0; 24])).unwrap();
    for n in 0..MAX_NONCES {
        let mut nonce = [0; 24];
        nonce[..8].copy_from_slice(&(n as u64).to_le_bytes());
        slot.nonces.insert(nonce);
    }
    let request = encrypted(
        &client,
        &host,
        [0; 24],
        [55; 24],
        json!({"action":"get-databasehash"}),
    );
    assert_eq!(protocol.handle(&request, |_| panic!())["errorCode"], "10");
}

#[test]
fn idle_lock_hash_change_notifications_revoke_associations_but_busy_is_unknown() {
    let mut protocol = Protocol::default();
    let key = SecretKey::generate(&mut OsRng);
    let id = [8; 24];
    handshake(&mut protocol, &key, id);
    let response = |value: Value| Ok(Zeroizing::new(serde_json::to_vec(&value).unwrap()));
    assert_eq!(
        protocol
            .poll(|_| response(json!({"ok":true,"data":{"hash":"first"}})))
            .unwrap()["action"],
        "database-unlocked"
    );
    protocol
        .clients
        .get_mut(&STANDARD.encode(id))
        .unwrap()
        .association = Some(json!({"id":"approved","key":"public"}));
    assert!(protocol
        .poll(|_| response(json!({"ok":false,"code":"browser_busy"})))
        .is_none());
    assert!(protocol.clients[&STANDARD.encode(id)].association.is_some());
    assert_eq!(
        protocol
            .poll(|_| response(json!({"ok":false,"errorCode":"1"})))
            .unwrap()["action"],
        "database-locked"
    );
    assert!(protocol.clients[&STANDARD.encode(id)].association.is_none());
    assert!(protocol
        .poll(|_| response(json!({"ok":false,"errorCode":"1"})))
        .is_none());
    assert_eq!(
        protocol
            .poll(|_| response(json!({"ok":true,"data":{"hash":"first"}})))
            .unwrap()["action"],
        "database-unlocked"
    );
    protocol
        .clients
        .get_mut(&STANDARD.encode(id))
        .unwrap()
        .association = Some(json!({"id":"approved","key":"public"}));
    assert_eq!(
        protocol
            .poll(|_| response(json!({"ok":true,"data":{"hash":"different"}})))
            .unwrap()["action"],
        "database-unlocked"
    );
    assert!(protocol.clients[&STANDARD.encode(id)].association.is_none());
    assert_eq!(
        protocol
            .poll(|_| response(json!({"ok":false,"code":"browser_disabled"})))
            .unwrap()["action"],
        "database-locked"
    );
}

#[test]
fn transient_app_states_do_not_disconnect_official_extension() {
    let mut protocol = Protocol::default();
    let key = SecretKey::generate(&mut OsRng);
    let id = [7; 24];
    let host = handshake(&mut protocol, &key, id);
    for (n, app_code, wire_code) in [
        (4, "browser_busy", "6"),
        (5, "browser_disabled", "1"),
        (6, "vault_locked", "1"),
        (7, "request_cancelled", "6"),
    ] {
        let request = encrypted(
            &key,
            &host,
            id,
            [n; 24],
            json!({"action":"get-databasehash"}),
        );
        let response = protocol.handle(&request, |_| {
            Ok(Zeroizing::new(
                serde_json::to_vec(&json!({"ok":false,"errorCode":app_code})).unwrap(),
            ))
        });
        assert_eq!(response["errorCode"], wire_code);
    }
    let request = encrypted(
        &key,
        &host,
        id,
        [8; 24],
        json!({"action":"get-databasehash"}),
    );
    assert_eq!(
        protocol.handle(&request, |_| Err(io::Error::from(io::ErrorKind::NotFound)))["errorCode"],
        "1"
    );
    let request = encrypted(
        &key,
        &host,
        id,
        [9; 24],
        json!({"action":"get-databasehash"}),
    );
    assert_eq!(
        protocol.handle(&request, |_| Err(io::Error::from(io::ErrorKind::TimedOut)))["errorCode"],
        "5"
    );
}

#[test]
fn reopen_poll_retains_association_already_validated_for_current_vault() {
    let mut protocol = Protocol::default();
    let key = SecretKey::generate(&mut OsRng);
    let id = [6; 24];
    let host = handshake(&mut protocol, &key, id);
    protocol.database_known = true;
    protocol.database_hash = None; // Previously locked.
    let request = encrypted(
        &key,
        &host,
        id,
        [4; 24],
        json!({"action":"test-associate","id":"approved","key":STANDARD.encode(key.public_key().as_bytes())}),
    );
    let response = protocol.handle(&request, |_| {
        Ok(Zeroizing::new(
            serde_json::to_vec(&json!({"ok":true,"data":{"id":"approved","hash":"reopened"}}))
                .unwrap(),
        ))
    });
    assert!(response["message"].is_string());
    let event = protocol.take_notification();
    assert_eq!(event.unwrap()["action"], "database-unlocked");
    assert!(protocol.clients[&STANDARD.encode(id)].association.is_some());
    protocol.poll(|_| {
        Ok(Zeroizing::new(
            serde_json::to_vec(&json!({"ok":false,"errorCode":"vault_locked"})).unwrap(),
        ))
    });
    assert!(protocol.clients[&STANDARD.encode(id)].association.is_none());
}
