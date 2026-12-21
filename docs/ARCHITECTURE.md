# RW Pass architecture and integration contract

`core/` is a Rust cdylib/staticlib/rlib. `app/` is Flutter. Native platform integrations live in the Flutter platform folders. No plaintext vault or credential export is written to disk. KDBX encryption, password generation, cache/sync decisions and SFTP run in Rust.

## C ABI

`char *rw_call(const char *request_json)` and `void rw_free(char *response)`; output is UTF-8 JSON `{"ok":true,"data":...}` or `{"ok":false,"error":"message","code":"stable_code"}`. Catch panics at boundary. One process-wide unlocked vault. Dart uses a persistent isolate for local calls and a separate isolate for SFTP. The core releases the vault mutex during network I/O so browser lookups can continue. library: librw_pass_core.so / librw_pass_core.dylib / rw_pass_core.dll; iOS statically linked process symbols.

Requests have `op` plus parameters:
- `create`: path,password,name -> vault
- `open`: path,password -> vault
- `lock`: no args -> null
- `status`: -> {unlocked:bool,path?:string}
- `list`: -> vault {name,path,groups:[{id,name,parent_id?}],entries:[entry]}
- `save`: -> vault, or `{session_id}` with `for_sync:true`
- `save_as`: path -> vault (new file only; switches the active path)
- `upsert_entry`: entry:{id?:string,group_id?:string,title,username,password,url,notes} -> vault
- `delete_entry`: id -> vault
- `create_group`: name,parent_id? -> vault
- `generate`: legacy length/uppercase/lowercase/digits/symbols, or password character-group rules, or passphrase word count/separator/case -> {password,entropy_bits,quality,characters}; available while locked. See CORE.md for the full request contract.
- `sftp_probe`: config -> {fingerprint:string}; probe ONLY, never trust implicitly
- `sync`: config,cache_path,session_id? -> {state:string,...}; conflict fails without losing either copy
- `sftp_download`: config,cache_path -> {state:string,...}; must not overwrite local changes

SFTP config {host,port:22,username,password?,private_key_path?,private_key_passphrase?,remote_path,host_key_sha256}. Host fingerprint must be explicitly accepted in UI and pinned; reject changed keys. Sync keeps encrypted KDBX cache and base remote hash metadata, performs hash-based conflict detection and atomic replacements. No plaintext secrets in metadata. Entries above are minimum fields; preserve all additional fields/history/attachments from opened KDBX files.

## Native Flutter channel `wang.ruiz.rw_pass/platform`

- `biometricStatus` -> {available:bool,label:string,weak:bool,prepareUnlockSecret?:bool}
- Linux `prepareUnlockSecret` args {vaultId:string,allowWeak:bool} -> opaque one-use authorization after a fingerprint scan; no secret is stored. Bound to the vault, expires after 120 seconds.
- Linux `discardUnlockPreparation` args {authorization:string} -> bool; revokes only this confirmation.
- `storeUnlockSecret` args {vaultId:string,secret:string,allowWeak:bool,authorization?:string} -> bool
- `hasUnlockSecret` args {vaultId:string} -> bool; noninteractive metadata-only presence check, never loads a secret or starts authentication
- `readUnlockSecret` args {vaultId:string,allowWeak:bool} -> string or null; authentication on EVERY secret retrieval. Missing records return null or `unlock_key_missing`; cancellation and verification failures are errors, never interpreted as missing records.
- `deleteUnlockSecret` args {vaultId:string} -> bool
- `cancelBiometricOperation` -> bool on Linux; cancels pending preparation/storage/retrieval and revokes outstanding preparations without retrieving a secret. Unsupported platforms may return not-implemented.
- `configureAutofill` -> bool (opens platform settings if appropriate)
- `autofillStatus` -> {available:bool,enabled:bool}
- `publishAutofill` args {entries:[{id,title,username,password,url}]} -> bool; only OS-protected encrypted storage, no plaintext file. Native provider enforces user authentication.
- `clearAutofill` -> bool

Missing native features must fail gracefully. Linux convenience fingerprint uses fprintd plus Secret Service, opt-in, visibly marked weaker than hardware-gated Apple keychain access. Never silently fall back to unprotected storage.

## Ownership

Core agent owns core/ and docs/CORE.md. Flutter agent owns app/lib/, app/test/, app/pubspec.yaml. Native agent owns app/{linux,macos,ios,android,windows}/ and scripts/build* plus docs/NATIVE.md, and Apple remote builds. Lead owns browser/, root docs, integration/QA. Coordinate before changing another owner's files.

## Desktop browser transport

Linux/macOS use a mode-0700 per-user Unix socket. Windows uses loopback TCP with a random 256-bit per-session token in a current-user-only ACL directory. Every request additionally requires visible app approval and exact URL-origin matching. Lock invalidates queued requests, removes the transport endpoint/descriptor, and disconnects clients. Native host registration is per-user and extension-ID restricted.
