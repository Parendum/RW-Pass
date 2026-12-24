//! Original TOTP implementation and KeePass field adapters; no reference code copied.
use crate::error::{Error, Result};
use base64::{
    engine::general_purpose::{STANDARD, STANDARD_NO_PAD},
    Engine as _,
};
use data_encoding::{BASE32, BASE32HEX_NOPAD, BASE32_NOPAD};
use hmac::{Hmac, KeyInit, Mac};
use keepass::db::EntryRef;
use serde_json::{json, Value};
use std::{
    collections::BTreeMap,
    time::{SystemTime, UNIX_EPOCH},
};
use zeroize::Zeroizing;

pub const FIELDS: [&str; 10] = [
    "otp",
    "TOTP Seed",
    "TOTP Settings",
    "TimeOtp-Secret",
    "TimeOtp-Secret-Hex",
    "TimeOtp-Secret-Base32",
    "TimeOtp-Secret-Base64",
    "TimeOtp-Length",
    "TimeOtp-Period",
    "TimeOtp-Algorithm",
];
const HOTP_FIELDS: [&str; 7] = [
    "HmacOtp-Secret",
    "HmacOtp-Secret-Hex",
    "HmacOtp-Secret-Base32",
    "HmacOtp-Secret-Base64",
    "HmacOtp-Counter",
    "HmacOtp-Length",
    "HmacOtp-Algorithm",
];
const MAX_KEY_BYTES: usize = 1024;
const MAX_INPUT_BYTES: usize = 8192;

fn invalid(message: &'static str) -> Error {
    Error::new("invalid_otp", message)
}
fn hotp() -> Error {
    Error::new("unsupported_otp", "Counter-based HOTP is not supported")
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Algorithm {
    Sha1,
    Sha256,
    Sha512,
}
impl Algorithm {
    fn parse(text: &str) -> Result<Self> {
        match text.to_ascii_uppercase().replace('-', "").as_str() {
            "SHA1" | "HMACSHA1" => Ok(Self::Sha1),
            "SHA256" | "HMACSHA256" => Ok(Self::Sha256),
            "SHA512" | "HMACSHA512" => Ok(Self::Sha512),
            _ => Err(invalid("Unsupported OTP hash algorithm")),
        }
    }
    fn name(self) -> &'static str {
        match self {
            Self::Sha1 => "SHA1",
            Self::Sha256 => "SHA256",
            Self::Sha512 => "SHA512",
        }
    }
}

#[derive(PartialEq, Eq)]
pub struct Config {
    key: Zeroizing<Vec<u8>>,
    secret: Zeroizing<String>,
    digits: u32,
    period: u64,
    algorithm: Algorithm,
    steam: bool,
}
impl std::fmt::Debug for Config {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("OtpConfig")
            .field("secret", &"[redacted]")
            .field("digits", &self.digits)
            .field("period", &self.period)
            .field("algorithm", &self.algorithm)
            .field("steam", &self.steam)
            .finish()
    }
}

fn number(text: &str, minimum: u64, maximum: u64) -> Result<u64> {
    text.trim()
        .parse::<u64>()
        .ok()
        .filter(|value| (minimum..=maximum).contains(value))
        .ok_or_else(|| invalid("OTP number is outside the supported range"))
}
fn base32(text: &str) -> Result<Zeroizing<Vec<u8>>> {
    if text.len() > MAX_INPUT_BYTES {
        return Err(invalid("OTP secret is too large"));
    }
    let cleaned = Zeroizing::new(
        text.chars()
            .filter(|ch| !ch.is_ascii_whitespace() && *ch != '-')
            .map(|ch| ch.to_ascii_uppercase())
            .collect::<String>(),
    );
    let bytes = if cleaned.contains('=') {
        BASE32.decode(cleaned.as_bytes())
    } else {
        BASE32_NOPAD.decode(cleaned.as_bytes())
    }
    .map_err(|_| invalid("OTP secret is not valid Base32"))?;
    key(bytes)
}
fn key(bytes: Vec<u8>) -> Result<Zeroizing<Vec<u8>>> {
    let bytes = Zeroizing::new(bytes);
    if bytes.is_empty() || bytes.len() > MAX_KEY_BYTES {
        return Err(invalid("OTP secret must contain 1 to 1024 decoded bytes"));
    }
    Ok(bytes)
}
fn legacy_key(text: &str) -> Result<Zeroizing<Vec<u8>>> {
    if let Ok(bytes) = base32(text) {
        return Ok(bytes);
    }
    if text.len() > MAX_INPUT_BYTES {
        return Err(invalid("OTP secret is too large"));
    }
    let cleaned = Zeroizing::new(
        text.chars()
            .filter(|ch| !ch.is_ascii_whitespace())
            .map(|ch| ch.to_ascii_uppercase())
            .collect::<String>(),
    );
    if let Ok(bytes) = BASE32HEX_NOPAD.decode(cleaned.trim_end_matches('=').as_bytes()) {
        return key(bytes);
    }
    let cleaned = Zeroizing::new(
        text.chars()
            .filter(|ch| !ch.is_ascii_whitespace())
            .collect::<String>(),
    );
    key(STANDARD
        .decode(cleaned.as_bytes())
        .or_else(|_| STANDARD_NO_PAD.decode(cleaned.as_bytes()))
        .map_err(|_| invalid("Legacy OTP seed encoding is invalid"))?)
}

fn percent_decode(text: &str) -> Result<Zeroizing<String>> {
    let mut decoded = Zeroizing::new(Vec::with_capacity(text.len()));
    let bytes = text.as_bytes();
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' {
            let pair = bytes
                .get(i + 1..i + 3)
                .ok_or_else(|| invalid("OTP URI has invalid percent encoding"))?;
            let high = (pair[0] as char)
                .to_digit(16)
                .ok_or_else(|| invalid("OTP URI has invalid percent encoding"))?;
            let low = (pair[1] as char)
                .to_digit(16)
                .ok_or_else(|| invalid("OTP URI has invalid percent encoding"))?;
            decoded.push((high * 16 + low) as u8);
            i += 3;
        } else {
            decoded.push(bytes[i]);
            i += 1;
        }
    }
    let decoded =
        std::str::from_utf8(&decoded).map_err(|_| invalid("OTP URI is not valid UTF-8"))?;
    if decoded.contains('\0') {
        return Err(invalid("OTP URI contains a NUL character"));
    }
    Ok(Zeroizing::new(decoded.to_owned()))
}
fn query(text: &str) -> Result<BTreeMap<String, Zeroizing<String>>> {
    let mut output = BTreeMap::new();
    for item in text.split('&') {
        let (name, value) = item
            .split_once('=')
            .ok_or_else(|| invalid("OTP URI query is malformed"))?;
        let name = percent_decode(name)?;
        if output
            .insert(name.to_string(), percent_decode(value)?)
            .is_some()
        {
            return Err(invalid("OTP URI contains duplicate parameters"));
        }
        if output.len() > 32 {
            return Err(invalid("OTP URI has too many parameters"));
        }
    }
    Ok(output)
}
impl Config {
    fn new(
        key: Zeroizing<Vec<u8>>,
        digits: u32,
        period: u64,
        algorithm: Algorithm,
        steam: bool,
    ) -> Result<Self> {
        if !(1..=86400).contains(&period) {
            return Err(invalid("OTP period must be 1 to 86400 seconds"));
        }
        if steam && algorithm != Algorithm::Sha1 {
            return Err(invalid("Steam OTP requires SHA1"));
        }
        let digits = if steam { 5 } else { digits };
        if !steam && !(6..=10).contains(&digits) {
            return Err(invalid("OTP length must be 6 to 10 digits"));
        }
        let secret = Zeroizing::new(BASE32_NOPAD.encode(&key));
        Ok(Self {
            key,
            secret,
            digits,
            period,
            algorithm,
            steam,
        })
    }
    pub fn parse(v: &Value) -> Result<Self> {
        let object = v
            .as_object()
            .ok_or_else(|| invalid("OTP config must be an object"))?;
        if object.keys().any(|name| {
            !["secret", "digits", "period", "algorithm", "steam"].contains(&name.as_str())
        }) {
            return Err(invalid("Unknown OTP configuration option"));
        }
        let secret = v
            .get("secret")
            .and_then(Value::as_str)
            .filter(|s| s.len() <= MAX_INPUT_BYTES)
            .ok_or_else(|| invalid("OTP secret must be a string of at most 8192 bytes"))?
            .trim();
        let steam = match v.get("steam") {
            None => false,
            Some(value) => value
                .as_bool()
                .ok_or_else(|| invalid("steam must be a boolean"))?,
        };
        let digits = match v.get("digits") {
            None => 6,
            Some(value) => value
                .as_u64()
                .filter(|n| (5..=10).contains(n))
                .ok_or_else(|| invalid("OTP length must be an integer"))?
                as u32,
        };
        let period = match v.get("period") {
            None => 30,
            Some(value) => value
                .as_u64()
                .filter(|n| (1..=86400).contains(n))
                .ok_or_else(|| invalid("OTP period must be an integer from 1 to 86400"))?,
        };
        let algorithm = match v.get("algorithm") {
            None => Algorithm::Sha1,
            Some(value) => Algorithm::parse(
                value
                    .as_str()
                    .ok_or_else(|| invalid("OTP algorithm must be a string"))?,
            )?,
        };
        if secret.contains("://")
            || secret
                .strip_prefix('?')
                .unwrap_or(secret)
                .split('&')
                .any(|item| item.starts_with("key="))
        {
            return Self::parse_uri(secret);
        }
        Self::new(base32(secret)?, digits, period, algorithm, steam)
    }
    fn parse_uri(text: &str) -> Result<Self> {
        if text.len() > MAX_INPUT_BYTES || text.contains('#') {
            return Err(invalid("OTP URI is invalid or too large"));
        }
        let (params, steam_label, is_uri) = if let Some((scheme, rest)) = text.split_once("://") {
            if !scheme.eq_ignore_ascii_case("otpauth") {
                return Err(invalid("OTP URI scheme must be otpauth"));
            }
            let (location, params) = rest
                .split_once('?')
                .ok_or_else(|| invalid("OTP URI has no parameters"))?;
            let (host, label) = location.split_once('/').unwrap_or((location, ""));
            if host.eq_ignore_ascii_case("hotp") {
                return Err(hotp());
            }
            if !host.eq_ignore_ascii_case("totp") {
                return Err(invalid("OTP URI host must be totp"));
            }
            let label = percent_decode(label)?;
            (params, label.starts_with("Steam:"), true)
        } else {
            (text.strip_prefix('?').unwrap_or(text), false, false)
        };
        let params = query(params)?;
        if params.contains_key("counter")
            || params
                .get("type")
                .is_some_and(|t| t.eq_ignore_ascii_case("hotp"))
        {
            return Err(hotp());
        }
        if params
            .get("type")
            .is_some_and(|t| !t.eq_ignore_ascii_case("totp"))
        {
            return Err(invalid("Unsupported OTP type"));
        }
        let get = |name: &str| params.get(name).map(|value| value.as_str());
        let secret = get(if is_uri { "secret" } else { "key" })
            .ok_or_else(|| invalid("OTP URI has no secret"))?;
        if get("encoding").is_some_and(|value| !value.eq_ignore_ascii_case("base32")) {
            return Err(invalid("OTP URI encoding must be Base32"));
        }
        let steam = match get("encoder") {
            None | Some("") => false,
            Some(value) if value.eq_ignore_ascii_case("steam") => true,
            Some(_) => return Err(invalid("Unsupported OTP encoder")),
        } || steam_label
            || get("issuer") == Some("Steam");
        let digits = get(if is_uri { "digits" } else { "size" })
            .map(|s| number(s, if steam { 5 } else { 6 }, 10))
            .transpose()?
            .unwrap_or(6) as u32;
        let period = get(if is_uri { "period" } else { "step" })
            .map(|s| number(s, 1, 86400))
            .transpose()?
            .unwrap_or(30);
        let algorithm = get(if is_uri { "algorithm" } else { "otpHashMode" })
            .map(Algorithm::parse)
            .transpose()?
            .unwrap_or(Algorithm::Sha1);
        Self::new(base32(secret)?, digits, period, algorithm, steam)
    }
    pub fn json(&self) -> Value {
        json!({"secret":self.secret.as_str(),"digits":self.digits,"period":self.period,"algorithm":self.algorithm.name(),"steam":self.steam})
    }
    // Check for a duplicate of this seed in an otherwise shareable field
    // without exporting the configured secret to the caller.
    pub(crate) fn contains_seed(&self, field: &str) -> bool {
        if field.len() < self.secret.len() {
            return false;
        }
        let normalized = Zeroizing::new(
            field
                .chars()
                .filter(|ch| !ch.is_ascii_whitespace() && *ch != '-')
                .map(|ch| ch.to_ascii_uppercase())
                .collect::<String>(),
        );
        normalized.contains(self.secret.as_str())
    }
    pub fn uri(&self, title: &str, username: &str) -> Zeroizing<String> {
        // KeePassium recognizes a magic Steam issuer/label without an encoder.
        // Avoid accidentally changing a normal TOTP into Steam mode.
        let title = if title.is_empty()
            || (!self.steam && (title == "Steam" || title.starts_with("Steam:")))
        {
            "RW Pass"
        } else {
            title
        };
        let username = if username.is_empty() {
            "account"
        } else {
            username
        };
        let encode = |text: &str| {
            let mut out = String::new();
            for byte in text.chars().take(128).collect::<String>().bytes() {
                if byte.is_ascii_alphanumeric() || b"-._~".contains(&byte) {
                    out.push(byte as char);
                } else {
                    use std::fmt::Write;
                    let _ = write!(out, "%{byte:02X}");
                }
            }
            out
        };
        let title = encode(title);
        let username = encode(username);
        Zeroizing::new(format!("otpauth://totp/{title}:{username}?secret={}&period={}&digits={}&algorithm={}&issuer={title}{}",
            self.secret.as_str(),self.period,self.digits,self.algorithm.name(),if self.steam {"&encoder=steam"}else{""}))
    }
    pub fn code(&self, now: u64) -> Result<Value> {
        let counter = (now / self.period).to_be_bytes();
        macro_rules! digest {
            ($hash:ty) => {{
                let mut mac = Hmac::<$hash>::new_from_slice(&self.key)
                    .map_err(|_| Error::new("crypto_failed", "OTP HMAC failed"))?;
                mac.update(&counter);
                Zeroizing::new(mac.finalize().into_bytes())
            }};
        }
        let digest = match self.algorithm {
            Algorithm::Sha1 => digest!(sha1::Sha1).to_vec(),
            Algorithm::Sha256 => digest!(sha2_otp::Sha256).to_vec(),
            Algorithm::Sha512 => digest!(sha2_otp::Sha512).to_vec(),
        };
        let digest = Zeroizing::new(digest);
        let offset = (digest[digest.len() - 1] & 15) as usize;
        let binary = u32::from_be_bytes(
            digest[offset..offset + 4]
                .try_into()
                .map_err(|_| Error::new("crypto_failed", "OTP truncation failed"))?,
        ) & 0x7fff_ffff;
        let code = Zeroizing::new(if self.steam {
            let alphabet = b"23456789BCDFGHJKMNPQRTVWXY";
            let mut binary = binary;
            let mut output = String::with_capacity(5);
            for _ in 0..5 {
                output.push(alphabet[(binary % alphabet.len() as u32) as usize] as char);
                binary /= alphabet.len() as u32;
            }
            output
        } else {
            format!(
                "{:0width$}",
                u64::from(binary) % 10u64.pow(self.digits),
                width = self.digits as usize
            )
        });
        let remaining = self.period - now % self.period;
        let valid_until = now
            .checked_add(remaining)
            .ok_or_else(|| Error::new("clock_error", "OTP timestamp is out of range"))?;
        Ok(
            json!({"code":code.as_str(),"period":self.period,"remaining":remaining,"valid_until":valid_until,"digits":self.digits,"steam":self.steam}),
        )
    }
}

pub fn now() -> Result<u64> {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|time| time.as_secs())
        .map_err(|_| Error::new("clock_error", "System clock is before the Unix epoch"))
}
pub fn preview(request: &Value) -> Result<Value> {
    let config = Config::parse(
        request
            .get("config")
            .ok_or_else(|| invalid("Missing OTP config"))?,
    )?;
    let mut result = config.code(now()?)?;
    result
        .as_object_mut()
        .unwrap()
        .insert("config".into(), config.json());
    Ok(result)
}
pub fn configured(entry: &EntryRef<'_>) -> bool {
    has_totp(entry) || HOTP_FIELDS.iter().any(|field| entry.get(field).is_some())
}
pub fn has_totp(entry: &EntryRef<'_>) -> bool {
    FIELDS.iter().any(|field| entry.get(field).is_some())
}
pub fn from_entry(entry: &EntryRef<'_>) -> Result<Option<Config>> {
    if !configured(entry) {
        return Ok(None);
    }
    if !has_totp(entry) {
        return Err(hotp());
    }
    let mut configs = Vec::new();
    if let Some(text) = entry.get("otp") {
        configs.push(Config::parse_uri(text.trim())?);
    }
    if entry.get("TOTP Seed").is_some() || entry.get("TOTP Settings").is_some() {
        let seed = entry
            .get("TOTP Seed")
            .ok_or_else(|| invalid("Legacy OTP seed is missing"))?;
        let settings = entry.get("TOTP Settings").unwrap_or("30;6").trim();
        let (period, digits, steam) = if settings.is_empty() {
            (30, 6, false)
        } else {
            let values: Vec<_> = settings.split(';').collect();
            if values.len() != 2 {
                return Err(invalid(
                    "Legacy OTP settings must be period;digits or period;S",
                ));
            }
            let steam = values[1] == "S";
            (
                number(values[0], 1, 86400)?,
                if steam {
                    5
                } else {
                    number(values[1], 6, 10)? as u32
                },
                steam,
            )
        };
        configs.push(Config::new(
            legacy_key(seed)?,
            digits,
            period,
            Algorithm::Sha1,
            steam,
        )?);
    }
    let mut time_key = None;
    for (field, encoding) in [
        ("TimeOtp-Secret", 0),
        ("TimeOtp-Secret-Hex", 1),
        ("TimeOtp-Secret-Base32", 2),
        ("TimeOtp-Secret-Base64", 3),
    ] {
        if let Some(text) = entry.get(field) {
            if text.len() > MAX_INPUT_BYTES {
                return Err(invalid("OTP secret is too large"));
            }
            let decoded =
                match encoding {
                    0 => key(text.as_bytes().to_vec())?,
                    1 => key(hex::decode(text.trim())
                        .map_err(|_| invalid("OTP hex secret is invalid"))?)?,
                    2 => base32(text)?,
                    _ => key(STANDARD
                        .decode(text.trim())
                        .or_else(|_| STANDARD_NO_PAD.decode(text.trim()))
                        .map_err(|_| invalid("OTP Base64 secret is invalid"))?)?,
                };
            if time_key.as_ref().is_some_and(|key| key != &decoded) {
                return Err(invalid("Entry contains conflicting OTP secrets"));
            }
            time_key = Some(decoded);
        }
    }
    if let Some(key) = time_key {
        let digits = entry
            .get("TimeOtp-Length")
            .map(|s| number(s, 6, 10))
            .transpose()?
            .unwrap_or(6) as u32;
        let period = entry
            .get("TimeOtp-Period")
            .map(|s| number(s, 1, 86400))
            .transpose()?
            .unwrap_or(30);
        let algorithm = entry
            .get("TimeOtp-Algorithm")
            .map(Algorithm::parse)
            .transpose()?
            .unwrap_or(Algorithm::Sha1);
        configs.push(Config::new(key, digits, period, algorithm, false)?);
    }
    let config = configs
        .pop()
        .ok_or_else(|| invalid("OTP secret is missing"))?;
    if configs.iter().any(|other| other != &config) {
        return Err(invalid("Entry contains conflicting OTP configurations"));
    }
    Ok(Some(config))
}
pub fn status(entry: &EntryRef<'_>) -> Value {
    match from_entry(entry) {
        Ok(Some(_)) => json!({"configured":true,"valid":true}),
        Ok(None) => json!({"configured":false,"valid":false}),
        Err(error) => json!({"configured":true,"valid":false,"error":error.message}),
    }
}

#[cfg(test)]
#[path = "otp_tests.rs"]
mod tests;
