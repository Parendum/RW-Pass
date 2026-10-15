use super::*;

const SEED: &str = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ";

#[test]
fn uri_and_keeotp_parsing_normalize_without_secret_leaks_in_errors() {
    let config=Config::parse(&json!({"secret":format!("otpauth://totp/Example%3Aalice?secret={SEED}&digits=8&period=60&algorithm=SHA256"),
        "digits":6,"period":30,"algorithm":"SHA1"})).unwrap();
    assert_eq!(
        config.json(),
        json!({"secret":SEED,"digits":8,"period":60,"algorithm":"SHA256","steam":false})
    );
    let keeotp = Config::parse(
        &json!({"secret":format!("key={SEED}&size=8&step=60&otpHashMode=HMAC-SHA-256&type=totp")}),
    )
    .unwrap();
    assert_eq!(config, keeotp);
    let lowercase =
        Config::parse(&json!({"secret":"gezd-gnbv gy3tqojq gezdgnbvgy3tqojq"})).unwrap();
    assert_eq!(lowercase.secret.as_str(), SEED);
    let padded = Config::parse(&json!({"secret":"MY======"})).unwrap();
    assert_eq!(padded.key.as_slice(), b"f");
    assert_eq!(padded.secret.as_str(), "MY");
    let result = preview(&json!({"config":{"secret":SEED}})).unwrap();
    assert_eq!(result["config"]["secret"], SEED);
    assert_eq!(result["code"].as_str().unwrap().len(), 6);
    assert!(result["remaining"].as_u64().unwrap() <= 30);
    assert!(!format!("{config:?}").contains(SEED));
}

#[test]
fn steam_codes_and_canonical_uri_roundtrip_keep_mode_and_custom_period() {
    let config = Config::parse(&json!({"secret":SEED,"steam":true,"period":45})).unwrap();
    assert_eq!(config.json()["digits"], 5);
    let standard_period = Config::parse(&json!({"secret":SEED,"steam":true})).unwrap();
    for (time, expected) in [
        (0, "GG5F5"),
        (29, "GG5F5"),
        (30, "PV9M4"),
        (59, "PV9M4"),
        (1111111109, "PY4YB"),
    ] {
        assert_eq!(standard_period.code(time).unwrap()["code"], expected);
    }
    for title in ["Steam", "Steam:work", "correo 🔐", "", "x"] {
        let uri = config.uri(title, "alice+test@example.org");
        assert_eq!(Config::parse_uri(&uri).unwrap(), config);
        let normal = Config::parse(&json!({"secret":SEED})).unwrap();
        assert_eq!(
            Config::parse_uri(&normal.uri(title, "alice")).unwrap(),
            normal
        );
    }
    for suffix in ["&encoder=steam", "&issuer=Steam"] {
        let parsed =
            Config::parse_uri(&format!("otpauth://totp/account?secret={SEED}{suffix}")).unwrap();
        assert!(parsed.steam);
    }
    assert!(
        Config::parse_uri(&format!("otpauth://totp/Steam%3Aaccount?secret={SEED}"))
            .unwrap()
            .steam
    );
}

#[test]
fn digit_range_period_bounds_and_timestamp_overflow_are_safe() {
    for digits in 6..=10 {
        let config = Config::parse(&json!({"secret":SEED,"digits":digits,"period":1})).unwrap();
        assert_eq!(
            config.code(59).unwrap()["code"].as_str().unwrap().len(),
            digits as usize
        );
        assert_eq!(config.code(59).unwrap()["remaining"], 1);
        assert_eq!(config.code(59).unwrap()["valid_until"], 60);
        assert_eq!(config.code(u64::MAX).unwrap_err().code, "clock_error");
    }
    assert_eq!(
        Config::parse(&json!({"secret":SEED,"period":86400}))
            .unwrap()
            .code(0)
            .unwrap()["remaining"],
        86400
    );
}

#[test]
fn invalid_options_and_uris_are_strict_and_errors_never_echo_secrets() {
    for config in [
        json!(null),
        json!({}),
        json!({"secret":1}),
        json!({"secret":""}),
        json!({"secret":"!!!"}),
        json!({"secret":"MZ"}),
        json!({"secret":"MY====="}),
        json!({"secret":"MY===A=="}),
        json!({"secret":SEED,"digits":5}),
        json!({"secret":SEED,"digits":11}),
        json!({"secret":SEED,"digits":6.1}),
        json!({"secret":SEED,"period":0}),
        json!({"secret":SEED,"period":86401}),
        json!({"secret":SEED,"period":-1}),
        json!({"secret":SEED,"period":null}),
        json!({"secret":SEED,"steam":"true"}),
        json!({"secret":SEED,"algorithm":"MD5"}),
        json!({"secret":SEED,"steam":true,"algorithm":"SHA256"}),
        json!({"secret":SEED,"unknown":true}),
        json!({"secret":"A".repeat(8193)}),
        json!({"secret":BASE32_NOPAD.encode(&vec![0;1025])}),
    ] {
        let error = Config::parse(&config).unwrap_err();
        assert!(!error.message.contains(SEED));
    }
    for uri in [
        "otpauth://hotp/account?secret=MY&counter=0",
        "key=MY&type=hotp",
        "key=MY&counter=0",
    ] {
        assert_eq!(Config::parse_uri(uri).unwrap_err().code, "unsupported_otp");
    }
    for uri in [
        "https://totp/account?secret=MY",
        "otpauth://evil/account?secret=MY",
        "otpauth://totp/account",
        "otpauth://totp/account?issuer=x",
        "otpauth://totp/account?secret=MY&secret=MY",
        "otpauth://totp/account?secret=MY&%73ecret=MY",
        "otpauth://totp/account?secret=M%ZZ",
        "otpauth://totp/account?secret=MY&issuer=%FF",
        "otpauth://totp/account?secret=MY&issuer=%00",
        "otpauth://totp/account?secret=MY&algorithm=MD5",
        "otpauth://totp/account?secret=MY&period=0",
        "otpauth://totp/account?secret=MY&digits=11",
        "otpauth://totp/account?secret=MY&encoder=other",
        "otpauth://totp/account?secret=MY#fragment",
        "key=MY&size=6&encoding=base64",
    ] {
        assert!(Config::parse_uri(uri).is_err());
    }
}

#[test]
fn rfc6238_all_algorithms_all_official_timestamps() {
    let times = [
        59,
        1111111109,
        1111111111,
        1234567890,
        2000000000,
        20000000000,
    ];
    for (algorithm, secret, expected) in [
        (
            Algorithm::Sha1,
            b"12345678901234567890".as_slice(),
            [
                "94287082", "07081804", "14050471", "89005924", "69279037", "65353130",
            ],
        ),
        (
            Algorithm::Sha256,
            b"12345678901234567890123456789012".as_slice(),
            [
                "46119246", "68084774", "67062674", "91819424", "90698825", "77737706",
            ],
        ),
        (
            Algorithm::Sha512,
            b"1234567890123456789012345678901234567890123456789012345678901234".as_slice(),
            [
                "90693936", "25091201", "99943326", "93441116", "38618901", "47863826",
            ],
        ),
    ] {
        let config = Config::new(key(secret.to_vec()).unwrap(), 8, 30, algorithm, false).unwrap();
        for (time, expected) in times.into_iter().zip(expected) {
            assert_eq!(config.code(time).unwrap()["code"], expected);
        }
    }
}

#[test]
fn rfc4226_moving_counter_vectors_leading_zeros_and_rollover() {
    let config = Config::new(
        key(b"12345678901234567890".to_vec()).unwrap(),
        6,
        30,
        Algorithm::Sha1,
        false,
    )
    .unwrap();
    for (counter, expected) in [
        "755224", "287082", "359152", "969429", "338314", "254676", "287922", "162583", "399871",
        "520489",
    ]
    .into_iter()
    .enumerate()
    {
        assert_eq!(config.code(counter as u64 * 30).unwrap()["code"], expected);
    }
    assert_eq!(config.code(29).unwrap()["remaining"], 1);
    assert_eq!(config.code(29).unwrap()["valid_until"], 30);
    assert_eq!(config.code(30).unwrap()["remaining"], 30);
    assert_eq!(config.code(30).unwrap()["valid_until"], 60);
    assert_ne!(
        config.code(29).unwrap()["code"],
        config.code(30).unwrap()["code"]
    );
    let eight = Config::new(
        key(b"12345678901234567890".to_vec()).unwrap(),
        8,
        30,
        Algorithm::Sha1,
        false,
    )
    .unwrap();
    assert_eq!(eight.code(1111111109).unwrap()["code"], "07081804");
}
