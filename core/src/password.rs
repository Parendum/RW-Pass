use crate::error::{Error, Result};
use serde_json::{json, Value};
use std::{collections::HashSet, sync::OnceLock};
use zeroize::Zeroizing;

#[path = "password_strength.rs"]
mod strength;

const GROUP_NAMES: [&str; 10] = [
    "uppercase",
    "lowercase",
    "digits",
    "logograms",
    "extended_ascii",
    "punctuation",
    "quotes",
    "dashes",
    "math",
    "braces",
];
const LEGACY_FIELDS: [&str; 6] = [
    "op",
    "length",
    "uppercase",
    "lowercase",
    "digits",
    "symbols",
];
const PASSWORD_FIELDS: [&str; 8] = [
    "op",
    "mode",
    "length",
    "character_groups",
    "additional_chars",
    "excluded_chars",
    "exclude_similar",
    "ensure_each_group",
];
const PASSPHRASE_FIELDS: [&str; 5] = ["op", "mode", "word_count", "separator", "word_case"];

fn invalid(message: impl Into<String>) -> Error {
    Error::new("invalid_request", message)
}

// Reject the short residue of the full u64 range, so modulo reduction is unbiased.
fn random_index(n: usize) -> Result<usize> {
    if n == 0 {
        return Err(invalid("The character or word pool is empty"));
    }
    let n = n as u64;
    let threshold = n.wrapping_neg() % n;
    loop {
        let mut bytes = [0u8; 8];
        getrandom::fill(&mut bytes)
            .map_err(|_| Error::new("random_failed", "System random source unavailable"))?;
        let value = u64::from_le_bytes(bytes);
        if value >= threshold {
            return Ok((value % n) as usize);
        }
    }
}

fn fields(v: &Value, allowed: &[&str]) -> Result<()> {
    let object = v
        .as_object()
        .ok_or_else(|| invalid("Generator options must be an object"))?;
    if let Some(name) = object.keys().find(|name| !allowed.contains(&name.as_str())) {
        return Err(invalid(format!("Unsupported generator option: {name}")));
    }
    Ok(())
}

fn integer(v: &Value, name: &str, default: usize, min: usize, max: usize) -> Result<usize> {
    match v.get(name) {
        None => Ok(default),
        Some(value) => value
            .as_u64()
            .filter(|value| (min as u64..=max as u64).contains(value))
            .map(|value| value as usize)
            .ok_or_else(|| invalid(format!("{name} must be an integer from {min} to {max}"))),
    }
}

fn boolean(v: &Value, name: &str, default: bool) -> Result<bool> {
    match v.get(name) {
        None => Ok(default),
        Some(value) => value
            .as_bool()
            .ok_or_else(|| invalid(format!("{name} must be a boolean"))),
    }
}

fn string<'a>(v: &'a Value, name: &str, default: &'a str, max: usize) -> Result<&'a str> {
    match v.get(name) {
        None => Ok(default),
        Some(value) => value
            .as_str()
            .filter(|text| text.chars().count() <= max)
            .ok_or_else(|| {
                invalid(format!(
                    "{name} must be a string of at most {max} characters"
                ))
            }),
    }
}

fn unique(chars: impl IntoIterator<Item = char>) -> Vec<char> {
    let mut seen = HashSet::new();
    chars.into_iter().filter(|ch| seen.insert(*ch)).collect()
}

// Character classes and the built-in look-alike exclusions follow the inspected
// KeePassXC interface. This is an original Rust implementation, not copied code.
fn group(name: &str, exclude_similar: bool) -> Result<Vec<char>> {
    let chars: Vec<char> = match name {
        "uppercase" => ('A'..='Z').collect(),
        "lowercase" => ('a'..='z').collect(),
        "digits" => ('0'..='9').collect(),
        "logograms" => "#$%&@^\u{60}~".chars().collect(),
        "extended_ascii" => ('\u{a1}'..='\u{ac}').chain('\u{ae}'..='\u{ff}').collect(),
        "punctuation" => ",.:;".chars().collect(),
        "quotes" => "\"'".chars().collect(),
        "dashes" => "-/\\_|".chars().collect(),
        "math" => "!*+<=>?".chars().collect(),
        "braces" => "()[]{}".chars().collect(),
        _ => return Err(invalid(format!("Unknown character group: {name}"))),
    };
    Ok(chars
        .into_iter()
        .filter(|ch| !exclude_similar || !"BGIOl0168|ù".contains(*ch))
        .collect())
}

fn password_groups(v: &Value) -> Result<Vec<Vec<char>>> {
    let exclude_similar = boolean(v, "exclude_similar", true)?;
    let mut groups = Vec::new();
    if let Some(names) = v.get("character_groups") {
        let names = names
            .as_array()
            .ok_or_else(|| invalid("character_groups must be an array"))?;
        if names.len() > GROUP_NAMES.len() {
            return Err(invalid("Too many character groups"));
        }
        let mut seen = HashSet::new();
        for name in names {
            let name = name
                .as_str()
                .ok_or_else(|| invalid("Character group names must be strings"))?;
            if !seen.insert(name) {
                return Err(invalid("Character groups must not be repeated"));
            }
            groups.push(group(name, exclude_similar)?);
        }
    } else {
        for name in ["uppercase", "lowercase", "digits"] {
            groups.push(group(name, exclude_similar)?);
        }
    }
    let additional = string(v, "additional_chars", "", 4096)?;
    if !additional.is_empty() {
        // Explicit custom characters are an additional group and, as in XC,
        // can include look-alikes. Explicit exclusions always take precedence.
        groups.push(unique(additional.chars()));
    }
    let excluded: HashSet<char> = string(v, "excluded_chars", "", 4096)?.chars().collect();
    for group in &mut groups {
        group.retain(|ch| !excluded.contains(ch));
    }
    groups.retain(|group| !group.is_empty());
    Ok(groups)
}

fn quality(bits: f64) -> &'static str {
    if bits <= 0.0 {
        "Bad"
    } else if bits < 40.0 {
        "Poor"
    } else if bits < 75.0 {
        "Weak"
    } else if bits < 100.0 {
        "Good"
    } else {
        "Excellent"
    }
}

fn password_bits(password: &str, alphabet_size: usize) -> f64 {
    if alphabet_size <= 1 {
        return 0.0;
    }
    let estimate = strength::estimate(password);
    let maximum = password.chars().count() as f64 * (alphabet_size as f64).log2();
    if estimate.is_finite() {
        estimate.max(0.0).min(maximum)
    } else {
        0.0
    }
}

/// Estimate an existing entry password without returning any of its content.
/// Generation-pool caps do not apply: an imported password has no known pool.
pub fn estimate(password: &str) -> Value {
    if password.is_empty() {
        return json!({"empty":true,"entropy_bits":null,"quality":null});
    }
    if password.contains('\0') || password.chars().take(1025).count() > 1024 {
        return json!({"empty":false,"entropy_bits":null,"quality":null,"error":"Strength unavailable"});
    }
    let bits = strength::estimate(password);
    json!({"empty":false,"entropy_bits":bits,"quality":quality(bits)})
}

fn generate_password(groups: Vec<Vec<char>>, length: usize, ensure_each: bool) -> Result<Value> {
    if groups.is_empty() {
        return Err(invalid(
            "Enable a character group or provide additional characters",
        ));
    }
    if ensure_each && length < groups.len() {
        return Err(invalid(
            "Password length is smaller than the nonempty character group count",
        ));
    }
    // Deduplication avoids overweighting a custom character also in a built-in group.
    let alphabet = unique(groups.iter().flatten().copied());
    let mut chars = Zeroizing::new(Vec::with_capacity(length));
    if ensure_each {
        for group in &groups {
            chars.push(group[random_index(group.len())?]);
        }
    }
    while chars.len() < length {
        chars.push(alphabet[random_index(alphabet.len())?]);
    }
    if ensure_each {
        for i in (1..chars.len()).rev() {
            let j = random_index(i + 1)?;
            chars.swap(i, j);
        }
    }
    let password = Zeroizing::new(chars.iter().collect::<String>());
    let bits = password_bits(&password, alphabet.len());
    Ok(
        json!({"password":password.as_str(),"entropy_bits":bits,"quality":quality(bits),"characters":length}),
    )
}

fn words() -> &'static [&'static str] {
    static WORDS: OnceLock<Vec<&'static str>> = OnceLock::new();
    WORDS.get_or_init(|| {
        include_str!("../data/eff_large_wordlist.txt")
            .lines()
            .filter_map(|line| line.split_once('\t').map(|(_, word)| word))
            .collect()
    })
}

fn generate_passphrase(v: &Value) -> Result<Value> {
    fields(v, &PASSPHRASE_FIELDS)?;
    let count = integer(v, "word_count", 7, 1, 128)?;
    let separator = string(v, "separator", " ", 128)?;
    let case = string(v, "word_case", "lower", 5)?;
    if !["lower", "upper", "title", "mixed"].contains(&case) {
        return Err(invalid("word_case must be lower, upper, title or mixed"));
    }
    let upper_index = if case == "mixed" {
        Some(random_index(count)?)
    } else {
        None
    };
    let list = words();
    let mut password = Zeroizing::new(String::new());
    for i in 0..count {
        if i != 0 {
            password.push_str(separator);
        }
        let word = list[random_index(list.len())?];
        // Bundled EFF words contain ASCII letters and four internal hyphens.
        for (position, ch) in word.chars().enumerate() {
            password.push(
                if case == "upper" || upper_index == Some(i) || (case == "title" && position == 0) {
                    ch.to_ascii_uppercase()
                } else {
                    ch
                },
            );
        }
    }
    let bits = count as f64 * (list.len() as f64).log2();
    let characters = password.chars().count();
    Ok(
        json!({"password":password.as_str(),"entropy_bits":bits,"quality":quality(bits),"characters":characters,"word_count":count}),
    )
}

pub fn generate(v: &Value) -> Result<Value> {
    match v.get("mode") {
        None => {
            fields(v, &LEGACY_FIELDS)?;
            let length = integer(v, "length", 24, 4, 1024)?;
            let mut groups = Vec::new();
            for (name, chars) in [
                ("uppercase", "ABCDEFGHIJKLMNOPQRSTUVWXYZ"),
                ("lowercase", "abcdefghijklmnopqrstuvwxyz"),
                ("digits", "0123456789"),
                ("symbols", "!@#$%^&*()-_=+[]{};:,.?/"),
            ] {
                if boolean(v, name, true)? {
                    groups.push(chars.chars().collect());
                }
            }
            generate_password(groups, length, true)
        }
        Some(Value::String(mode)) if mode == "password" => {
            fields(v, &PASSWORD_FIELDS)?;
            let length = integer(v, "length", 32, 1, 1024)?;
            let ensure_each = boolean(v, "ensure_each_group", true)?;
            generate_password(password_groups(v)?, length, ensure_each)
        }
        Some(Value::String(mode)) if mode == "passphrase" => generate_passphrase(v),
        Some(_) => Err(invalid(
            "mode must be password or passphrase; omit it for legacy options",
        )),
    }
}

#[cfg(test)]
#[path = "password_tests.rs"]
mod tests;
