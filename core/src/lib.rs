//! RW Pass core. The only exported ABI is synchronous JSON request/response.
mod auto_type;
mod browser;
mod browser_connections;
mod error;
mod mcp;
mod otp;
mod password;
mod schema;
mod ssh_identity;
mod storage;
mod sync;
mod vault;
use error::{Error, Result};
use serde_json::{json, Value};
use std::{
    ffi::{c_char, CStr, CString},
    panic::{catch_unwind, AssertUnwindSafe},
    sync::{Mutex, MutexGuard},
};
use vault::{required, Vault};
use zeroize::Zeroize;
static STATE: Mutex<Option<Vault>> = Mutex::new(None);

fn lock_state(state: &Mutex<Option<Vault>>) -> Result<MutexGuard<'_, Option<Vault>>> {
    state.lock().map_err(|_| {
        Error::new(
            "internal_error",
            "Vault state unavailable after an internal error; restart RW Pass",
        )
    })
}

fn clean_replace(slot: &mut Option<Vault>, request: &Value) -> Result<()> {
    if slot.as_ref().is_some_and(|v| v.dirty)
        && !request
            .get("discard")
            .and_then(Value::as_bool)
            .unwrap_or(false)
    {
        return Err(Error::new(
            "dirty_vault",
            "Save your changes before closing the vault, or confirm discard",
        ));
    }
    Ok(())
}
fn dispatch(request: &Value) -> Result<Value> {
    let op = required(request, "op")?;
    if op == "generate" {
        return password::generate(request);
    }
    if op == "otp_preview" {
        return otp::preview(request);
    }
    if op == "sftp_probe" {
        return sync::probe(request);
    }
    if op == "sftp_key_ensure" {
        return ssh_identity::ensure(request);
    }
    if op == "sync" {
        return sync::synchronize(request, &STATE);
    }
    if op == "sftp_download" {
        return sync::download(request, &STATE);
    }
    let mut state = lock_state(&STATE)?;
    if op == "browser_cancel" {
        if let Some(vault) = state.as_mut() {
            vault.browser.pending.clear();
        }
        return Ok(json!({"cancelled":true}));
    }
    if op == "browser_request" || op == "browser_complete" {
        return Ok(match state.as_mut() {
            Some(vault) if op == "browser_request" => browser::request(vault, request),
            Some(vault) => browser::complete(vault, request),
            None => browser::locked(request),
        });
    }
    match op {
        "status" => {
            return Ok(match state.as_ref() {
                Some(v) => json!({"unlocked":true,"path":v.path,"dirty":v.dirty}),
                None => json!({"unlocked":false}),
            })
        }
        "lock" => {
            clean_replace(&mut state, request)?;
            *state = None;
            return Ok(Value::Null);
        }
        "open" | "create" => {
            clean_replace(&mut state, request)?;
            let v = if op == "open" {
                Vault::open(request)?
            } else {
                Vault::create(request)?
            };
            let result = v.snapshot();
            *state = Some(v);
            return Ok(result);
        }
        _ => (),
    }
    let v = state
        .as_mut()
        .ok_or_else(|| Error::new("locked", "Unlock a vault first"))?;
    if matches!(
        op,
        "save"
            | "save_as"
            | "upsert_entry"
            | "delete_entry"
            | "move_entries"
            | "create_group"
            | "update_group"
            | "delete_group"
            | "move_group"
            | "sort_groups"
            | "otp_set"
            | "otp_remove"
    ) {
        v.browser.pending.clear();
    }
    match op {
        "list" => (),
        "mcp_access" => {
            mcp::set_access(v, request)?;
        }
        "mcp_auto_type" => return auto_type::prepare(v, request),
        "mcp_call" => return mcp::call(v, request),
        "browser_connections" => return Ok(browser_connections::list(v)),
        "browser_connection_remove" => browser_connections::remove(v, required(request, "id")?)?,
        "entry_strength" => return v.entry_strength(request),
        "save" => {
            v.save()?;
            // Bind the queued sync to this unlock without copying credentials
            // to Dart just to prepare a transfer.
            if request["for_sync"] == true {
                return Ok(json!({"session_id":v.session_id.to_string()}));
            }
        }
        "save_as" => v.save_as(std::path::Path::new(required(request, "path")?))?,
        "upsert_entry" => {
            v.upsert(
                request
                    .get("entry")
                    .ok_or_else(|| Error::new("invalid_request", "Missing entry"))?,
            )?;
        }
        "delete_entry" => v.delete_entry(required(request, "id")?)?,
        "move_entries" => v.move_entries(request)?,
        "create_group" => v.create_group(request)?,
        "update_group" => v.update_group(request)?,
        "delete_group" => v.delete_group(request)?,
        "move_group" => v.move_group(request)?,
        "sort_groups" => v.sort_groups(request)?,
        "otp_get" => return v.otp_get(request),
        "otp_code" => return v.otp_code(request),
        "otp_set" => v.otp_set(request)?,
        "otp_remove" => v.otp_remove(request)?,
        _ => return Err(Error::new("unknown_operation", "Unknown operation")),
    }
    Ok(v.snapshot())
}
fn wipe(value: &mut Value) {
    match value {
        Value::String(s) => s.zeroize(),
        Value::Array(v) => v.iter_mut().for_each(wipe),
        Value::Object(v) => v.values_mut().for_each(wipe),
        _ => (),
    }
}
struct SensitiveJson(Value);
impl Drop for SensitiveJson {
    fn drop(&mut self) {
        wipe(&mut self.0);
    }
}

/// Dispatch a JSON request. Also useful for the native messaging host and tests.
/// Returned JSON contains secrets for unlocked operations; avoid logging it.
pub fn call(request: &str) -> String {
    let result = catch_unwind(AssertUnwindSafe(|| {
        let value = SensitiveJson(
            serde_json::from_str(request)
                .map_err(|_| Error::new("invalid_json", "Invalid JSON request"))?,
        );
        dispatch(&value.0)
    }));
    let mut response = match result {
        Ok(Ok(data)) => json!({"ok":true,"data":data}),
        Ok(Err(e)) => e.json(),
        Err(_) => Error::new(
            "internal_error",
            "An internal error occurred; restart RW Pass",
        )
        .json(),
    };
    let out = serde_json::to_string(&response).unwrap_or_else(|_| {
        "{\"ok\":false,\"code\":\"internal_error\",\"error\":\"JSON response failed\"}".into()
    });
    wipe(&mut response);
    out
}
/// # Safety
/// `request_json` must be a readable NUL-terminated UTF-8 string for the call.
#[no_mangle]
pub unsafe extern "C" fn rw_call(request_json: *const c_char) -> *mut c_char {
    let outcome = catch_unwind(AssertUnwindSafe(|| {
        if request_json.is_null() {
            return Error::new("invalid_request", "Null request pointer")
                .json()
                .to_string();
        }
        let input = unsafe { CStr::from_ptr(request_json) };
        if input.to_bytes().len() > 16 * 1024 * 1024 {
            return Error::new("too_large", "JSON request exceeds 16 MiB")
                .json()
                .to_string();
        }
        match input.to_str() {
            Ok(s) => call(s),
            Err(_) => Error::new("invalid_utf8", "Request must be UTF-8")
                .json()
                .to_string(),
        }
    }));
    let response = outcome.unwrap_or_else(|_| {
        "{\"ok\":false,\"code\":\"internal_error\",\"error\":\"Internal error\"}".into()
    });
    CString::new(response)
        .expect("JSON escapes embedded NUL")
        .into_raw()
}
/// # Safety
/// `response` must be null or a pointer returned by rw_call, freed exactly once.
#[no_mangle]
pub unsafe extern "C" fn rw_free(response: *mut c_char) {
    if !response.is_null() {
        let s = unsafe { CString::from_raw(response) };
        let mut bytes = s.into_bytes_with_nul();
        bytes.zeroize();
    }
}
