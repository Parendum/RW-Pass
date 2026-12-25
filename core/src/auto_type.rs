//! Only the desktop UI receives these values. The MCP transport never sees a plan.
use crate::{
    error::{Error, Result},
    mcp::{field, Policy},
    otp,
    vault::{required, uuid, Vault},
};
use keepass::db::{EntryId, EntryRef};
use serde_json::{json, Value};

const LOGIN: &str = "{USERNAME}{TAB}{PASSWORD}";

fn unavailable() -> Error {
    Error::new(
        "auto_type_unavailable",
        "Auto-Type is unavailable for this entry",
    )
}

// A bounded grammar, not a keyboard macro language. Never interpret the
// contents of a username or password as a sequence.
fn parse(sequence: &str) -> Result<Vec<&str>> {
    if sequence.len() > 96 {
        return Err(unavailable());
    }
    let mut rest = sequence;
    let mut tokens = Vec::new();
    let mut tabs = 0;
    while !rest.is_empty() {
        let (token, tail) = rest
            .strip_prefix('{')
            .and_then(|r| r.split_once('}'))
            .ok_or_else(unavailable)?;
        match token {
            "TAB" if !tokens.is_empty() && tabs < 3 => tabs += 1,
            "USERNAME" | "PASSWORD" | "TOTP"
                if (tokens.is_empty() || tabs > 0) && !tokens.contains(&token) =>
            {
                tabs = 0
            }
            _ => return Err(unavailable()),
        }
        tokens.push(token);
        rest = tail;
    }
    if tabs != 0 || tokens.is_empty() {
        return Err(unavailable());
    }
    Ok(tokens)
}

pub(crate) fn validate_edit(sequence: &str) -> Result<()> {
    if !sequence.is_empty() && sequence != "off" {
        parse(sequence)?;
    }
    Ok(())
}

// Preserve unsupported imported sequences, including window associations.
// Never expose arbitrary literal text from an imported macro to an agent.
pub(crate) fn editor_value(e: &EntryRef<'_>) -> String {
    let Some(a) = &e.autotype else {
        return String::new();
    };
    if !a.enabled {
        return "off".into();
    }
    let seq = a
        .default_sequence
        .as_deref()
        .unwrap_or("")
        .to_ascii_uppercase();
    if seq.is_empty() || parse(&seq).is_ok() {
        seq
    } else {
        "imported".into()
    }
}

fn sequence(v: &Vault, e: &EntryRef<'_>, pattern: &str) -> Result<String> {
    let mut sequence = e
        .autotype
        .as_ref()
        .and_then(|a| a.default_sequence.clone())
        .filter(|s| !s.is_empty());
    let mut enabled = None;
    let mut current = Some(e.parent().id());
    // Resolve group defaults from nearest to farthest.
    while let Some(id) = current {
        let group = v.db.group(id).ok_or_else(unavailable)?;
        enabled = enabled.or(group.enable_autotype);
        if sequence.is_none() {
            sequence = group
                .default_autotype_sequence
                .clone()
                .filter(|s| !s.is_empty());
        }
        current = group.parent().map(|g| g.id());
    }
    if enabled == Some(false) || e.autotype.as_ref().is_some_and(|a| !a.enabled) {
        return Err(unavailable());
    }
    Ok(match pattern {
        // KeePassXC often ends a sequence with Enter. Never submit the form.
        "entry" => {
            let saved = sequence.as_deref().unwrap_or(LOGIN).to_ascii_uppercase();
            saved.strip_suffix("{ENTER}").unwrap_or(&saved).to_owned()
        }
        "login" => LOGIN.into(),
        "username" => "{USERNAME}".into(),
        "password" => "{PASSWORD}".into(),
        "totp" => "{TOTP}".into(),
        _ => return Err(unavailable()),
    })
}

pub(crate) fn prepare(v: &Vault, r: &Value) -> Result<Value> {
    let args = &r["arguments"];
    if r["session_id"] != v.session_id.to_string()
        || args
            .as_object()
            .is_none_or(|a| a.keys().any(|k| k != "id" && k != "pattern"))
    {
        return Err(unavailable());
    }
    let pattern = match args.get("pattern") {
        None => "entry",
        Some(x) => x.as_str().ok_or_else(unavailable)?,
    };
    let id = EntryId::from_uuid(uuid(required(args, "id")?)?);
    let e =
        v.db.entry(id)
            .filter(|e| Policy::new(v).entry(e).allowed)
            .ok_or_else(unavailable)?;
    let config = otp::from_entry(&e).ok().flatten();
    let destination = field(e.get_url(), config.as_ref());
    let url = url::Url::parse(destination).map_err(|_| unavailable())?;
    if url.scheme() != "https"
        || url.host().is_none()
        || !url.username().is_empty()
        || url.password().is_some()
    {
        return Err(unavailable());
    }
    let sequence = sequence(v, &e, pattern)?;
    let mut steps = Vec::new();
    for token in parse(&sequence)? {
        let mut step = json!({"kind":token});
        match token {
            "TAB" => (),
            "TOTP" => {
                let otp = v.otp_code(args).map_err(|_| unavailable())?;
                if otp["remaining"].as_u64().unwrap_or(0) < 5 {
                    return Err(Error::new("auto_type_expiring", "Wait for a fresh code"));
                }
                step["value"] = otp["code"].clone();
                step["expires"] = otp["valid_until"].clone();
            }
            "USERNAME" | "PASSWORD" => {
                let raw = if token == "USERNAME" {
                    e.get_username()
                } else {
                    e.get_password()
                };
                let text = raw.ok_or_else(unavailable)?;
                if text.is_empty()
                    || text.encode_utf16().count() > 512
                    || text
                        .chars()
                        .any(|c| c.is_control() || matches!(c, '\u{2028}' | '\u{2029}'))
                    || text != field(raw, config.as_ref())
                {
                    return Err(unavailable());
                }
                step["value"] = json!(text);
            }
            _ => return Err(unavailable()),
        }
        steps.push(step);
    }
    Ok(json!({"origin": url.origin().ascii_serialization(), "steps":steps}))
}
