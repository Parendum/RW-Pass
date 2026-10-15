use super::*;

fn output(request: Value) -> String {
    let result = generate(&request).unwrap();
    let password = result["password"].as_str().unwrap();
    assert_eq!(result["characters"], password.chars().count());
    assert!(result["entropy_bits"].as_f64().unwrap().is_finite());
    password.to_owned()
}

#[test]
fn legacy_defaults_categories_and_bounds_remain_compatible() {
    let password = output(json!({"op":"generate"}));
    assert_eq!(password.len(), 24);
    assert!(password.chars().any(|ch| ch.is_ascii_uppercase()));
    assert!(password.chars().any(|ch| ch.is_ascii_lowercase()));
    assert!(password.chars().any(|ch| ch.is_ascii_digit()));
    assert!(password
        .chars()
        .any(|ch| "!@#$%^&*()-_=+[]{};:,.?/".contains(ch)));
    let digits = output(json!({"length":4,"uppercase":false,"lowercase":false,"symbols":false}));
    assert!(digits.chars().all(|ch| ch.is_ascii_digit()));
    assert!(generate(&json!({"length":3})).is_err());
    assert!(
        generate(&json!({"uppercase":false,"lowercase":false,"digits":false,"symbols":false}))
            .is_err()
    );
    assert!(generate(&json!({"uppercase":1})).is_err());
}

#[test]
fn advanced_group_sets_match_reference_without_control_characters() {
    for (name, count) in [
        ("uppercase", 26),
        ("lowercase", 26),
        ("digits", 10),
        ("logograms", 8),
        ("extended_ascii", 94),
        ("punctuation", 4),
        ("quotes", 2),
        ("dashes", 5),
        ("math", 7),
        ("braces", 6),
    ] {
        let unfiltered = group(name, false).unwrap();
        assert_eq!(unfiltered.len(), count, "{name}");
        assert_eq!(unique(unfiltered.clone()).len(), count);
        assert!(unfiltered
            .iter()
            .all(|ch| !ch.is_control() && !['\u{a0}', '\u{ad}'].contains(ch)));
        assert!(group(name, true)
            .unwrap()
            .iter()
            .all(|ch| !"BGIOl0168|ù".contains(*ch)));
    }
}

#[test]
fn every_nonempty_group_and_custom_unicode_group_are_represented() {
    let password = output(
        json!({"mode":"password","length":11,"character_groups":GROUP_NAMES,
        "additional_chars":"😀🦀","ensure_each_group":true,"exclude_similar":true}),
    );
    assert_eq!(password.chars().count(), 11);
    for name in GROUP_NAMES {
        let alphabet = group(name, true).unwrap();
        assert!(password.chars().any(|ch| alphabet.contains(&ch)), "{name}");
    }
    assert!(password.chars().any(|ch| "😀🦀".contains(ch)));
    assert!(generate(&json!({"mode":"password","length":2})).is_err());
    assert_eq!(
        output(json!({"mode":"password","length":1,"ensure_each_group":false})).len(),
        1
    );
}

#[test]
fn exclusions_win_over_additional_chars_and_empty_groups_are_removed() {
    let request = json!({"mode":"password","length":1,"character_groups":["digits","quotes"],
        "additional_chars":"😀😀l","excluded_chars":"0123456789\"'l","ensure_each_group":true});
    assert_eq!(output(request), "😀");
    // Explicit custom characters can override the built-in look-alike filter.
    assert_eq!(
        output(json!({"mode":"password","length":1,"character_groups":[],"additional_chars":"l"})),
        "l"
    );
    assert!(generate(
        &json!({"mode":"password","character_groups":["quotes"],"excluded_chars":"\"'"})
    )
    .is_err());
    let groups = password_groups(
        &json!({"character_groups":["digits"],"additional_chars":"22😀😀",
        "exclude_similar":false}),
    )
    .unwrap();
    assert_eq!(unique(groups.iter().flatten().copied()).len(), 11);
    assert_eq!(groups[1], vec!['2', '😀']);
}

#[test]
fn hex_pool_unicode_counts_and_maximum_length_are_supported() {
    let hex = output(json!({"mode":"password","length":64,"character_groups":[],
        "additional_chars":"0123456789abcdef","ensure_each_group":false}));
    assert_eq!(hex.len(), 64);
    assert!(hex
        .chars()
        .all(|ch| ch.is_ascii_hexdigit() && !ch.is_ascii_uppercase()));
    let unicode = output(
        json!({"mode":"password","length":1024,"character_groups":[],
        "additional_chars":"🦀🦀","ensure_each_group":false}),
    );
    assert_eq!(unicode.chars().count(), 1024);
    assert_eq!(unicode.len(), 4096);
    let result = generate(
        &json!({"mode":"password","length":1,"character_groups":[],"additional_chars":"😀"}),
    )
    .unwrap();
    assert_eq!(result["entropy_bits"], 0.0);
    assert_eq!(result["quality"], "Bad");
}

#[test]
fn eff_wordlist_is_original_complete_unique_and_digest_pinned() {
    use sha2::{Digest, Sha256};
    assert_eq!(
        hex::encode(Sha256::digest(include_bytes!(
            "../data/eff_large_wordlist.txt"
        ))),
        "addd35536511597a02fa0a9ff1e5284677b8883b83e986e43f15a3db996b903e"
    );
    assert_eq!(words().len(), 7776);
    assert_eq!(words().iter().collect::<HashSet<_>>().len(), 7776);
    assert!(words().iter().all(
        |word| !word.is_empty() && word.chars().all(|ch| ch.is_ascii_lowercase() || ch == '-')
    ));
    let numbers: Vec<_> = include_str!("../data/eff_large_wordlist.txt")
        .lines()
        .map(|line| line.split_once('\t').unwrap().0)
        .collect();
    assert_eq!(numbers.iter().collect::<HashSet<_>>().len(), 7776);
    assert!(numbers
        .iter()
        .all(|number| number.len() == 5
            && number.bytes().all(|digit| (b'1'..=b'6').contains(&digit))));
}

#[test]
fn passphrase_cases_and_word_selection_entropy_follow_reference() {
    for case in ["lower", "upper", "title", "mixed"] {
        let result = generate(&json!({"mode":"passphrase","word_case":case})).unwrap();
        let password = result["password"].as_str().unwrap();
        let phrase: Vec<_> = password.split(' ').collect();
        assert_eq!(phrase.len(), 7);
        assert_eq!(result["word_count"], 7);
        assert!((result["entropy_bits"].as_f64().unwrap() - 7.0 * 7776f64.log2()).abs() < 1e-10);
        assert_eq!(result["quality"], "Good");
        for word in &phrase {
            assert!(words().contains(&word.to_ascii_lowercase().as_str()));
            match case {
                "lower" => assert_eq!(*word, word.to_ascii_lowercase()),
                "upper" => assert_eq!(*word, word.to_ascii_uppercase()),
                "title" => {
                    assert!(word.as_bytes()[0].is_ascii_uppercase());
                    assert_eq!(word[1..], word[1..].to_ascii_lowercase());
                }
                _ => {}
            }
        }
        if case == "mixed" {
            assert_eq!(
                phrase
                    .iter()
                    .filter(|word| **word == word.to_ascii_uppercase())
                    .count(),
                1
            );
        }
    }
}

#[test]
fn passphrase_unicode_and_empty_separators_and_extreme_counts() {
    let unicode = output(json!({"mode":"passphrase","word_count":3,"separator":"🔑::"}));
    assert_eq!(unicode.split("🔑::").count(), 3);
    let empty = output(json!({"mode":"passphrase","word_count":2,"separator":""}));
    assert!(!empty.contains(' '));
    let single =
        generate(&json!({"mode":"passphrase","word_count":1,"word_case":"mixed"})).unwrap();
    assert_eq!(
        single["password"].as_str().unwrap(),
        single["password"].as_str().unwrap().to_ascii_uppercase()
    );
    let maximum = generate(&json!({"mode":"passphrase","word_count":128})).unwrap();
    assert_eq!(
        maximum["password"].as_str().unwrap().split(' ').count(),
        128
    );
    assert_eq!(maximum["quality"], "Excellent");
}

#[test]
fn pattern_strength_and_quality_thresholds_follow_keepassxc() {
    assert!(password_bits("passwordpassword", 26) < password_bits("X7q!mR4@vJ9#tB2$", 90));
    assert_eq!(password_bits(&"a".repeat(1024), 1), 0.0);
    let prefix = "mX7!".repeat(64);
    assert!(
        (password_bits(&(prefix.clone() + &"a".repeat(768)), 90)
            - 4.0 * password_bits(&prefix, 90))
        .abs()
            < 1e-9
    );
    for (bits, label) in [
        (0.0, "Bad"),
        (0.01, "Poor"),
        (39.99, "Poor"),
        (40.0, "Weak"),
        (74.99, "Weak"),
        (75.0, "Good"),
        (99.99, "Good"),
        (100.0, "Excellent"),
    ] {
        assert_eq!(quality(bits), label);
    }
}

#[test]
fn fixed_disposable_values_match_independent_keepassxc_c_oracle() {
    // Deliberately public test fixtures, never real credentials. Expected values
    // were obtained by independently compiling references/keepassxc's source.
    for (password, expected) in [
        ("password", 1.0),
        ("passwordpassword", 2.0),
        ("qwerty123456", 3.0),
        ("abcdefghijklmnop", 5.0),
        ("aaaaaaaaaaaaaaaa", 6.0),
        ("X7q!mR4@vJ9#tB2$", 96.04881802873949),
        (
            "zzW-zBsAM8K$EZLR=3I]+gUvM}o}D4k_:#7Cc*Jkl,tn0nydF4",
            295.90651710279195,
        ),
    ] {
        assert!((strength::estimate(password) - expected).abs() < 1e-9);
    }
    let password = "zzW-zBsAM8K$EZLR=3I]+gUvM}o}D4k_:#7Cc*Jkl,tn0nydF4";
    assert_eq!(password.len(), 50);
    assert!(password_bits(password, 94) > 250.0);
    assert_eq!(quality(password_bits(password, 94)), "Excellent");
}

#[test]
fn estimator_uses_256_utf16_units_and_qt5_split_surrogate_conversion() {
    let bmp = "界".repeat(256); // Maximum768UTF8bytes plus a zero terminator.
    assert!((strength::estimate(&bmp) - 27.931568569324174).abs() < 1e-9);
    assert!((strength::estimate(&"界".repeat(1024)) - 4.0 * strength::estimate(&bmp)).abs() < 1e-9);
    let emoji = "😀".repeat(128); // 256 UTF16units, not128 units or512 units.
    assert!((strength::estimate(&emoji) - 33.5754247590989).abs() < 1e-9);
    assert!(
        (strength::estimate(&(emoji.clone() + "x")) - strength::estimate(&emoji) * 257.0 / 256.0)
            .abs()
            < 1e-9
    );
    assert!(
        (strength::estimate(&"😀".repeat(1024)) - 8.0 * strength::estimate(&emoji)).abs() < 1e-9
    );
    let complete_pair = "a".repeat(254) + "😀";
    assert!((strength::estimate(&complete_pair) - 38.89780438077183).abs() < 1e-9);
    let split_pair = "a".repeat(255) + "😀";
    let qt5_prefix = "a".repeat(255) + "?";
    assert!(
        (strength::estimate(&split_pair) - strength::estimate(&qt5_prefix) * 257.0 / 256.0).abs()
            < 1e-9
    );
}

#[test]
fn estimator_rejects_interior_nuls_and_oversized_input_without_truncation() {
    for password in [
        String::new(),
        "\0password".into(),
        "password\0suffix".into(),
        "x".repeat(256) + "\0suffix",
        "x".repeat(1025),
    ] {
        assert_eq!(strength::estimate(&password), 0.0);
    }
    let result = generate(&json!({"mode":"password","length":1,"character_groups":[],
        "additional_chars":"\0"}))
    .unwrap();
    assert_eq!(result["password"], "\0");
    assert_eq!(result["quality"], "Bad");
    for password in ["password", "123456", "😀", "界", "p\nq"] {
        let bits = strength::estimate(password);
        assert!(bits.is_finite() && bits >= 0.0);
    }
}

#[test]
fn embedded_dictionary_estimator_supports_concurrent_calls() {
    std::thread::scope(|scope| {
        let mut workers = Vec::new();
        for _ in 0..8 {
            workers.push(scope.spawn(|| {
                for _ in 0..16 {
                    assert_eq!(strength::estimate("passwordpassword"), 2.0);
                    assert!(
                        (strength::estimate("X7q!mR4@vJ9#tB2$") - 96.04881802873949).abs() < 1e-9
                    );
                }
            }));
        }
        for worker in workers {
            worker.join().unwrap();
        }
    });
}

#[test]
fn invalid_or_incompatible_options_are_rejected_without_silent_fallbacks() {
    for request in [
        json!(null),
        json!([]),
        json!({"mode":null}),
        json!({"mode":"unknown"}),
        json!({"mode":"password","length":0}),
        json!({"mode":"password","length":1025}),
        json!({"mode":"password","length":-1}),
        json!({"mode":"password","length":1.5}),
        json!({"mode":"password","length":"32"}),
        json!({"mode":"password","length":null}),
        json!({"mode":"password","character_groups":"digits"}),
        json!({"mode":"password","character_groups":[null]}),
        json!({"mode":"password","character_groups":["hex"]}),
        json!({"mode":"password","character_groups":["digits","digits"]}),
        json!({"mode":"password","character_groups":[]}),
        json!({"mode":"password","ensure_each_group":1}),
        json!({"mode":"password","exclude_similar":null}),
        json!({"mode":"password","additional_chars":true}),
        json!({"mode":"password","excluded_chars":[]}),
        json!({"mode":"password","additional_chars":"a".repeat(4097)}),
        json!({"mode":"password","excluded_chars":"a".repeat(4097)}),
        json!({"mode":"password","symbols":true}),
        json!({"character_groups":["digits"]}),
        json!({"mode":"passphrase","word_count":0}),
        json!({"mode":"passphrase","word_count":129}),
        json!({"mode":"passphrase","word_count":1.2}),
        json!({"mode":"passphrase","word_count":null}),
        json!({"mode":"passphrase","separator":42}),
        json!({"mode":"passphrase","separator":"a".repeat(129)}),
        json!({"mode":"passphrase","word_case":"random"}),
        json!({"mode":"passphrase","length":32}),
        json!({"mode":"password","lengthh":32}),
    ] {
        assert_eq!(
            generate(&request).unwrap_err().code,
            "invalid_request",
            "{request}"
        );
    }
}

#[test]
fn unbiased_random_index_handles_singleton_and_non_power_of_two_ranges() {
    assert!(random_index(0).is_err());
    assert_eq!(random_index(1).unwrap(), 0);
    for size in [3, 10, 62, 7776] {
        for _ in 0..100 {
            assert!(random_index(size).unwrap() < size);
        }
    }
}
