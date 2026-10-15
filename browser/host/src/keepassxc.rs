//! KeePassXC-Browser transport only. Vault access and consent belong to the app.
use base64::{engine::general_purpose::STANDARD, Engine};
use crypto_box::{
    aead::{Aead, OsRng},
    PublicKey, SalsaBox, SecretKey,
};
use serde_json::{json, Value};
use std::{
    collections::{HashMap, HashSet},
    io,
    ops::{Deref, DerefMut},
};
use zeroize::{Zeroize, Zeroizing};

// Compatibility level: do not advertise unsupported passkeys/generator features.
const VERSION: &str = "2.6.6";
const MAX_CLIENTS: usize = 16;
const MAX_NONCES: usize = 8192;
const ACTIONS: &[&str] = &[
    "get-databasehash",
    "associate",
    "test-associate",
    "get-logins",
    "set-login",
    "get-totp",
    "get-database-groups",
    "create-new-group",
];

/// JSON contains passwords on set-login and on successful credential responses.
struct Sensitive(Value);
impl Deref for Sensitive {
    type Target = Value;
    fn deref(&self) -> &Value {
        &self.0
    }
}
impl DerefMut for Sensitive {
    fn deref_mut(&mut self) -> &mut Value {
        &mut self.0
    }
}
impl Drop for Sensitive {
    fn drop(&mut self) {
        wipe(&mut self.0);
    }
}
pub(super) fn wipe(value: &mut Value) {
    match value {
        Value::String(text) => text.zeroize(),
        Value::Array(values) => {
            for value in values {
                wipe(value)
            }
        }
        Value::Object(values) => {
            for (mut key, mut value) in std::mem::take(values) {
                key.zeroize();
                wipe(&mut value)
            }
        }
        _ => {}
    }
    *value = Value::Null;
}

struct Client {
    public: [u8; 32],
    cipher: SalsaBox,
    nonces: HashSet<[u8; 24]>,
    association: Option<Value>,
    association_hash: Option<String>,
}
#[derive(Default)]
pub struct Protocol {
    clients: HashMap<String, Client>,
    database_known: bool,
    database_hash: Option<String>,
    notification: Option<Value>,
}
fn decode<const N: usize>(value: &Value) -> Option<[u8; N]> {
    let text = value.as_str()?;
    // Canonical padded Base64 avoids aliases in nonce and client identity state.
    if text.len() != N.div_ceil(3) * 4 {
        return None;
    }
    let bytes = STANDARD.decode(text).ok()?;
    if STANDARD.encode(&bytes) != text {
        return None;
    }
    bytes.try_into().ok()
}
fn increment(mut nonce: [u8; 24]) -> Option<[u8; 24]> {
    for byte in &mut nonce {
        let (value, carry) = byte.overflowing_add(1);
        *byte = value;
        if !carry {
            return Some(nonce);
        }
    }
    None // Refuse wrap rather than reusing the zero nonce.
}
fn error(request: &Value, code: &str) -> Value {
    let message = match code {
        "1" => "Open and unlock RW Pass, and enable KeePassXC-Browser integration.",
        "3" => "A valid client key exchange is required.",
        "4" => "The encrypted browser request is invalid or has already been used.",
        "6" => "Action cancelled or denied.",
        "8" => "The browser association is not valid for this vault.",
        "10" => "Renew the browser encryption session.",
        "12" => "This browser action is not supported by RW Pass.",
        _ => "Open RW Pass and enable the selected browser integration, then try again.",
    };
    let mut result =
        json!({"action":request["action"].as_str().unwrap_or(""),"errorCode":code,"error":message});
    if let Some(id) = request["requestID"].as_str().filter(|s| s.len() <= 64) {
        result["requestID"] = id.into();
    }
    result
}
/// A reader-side rejection contains no decrypted data or session state.
pub(super) fn busy_response(request: &Value) -> Value {
    if !request["action"]
        .as_str()
        .is_some_and(|value| value.len() <= 64)
    {
        return error(&json!({"action":""}), "12");
    }
    let Some(nonce) = decode::<24>(&request["nonce"]).and_then(increment) else {
        return error(request, "4");
    };
    let mut response = error(request, "6");
    // The official client correlates this plaintext rejection by nonce rather
    // than selecting an older, still-pending request with the same action.
    response["nonce"] = STANDARD.encode(nonce).into();
    response
}
impl Protocol {
    /// Only idle polling uses this path, with a separate short IPC deadline.
    pub fn poll(
        &mut self,
        mut forward: impl FnMut(&[u8]) -> io::Result<Zeroizing<Vec<u8>>>,
    ) -> Option<Value> {
        if self.clients.is_empty() {
            return None;
        }
        let request =
            br#"{"op":"keepassxc","request":{"action":"get-databasehash"},"association":null}"#;
        let hash = match forward(request) {
            Ok(bytes) => {
                let response = Sensitive(serde_json::from_slice(&bytes).ok()?);
                let code = response["code"]
                    .as_str()
                    .or_else(|| response["errorCode"].as_str())
                    .or_else(|| response["data"]["errorCode"].as_str());
                if code == Some("browser_busy") || response["error"] == "browser_busy" {
                    return None;
                }
                if response["ok"] == true
                    && response["data"]["success"] != "false"
                    && response["data"]["success"] != false
                {
                    Some(
                        response["data"]["hash"]
                            .as_str()
                            .filter(|s| !s.is_empty() && s.len() <= 256)?
                            .to_owned(),
                    )
                } else if matches!(
                    code,
                    Some("1" | "browser_disabled" | "vault_locked" | "locked")
                ) || response["errorCode"] == 1
                    || response["data"]["errorCode"] == 1
                {
                    None
                } else {
                    return None;
                }
            }
            Err(error)
                if matches!(
                    error.kind(),
                    io::ErrorKind::NotFound
                        | io::ErrorKind::ConnectionRefused
                        | io::ErrorKind::UnexpectedEof
                ) =>
            {
                None
            }
            Err(_) => return None, // Busy, timeout and transient failures are unknown.
        };
        let changed = self.database_known && self.database_hash != hash;
        let initial = !self.database_known;
        self.database_known = true;
        self.database_hash = hash;
        if !changed && !initial {
            return None;
        }
        if changed {
            for client in self.clients.values_mut() {
                if self.database_hash.is_none() || client.association_hash != self.database_hash {
                    client.association = None;
                    client.association_hash = None;
                }
            }
        }
        Some(
            json!({"action":if self.database_hash.is_some(){"database-unlocked"}else{"database-locked"}}),
        )
    }
    /// Deliver state transitions after their corresponding request response.
    pub fn take_notification(&mut self) -> Option<Value> {
        let event = self.notification.take()?;
        for client in self.clients.values_mut() {
            if self.database_hash.is_none() || client.association_hash != self.database_hash {
                client.association = None;
                client.association_hash = None;
            }
        }
        Some(event)
    }
    pub fn handle(
        &mut self,
        request: &Value,
        mut forward: impl FnMut(&[u8]) -> io::Result<Zeroizing<Vec<u8>>>,
    ) -> Value {
        let Some(action) = request["action"].as_str().filter(|s| s.len() <= 64) else {
            return error(request, "12");
        };
        let Some(client_id) = decode::<24>(&request["clientID"]).map(|v| STANDARD.encode(v)) else {
            return error(request, "3");
        };
        let Some(nonce) = decode::<24>(&request["nonce"]) else {
            return error(request, "4");
        };
        let Some(response_nonce) = increment(nonce) else {
            return error(request, "4");
        };
        if action == "change-public-keys" {
            let Some(public) = decode::<32>(&request["publicKey"]) else {
                return error(request, "3");
            };
            if !self.clients.contains_key(&client_id) && self.clients.len() >= MAX_CLIENTS {
                return error(request, "10");
            }
            let secret = SecretKey::generate(&mut OsRng);
            let private_bytes = Zeroizing::new(secret.to_bytes());
            let shared = Zeroizing::new(x25519_dalek::x25519(*private_bytes, public));
            if shared.iter().fold(0u8, |value, byte| value | byte) == 0 {
                return error(request, "3");
            }
            let reply = json!({"action":action,"version":VERSION,"success":"true","nonce":STANDARD.encode(response_nonce),"publicKey":STANDARD.encode(secret.public_key().as_bytes())});
            let cipher = SalsaBox::new(&PublicKey::from(public), &secret);
            self.clients.insert(
                client_id,
                Client {
                    public,
                    cipher,
                    nonces: HashSet::from([nonce, response_nonce]),
                    association: None,
                    association_hash: None,
                },
            );
            return reply;
        }
        if !ACTIONS.contains(&action) {
            return error(request, "12");
        }
        let Some(client) = self.clients.get_mut(&client_id) else {
            return error(request, "3");
        };
        if client.nonces.len() + 2 > MAX_NONCES {
            return error(request, "10");
        }
        if client.nonces.contains(&nonce) || client.nonces.contains(&response_nonce) {
            return error(request, "4");
        }
        let Some(encoded) = request["message"]
            .as_str()
            .filter(|s| s.len() <= super::MAX_MESSAGE)
        else {
            return error(request, "4");
        };
        let Ok(ciphertext) = STANDARD.decode(encoded) else {
            return error(request, "4");
        };
        let Ok(plaintext) = client.cipher.decrypt((&nonce).into(), ciphertext.as_ref()) else {
            return error(request, "4");
        };
        let plaintext = Zeroizing::new(plaintext);
        let Ok(payload) = serde_json::from_slice::<Value>(&plaintext) else {
            return error(request, "4");
        };
        let mut payload = Sensitive(payload);
        if !payload.is_object() || payload["action"] != action {
            return error(request, "4");
        }
        // Reserve BOTH directions. NaCl box uses one shared key for both peers.
        client.nonces.insert(nonce);
        client.nonces.insert(response_nonce);
        let proposed = if action == "associate" {
            if decode::<32>(&payload["key"]) != Some(client.public) {
                return error(request, "8");
            }
            let id_key = if payload["idKey"].is_null() {
                payload["key"].clone()
            } else {
                payload["idKey"].clone()
            };
            if decode::<32>(&id_key).is_none() {
                return error(request, "8");
            }
            Some(json!({"key":id_key}))
        } else if action == "test-associate" {
            client.association = None;
            client.association_hash = None;
            let Some(id) = payload["id"]
                .as_str()
                .filter(|s| !s.is_empty() && s.len() <= 256)
            else {
                return error(request, "8");
            };
            if decode::<32>(&payload["key"]).is_none() {
                return error(request, "8");
            }
            Some(json!({"id":id,"key":payload["key"]}))
        } else {
            None
        };
        if !matches!(action, "get-databasehash" | "associate" | "test-associate")
            && client.association.is_none()
        {
            return error(request, "8");
        }
        let mut envelope = serde_json::Map::new();
        envelope.insert("op".into(), "keepassxc".into());
        // The official client puts user-requested unlock on the outer frame.
        // Forward it only after validating the encrypted status request; idle
        // polling and unauthenticated/malformed frames cannot activate the app.
        if action == "get-databasehash"
            && (request["triggerUnlock"] == "true" || request["triggerUnlock"] == true)
        {
            envelope.insert("requestUnlock".into(), true.into());
        }
        envelope.insert(
            "association".into(),
            client.association.clone().unwrap_or(Value::Null),
        );
        envelope.insert("request".into(), payload.0.take());
        let envelope = Sensitive(Value::Object(envelope));
        let Ok(serialized) = serde_json::to_vec(&envelope.0) else {
            return error(request, "4");
        };
        let serialized = Zeroizing::new(serialized);
        let response = match forward(&serialized) {
            Ok(response) => response,
            Err(failure) => {
                return error(
                    request,
                    match failure.kind() {
                        io::ErrorKind::NotFound
                        | io::ErrorKind::ConnectionRefused
                        | io::ErrorKind::UnexpectedEof
                        | io::ErrorKind::ConnectionReset
                        | io::ErrorKind::BrokenPipe
                        | io::ErrorKind::NotConnected => "1",
                        _ => "5",
                    },
                )
            }
        };
        let Ok(response) = serde_json::from_slice::<Value>(&response) else {
            return error(request, "5");
        };
        let mut response = Sensitive(response);
        if response["ok"] != true
            || response["data"]["success"] == "false"
            || response["data"]["success"] == false
        {
            let code = response["errorCode"]
                .as_str()
                .or_else(|| response["data"]["errorCode"].as_str())
                .map(str::to_owned)
                .or_else(|| response["errorCode"].as_u64().map(|n| n.to_string()))
                .or_else(|| {
                    response["data"]["errorCode"]
                        .as_u64()
                        .map(|n| n.to_string())
                })
                .unwrap_or_else(|| "5".into());
            if matches!(code.as_str(), "8" | "10") {
                client.association = None;
                client.association_hash = None;
            }
            let code = match code.as_str() {
                "vault_locked" | "locked" | "browser_disabled" => "1",
                "browser_busy" | "request_cancelled" | "request_expired" => "6",
                value if value.parse::<u8>().is_ok() => value,
                _ => "5",
            };
            if code == "1" {
                if self.database_known && self.database_hash.is_some() {
                    self.notification = Some(json!({"action":"database-locked"}));
                }
                self.database_known = true;
                self.database_hash = None;
                client.association = None;
                client.association_hash = None;
            }
            return error(request, code);
        }
        let mut data = Sensitive(response["data"].take());
        if !data.is_object() {
            return error(request, "5");
        }
        if let Some(hash) = data["hash"]
            .as_str()
            .filter(|s| !s.is_empty() && s.len() <= 256)
        {
            let hash = Some(hash.to_owned());
            if self.database_known && self.database_hash != hash {
                self.notification = Some(json!({"action":"database-unlocked"}));
            }
            self.database_known = true;
            self.database_hash = hash;
        }
        if let Some(mut association) = proposed {
            let Some(id) = data["id"]
                .as_str()
                .filter(|s| !s.is_empty() && s.len() <= 256)
            else {
                return error(request, "8");
            };
            if action == "test-associate" && association["id"] != id {
                return error(request, "8");
            }
            association["id"] = id.into();
            // Only successful app approval/validation grants a session association.
            client.association = Some(association);
            client.association_hash = data["hash"]
                .as_str()
                .filter(|s| !s.is_empty() && s.len() <= 256)
                .map(str::to_owned);
        }
        data["success"] = "true".into();
        data["version"] = VERSION.into();
        data["nonce"] = STANDARD.encode(response_nonce).into();
        let Ok(plaintext) = serde_json::to_vec(&data.0) else {
            return error(request, "7");
        };
        let plaintext = Zeroizing::new(plaintext);
        let Ok(encrypted) = client
            .cipher
            .encrypt((&response_nonce).into(), plaintext.as_ref())
        else {
            return error(request, "7");
        };
        let mut reply = json!({"action":action,"nonce":STANDARD.encode(response_nonce),"message":STANDARD.encode(encrypted)});
        if let Some(id) = request["requestID"].as_str().filter(|s| s.len() <= 64) {
            reply["requestID"] = id.into();
        }
        if serde_json::to_vec(&reply).map_or(true, |value| value.len() > super::MAX_MESSAGE) {
            return error(request, "7");
        }
        reply
    }
}

#[cfg(test)]
#[path = "keepassxc_tests.rs"]
mod tests;
