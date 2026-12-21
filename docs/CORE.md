# RW Pass Rust core

The core provides real KeePass database operations and SFTP synchronization through a synchronous C ABI. Flutter uses separate workers for local operations and SFTP. A mutex protects the single unlocked vault in the process. It never writes decrypted XML, JSON credential exports or plaintext database backups.

## Build and verify

Rust 1.89+ is declared; the checked-in dependency lock was built and tested with Rust 1.92 on Linux. Use `--locked` for reproducibility. Russh uses the `ring` cryptographic backend, avoiding a system libssh2/OpenSSL dependency; ring still compiles platform-specific C/assembly through its own build script.

```sh
cargo test --manifest-path core/Cargo.toml --locked
cargo clippy --manifest-path core/Cargo.toml --locked --all-targets -- -D warnings
cargo build --manifest-path core/Cargo.toml --release --locked
```

The build emits `librw_pass_core.so`, `.dylib` or `rw_pass_core.dll`, plus a static library for iOS. The header is `core/include/rw_pass_core.h`. No `panic=abort`: panic unwinding is necessary for the ABI catch boundary. Foreign code must provide a valid NUL-terminated input pointer and free each response exactly once. `rw_free(NULL)` is safe; arbitrary/double-freed pointers are not.

## API and persistence

Input: UTF-8 JSON with `op`. Output: `{"ok":true,"data":...}` or `{"ok":false,"code":"stable_code","error":"message"}`. All domain errors use this envelope; callers must not log request/response bodies because unlocked vault responses contain credentials.

| Operation | Parameters | Result and behavior |
|---|---|---|
| `create` | `path`, `password` and/or `key_file_path`, optional `name` | Creates a new encrypted file without overwriting; returns vault |
| `open` | `path`, `password` and/or `key_file_path` | Opens KDBX 3.1/4.0/4.1; returns vault |
| `list` | — | Returns active vault |
| `entry_strength` | `id` | Lazily estimates one existing password; unlocked vault required; no mutation or password in result |
| `browser_request` | `request`, `association:{id,key}` or null | Official browser protocol subset; returns `{response}` or safe `{approval}` metadata |
| `browser_complete` | `token`, `approved`, optional `entry_ids`, `name`, `title`, `group_id` | Consumes one approval, then returns `{response}`; authorized writes save before acknowledgement |
| `browser_cancel` | — | Invalidates all pending browser approvals; also usable while locked |
| `status` | — | `{unlocked,path?,dirty?}` |
| `lock` | optional `discard:true` | Clears active vault; rejects unsaved edits by default |
| `save` | optional `for_sync:true` | Atomically saves the active vault after on-disk hash verification. Returns only `{session_id}` when preparing a sync. |
| `save_as` | `path` | Saves encrypted active state to a **new** file, never overwrites; switches active path and clears dirty state |
| `upsert_entry` | `entry:{id?,group_id?,title?,username?,password?,url?,notes?}` | Creates or edits in memory; omitted fields retain existing values |
| `delete_entry` | `id` | Deletes in memory and records KeePass deletion tombstone |
| `move_entries` | `ids:[UUID strings]`, `group_id` | Validates the complete batch, then appends moved entries to the destination in payload order; same-group entries are unchanged |
| `create_group` | `name`, optional `parent_id` | Creates in memory; missing parent uses root |
| `update_group` | `id`, `name` | Renames in memory |
| `delete_group` | `id` | Recursively deletes in memory with tombstones; refuses root |
| `move_group` | `id`, `parent_id`, optional `index` | Moves/reorders a group in memory; index is the target insertion slot **before** removing the source; omitted/-1 appends |
| `sort_groups` | `id`, `descending` boolean | Recursively sorts direct child groups under the selected group; does not sort entries |
| `generate` | legacy booleans, or `mode:"password"` / `mode:"passphrase"` with options below | `{password,entropy_bits,quality,characters,word_count?}`; usable while locked |
| `otp_get` | `id` | Explicitly reads normalized OTP config including secret; null if absent |
| `otp_preview` | `config` | Validates and returns current code plus normalized config; usable while locked; no mutation |
| `otp_code` | `id` | Current code and expiry information; no seed or config; no mutation |
| `otp_set` | `id`, `config` | Writes protected canonical TOTP configuration in memory; returns vault |
| `otp_remove` | `id` | Removes recognized TOTP fields in memory; preserves separate HOTP fields; returns vault |
| `sftp_probe` | `config` | `{fingerprint,trusted:false}`; no authentication or file access |
| `sftp_key_ensure` | absolute application-private `directory` | Creates/reuses app SSH identity; `{public_key,fingerprint}` only; usable while locked |
| `sftp_download` | `config`, `cache_path` | Downloads encrypted KDBX if safe; `{state,hash,cache_path}` |
| `sync` | `config`, `cache_path`, optional `session_id` | Saves local edits first, synchronizes, returns `{state,hash,cache_path,vault}` |

`upsert_entry`, entry deletion and group operations require an explicit `save`. Vault responses include `dirty`, `name`, absolute `path`, `groups:[{id,name,parent_id,icon_id,custom_icon_uuid}]` and entries containing the standard fields plus `history_count`, `attachment_count`, `icon_id` and `custom_icon_uuid`. UUIDs stay stable. `group_id:null` explicitly selects root, including when editing; an omitted `group_id` retains an existing entry's group. For new entries both missing and null use root. Updates touch only supplied standard fields, retain all other custom fields and append the previous entry version to KeePass history. Edited standard fields are held as protected KeePass values.

Entry snapshots also expose existing display metadata without calculating
password strength or exporting any extra secret fields:

| Field | Meaning |
|---|---|
| `attachment_names` | Case-sensitive sorted names; count matches `attachment_count`; no attachment bytes |
| `created_at`, `modified_at`, `expires_at` | Stored timestamps as ISO8601 UTC `YYYY-MM-DDTHH:MM:SSZ`, or null when absent |
| `expires` | Existing expiration-enabled flag; false when not set |
| `background_color` | Stored uppercase `#RRGGBB`, or null |
| `size_bytes` | Approximate current entry content size, described below |

An expiry timestamp can remain stored while expiration is disabled; callers use
`expires` to decide whether to show it as an active expiration. Timestamp export
interprets KeePass's timezone-naive UTC values as UTC and does not update them.
`size_bytes` follows the inspected KeePassXC `Entry::size()` content sum: UTF-8
bytes of field names and values (including protected/custom fields), auto-type
association window/sequence strings, attachment names and uncompressed payload
bytes, CustomData names/values, and tag text excluding its comma/semicolon/tab
delimiters. Binary CustomData values use raw byte length. It does not include
entry history, icons, fixed structure/timestamps, the default auto-type sequence,
serialization/compression/encryption overhead or shared-file storage effects.
It is not an on-disk allocation or a separate per-secret length export. Reads use
borrowed model values; names/metadata export does not decode or copy attachment
payloads, change dirty state, timestamps, history or save verification.

`entry_strength` returns
`{empty:false,entropy_bits:number,quality:"Bad|Poor|Weak|Good|Excellent"}` for a
supported nonempty password, using the same KeePassXC-compatible bounded
estimator described below. Imported passwords have no known generation pool, so
the generator's alphabet cap does not apply. Empty/missing passwords return
`{empty:true,entropy_bits:null,quality:null}`. The existing KDBX
`quality_check:false` flag is respected with `excluded:true` and null strength.
Inputs containing NUL or exceeding 1024 Unicode scalars return null strength,
`empty:false` and the nonsecret error `Strength unavailable`; they are not falsely
labeled weak. This explicit operation returns no password/config or other entry
content, requires the current unlocked session, and has no cache or work in
normal snapshots. Unknown/malformed IDs fail normally; lock ends access. It does
not touch access/modification times, history, dirty state or files.

`move_entries` also requires an explicit `save`. `ids` must be a nonempty array of UUID strings and `group_id` must identify an existing group (including the root). Duplicate IDs are normalized by UUID and processed only at their first occurrence, matching KeePassXC's drag payload deduplication. The target, every ID and each source membership are validated before any entry is mutated; a malformed/missing later ID rejects the whole batch. Existing destination entries retain their position and metadata; actual moves append after them in payload order. A batch that moves nothing preserves both model and dirty state exactly. Moved entries retain their UUID, content/custom fields, icons, attachments and complete existing history. Only their parent, previous-parent reference and location timestamp change; no content-history revision or modification timestamp is added. This uses the normal KeePass entry setter rather than `EntryTrack`, which would add history. It follows the inspected KeePassXC `EntryModel::mimeData`, the entry branch of `GroupModel::dropMimeData` and `Entry::setGroup` for moves within one vault; cross-vault moves/copies are not exposed.

The `groups` array follows the KDBX tree's persisted sibling order in root-first preorder, rather than alphabetical order or hash-map iteration. `move_group` requires valid UUID strings and an existing target parent. The optional index must be an integer from 0 through the target's current child count, or -1 for append; null, fractional, out-of-range and other types are rejected. Moving the root or moving into self/descendants is rejected before mutation. For same-parent moves, a slot after the source is decremented once to account for removal, matching KeePassXC's drop semantics: `[A,B,C,D]`, moving A to slot 3 yields `[B,C,A,D]`. Moving to either adjacent slot surrounding the source, or appending an already-last child, is a no-op that preserves timestamps and dirty state. A real move updates only the moved group's location timestamp; a parent change also records the previous parent. Descendant IDs, entries/history, icons and other metadata remain intact.

`sort_groups` requires an explicit `descending:true/false`. It sorts each sibling list within the selected subtree, keeps the configured recycle-bin group last, preserves entry order and does not change group timestamps/previous-parent metadata. Equal case-insensitive names retain their prior order, and an already-sorted tree is a no-op. Comparison uses Rust Unicode lowercase strings, without locale/natural-number collation; rare Unicode folding/UTF-16 ordering edges can differ from Qt's comparator. The movement, recursive sorting and recycle-bin behavior follow the independently inspected KeePassXC methods `GroupModel::dropMimeData`, `Group::setParent` and `Group::sortChildrenRecursively`; implementation is original Rust.

For groups and entries, `icon_id` is the built-in KeePass icon integer or null; `custom_icon_uuid` is the embedded image UUID or null. The selected KeePass model represents one icon choice, so these are mutually exclusive; both are null when unset. Built-in IDs are returned unchanged (standard IDs are 0–68); clients choose their local visual equivalents. The vault-level `custom_icons` object maps each currently referenced custom-icon UUID to its RFC4648 standard Base64 image bytes, once even when shared by multiple entries/groups. Images are not fetched from websites, resized, decoded or altered by the core. Historical-only and unused icons remain in KDBX but are not exported for display.

Snapshot export is limited to 1 MiB per image and 8 MiB of raw image bytes in total (at most about 10.7 MiB after Base64), in stable UUID order. Empty, oversized and over-budget image data is omitted from `custom_icons`; the entry/group UUID reference remains and `custom_icons_omitted` counts referenced images absent from the map. Clients must show a fallback when bytes are absent or cannot be decoded and should decode at bounded thumbnail dimensions. These transport limits do not change/remove icon bytes, references, names, timestamps or historical icons from the loaded model or saved KDBX.

`open`, `create` and `lock` refuse to discard unsaved edits unless `discard:true` is supplied. For a local save conflict, call `save_as` with a fresh path before locking. A failed open leaves the previous unlocked vault intact. Creation and save-as also refuse existing destinations. Key files can be used alone (omit `password`) or as a composite password + key file. An explicit empty password is distinct from an omitted password, as in KeePass composite keys. Key-file bytes remain in the zeroizing KeePass key while unlocked; the original path is not re-read for each save.

## Password and passphrase generation

Omitting `mode` retains the existing API: `length` defaults to 24 (integer 4–1024),
and `uppercase`, `lowercase`, `digits`, `symbols` each default to true. At least
one category is required and one character from each enabled category is ensured.
Its original symbols remain `!@#$%^&*()-_=+[]{};:,.?/`. New result fields are
additive; existing clients can continue reading only `password`.

Advanced password example:

```json
{"op":"generate","mode":"password","length":32,"character_groups":["uppercase","lowercase","digits","logograms","extended_ascii","punctuation","quotes","dashes","math","braces"],"additional_chars":"","excluded_chars":"","exclude_similar":true,"ensure_each_group":true}
```

Here `length` defaults to 32 and accepts integers 1–1024. Missing
`character_groups` selects uppercase, lowercase and digits; an empty array is
allowed when `additional_chars` supplies a nonempty pool. The groups follow the
inspected KeePassXC `PasswordGenerator` character sets:

| Group | Characters |
|---|---|
| `uppercase` / `lowercase` / `digits` | ASCII A–Z / a–z / 0–9 |
| `logograms` | `# $ % & @ ^` plus grave accent and tilde |
| `extended_ascii` | Unicode U+00A1–U+00AC and U+00AE–U+00FF |
| `punctuation` | comma, period, colon, semicolon |
| `quotes` | double and single quote |
| `dashes` | hyphen, slash, backslash, underscore, vertical bar |
| `math` | `! * + < = > ?` |
| `braces` | `( ) [ ] { }` |

`exclude_similar` defaults to true and removes `B G I O l 0 1 6 8`, vertical bar
and U+00F9 from built-in groups, matching the reference's actual code points.
As in KeePassXC, explicitly added characters can include those look-alikes.
`additional_chars` becomes a separate group; repeated characters are deduplicated.
`excluded_chars` removes characters from every group, including additional ones,
and takes precedence. Groups emptied by exclusions are removed. Both strings
default to empty and are limited to 4,096 Unicode scalar values each.

`ensure_each_group` defaults to true: length must then fit the remaining nonempty
groups, and each group contributes a random character before filling and
shuffling. With it false, every position is independently selected from the
deduplicated combined pool. All draws use OS cryptographic randomness and
rejection sampling to avoid modulo bias. The ensure-each seed-and-shuffle
algorithm follows KeePassXC's behavior; it does **not** sample uniformly over all
strings satisfying the constraint. Unlike concatenating overlapping groups, the
combined pool is deduplicated so custom characters do not get extra weight.
Unicode is sampled as complete scalar values, including non-BMP characters;
`characters` counts scalars, not UTF-8 bytes or grapheme clusters. A hexadecimal
pool can be requested with an empty group array and
`additional_chars:"0123456789abcdef"`.

Passphrase example:

```json
{"op":"generate","mode":"passphrase","word_count":7,"separator":" ","word_case":"lower"}
```

`word_count` defaults to 7 (integer 1–128). Words are independently and uniformly
sampled with replacement from the original 7,776-entry EFF long wordlist, embedded
in the library. `separator` defaults to one space and accepts up to 128 Unicode
scalars, including empty. `word_case` is `lower` (default), `upper`, `title`
(capitalize each initial) or `mixed` (exactly one randomly selected whole word
uppercase, all others lowercase), following KeePassXC's `PassphraseGenerator`.
The unchanged source file, digest, attribution and CC BY 4.0 license links are in
[`core/data/README.md`](../core/data/README.md); EFF describes the list at
[eff.org/dice](https://www.eff.org/dice). No wordlist import or network request is
performed by generation.

For passwords, `entropy_bits` is a **guess-strength estimate**, not measured
Shannon entropy. The core statically compiles the same MIT-licensed Tony Evans C
zxcvbn implementation and embedded dictionary as the inspected KeePassXC source;
exact hashes, provenance and both implementation/dictionary MIT notices are in
[`core/vendor/zxcvbn/README.md`](../core/vendor/zxcvbn/README.md). Its floating-point
entropy calculation has no 64-bit guess-count ceiling. The previous Rust crate's
saturating guess arithmetic is no longer used. The core caps the estimate at
`length * log2(unique pool size)`; a singleton pool always reports zero bits.

As in KeePassXC's `PasswordHealth`, analysis uses the first 256 **UTF-16 units**
encoded as UTF-8; longer values add the prefix's average estimated bits per
UTF-16 unit for the remaining units. This extrapolation is a heuristic and can
overestimate a weak suffix. The UTF-8 input buffer is fixed, checked,
NUL-terminated and zeroizing (at most 768 input bytes plus terminator); the
private adapter accepts at most 1,024 Unicode scalars, matching generation's
maximum. If a non-BMP scalar straddles the 256-unit boundary, its isolated high
surrogate is represented as `?`, matching the installed KeePassXC's Qt5 UTF-8
conversion. Qt6 drops that isolated surrogate instead; all complete-scalar
prefixes and ASCII follow the same source behavior. An interior NUL anywhere in
the input, an oversized input or a nonfinite/negative estimate reports zero bits
instead of silently measuring a truncated string. No pointers escape the C call.
The embedded dictionary is read only during calls; concurrent calls use separate
match allocations. A C compiler is required at build time; `cc` uses the target
toolchain, explicit UTF-8 source on MSVC, and the target's math library on Unix.
Upstream allocation failures are unchecked, so process survival under native
heap exhaustion is not guaranteed; no allocation-failure recovery is claimed.

For passphrases,
`entropy_bits = word_count * log2(7776)`, the entropy of random word selection,
with no credit for case or separators. If a separator makes word boundaries
ambiguous (for example empty or an internal hyphen), that selection entropy is
not a guarantee of the resulting joined string's entropy.

`quality` follows KeePassXC `PasswordHealth` thresholds: zero bits `Bad`, below
40 `Poor`, 40–below 75 `Weak`, 75–below 100 `Good`, and 100+ `Excellent`. Seven
EFF words yield about 90.47 bits (`Good`). Neither metric is a cracking-time
guarantee. Options have strict types: unknown keys/group names, duplicate groups,
nulls, invalid enums/ranges, mode-incompatible keys and an empty final pool return
`invalid_request` instead of falling back silently. Generation does not change
the vault or its dirty state.

## Time-based one-time passwords

Each snapshot entry includes only
`otp:{configured:boolean,valid:boolean,error?:nonsecret message}`. It does not
export a seed, provisioning URI, normalized config or current code. Seeds are
returned only by explicit `otp_get` and `otp_preview`, whose responses must be
handled like passwords and never logged or published to browser autofill.

Configuration:

```json
{"secret":"BASE32SEED","digits":6,"period":30,"algorithm":"SHA1","steam":false}
```

`secret` is required. Defaults are 6 digits, 30 seconds, SHA1 and normal numeric
TOTP. Numeric codes support 6–10 digits, periods 1–86400 seconds, and SHA1,
SHA256 or SHA512. Algorithms also accept case-insensitive `HMAC-SHA-1`,
`HMAC-SHA-256` and `HMAC-SHA-512` aliases used by KeePass fields. Steam uses its
five-character alphabet and least-significant-character-first encoding; setting
`steam:true` normalizes `digits` to 5 and requires SHA1. A custom Steam period is
retained. Decimal formatting uses a 64-bit modulus, including 10-digit output;
the RFC dynamic truncation value is still the standard nonnegative 31-bit value.

Base32 accepts upper/lower case, optional valid trailing padding, ASCII whitespace
and formatting hyphens. Other characters, invalid lengths/padding and noncanonical
trailing bits are rejected instead of silently discarding or substituting them.
Input is bounded to 8192 bytes and decoded keys to 1–1024 bytes. JSON option types
are strict; unknown config keys, unsupported algorithms/encoders, invalid ranges
and empty seeds fail with nonsecret `invalid_otp` errors.

A secret may instead contain `otpauth://totp/...?...` or a KeeOtp `key=...` query.
Provisioning parameters are authoritative over accompanying default UI values;
`otp_preview` returns the normalized Base32 secret/options so subsequent manual
edits use those settings. Supported URI parameters are `secret`, `digits`,
`period`, `algorithm`, and `encoder=steam`; a `Steam:` label or `issuer=Steam`
also selects Steam as in KeePassium. KeeOtp uses `key`, `size`, `step`,
`otpHashMode` and optional `type=totp`. Percent encoding is decoded strictly,
duplicate query parameters are rejected, and issuer/label text is never fetched
from a network. Counter parameters, HOTP URIs and `type=hotp` return
`unsupported_otp`; HOTP is not generated or advanced.

`otp_get` returns the normalized config directly, or null for an entry without
OTP fields. `otp_code` returns:

```json
{"code":"012345","period":30,"remaining":12,"valid_until":1700000010,"digits":6,"steam":false}
```

`valid_until` is a Unix timestamp in seconds and `remaining` is the number of
whole seconds until the next step, from 1 through `period`. At a rollover it is
the full period. Time derives from the local UTC Unix clock; accuracy depends on
the device clock. `otp_preview` returns these same fields plus `config` and never
changes an entry. Reading/polling does not change timestamps, dirty state,
history, files or HOTP counters. Missing TOTP yields `otp_not_configured`, invalid
stored configuration yields `invalid_otp`, and an out-of-range clock yields
`clock_error`. Invalid stored OTP remains preserved and visible as configured
but invalid, with a nonsecret explanation.

Stored entries are read interoperably from protected or unprotected `otp`
(otpauth/KeeOtp), `TOTP Seed` with optional `TOTP Settings` (`period;digits` or
`period;S`), and `TimeOtp-Secret-Base32` plus `TimeOtp-Length`, `TimeOtp-Period`,
`TimeOtp-Algorithm`. The inspected Keepass2Android UTF-8 `TimeOtp-Secret`, hex
`TimeOtp-Secret-Hex` and Base64 `TimeOtp-Secret-Base64` variants also decode to the
same normalized key. Legacy split seeds additionally accept the Base32hex/Base64
fallback order used by KeePassium. Multiple matching formats can be read; if
active formats disagree, the core reports a conflict instead of silently choosing
one of the different precedence rules used by the reference applications.

`otp_set` validates everything before mutation, removes recognized **TOTP**
legacy fields, and writes one protected canonical `otp` URI. Labels use the entry
title/account, bounded and percent-encoded; a normal TOTP avoids the magic Steam
label/issuer so a title alone cannot change its encoder. `otp_remove` clears those
same TOTP fields. Independent `HmacOtp-*` credential fields and counters are
preserved by both operations. An HOTP-only entry is reported as unsupported and
removing TOTP from it is a no-op. Other custom fields, attachments, icons and
history remain intact. A changed set/remove adds one previous entry version to
history and updates modification time; an unchanged protected canonical set or
empty removal preserves both model and dirty state. As with other edits, these
operations require explicit `save`; standard entry edits retain OTP unchanged.
Removal does **not** erase seeds retained in earlier encrypted entry history.

The implementation is original Rust using RustCrypto HMAC/SHA crates with
zeroization enabled; decoded keys, normalized seed buffers, HMAC output and
intermediate codes use zeroizing storage. No GPL reference implementation is
copied. Tests cover all SHA1/SHA256/SHA512 vectors in
[RFC6238 Appendix B](https://www.rfc-editor.org/rfc/rfc6238#appendix-B), RFC4226
counter vectors, leading zeros, rollover/expiry, Steam, URI/legacy formats,
validation, conflicts, no-op polling, HOTP coexistence and encrypted KDBX
save/reopen/history preservation.

## KeePass compatibility and preservation

The dependency is pinned to [`keepass` 0.15.2](https://docs.rs/keepass/0.15.2/keepass/), with a minimal MIT-licensed local copy under `core/vendor/keepass`. The exact original sibling-reorder API patch and upstream archive checksum are documented in [RW_PASS_PATCH.md](../core/vendor/keepass/RW_PASS_PATCH.md). No codec/cryptography or existing dependency method is changed. The library reads KDBX 3/4 and labels its KDBX 4.1 writer experimental. RW Pass writes KDBX 4.1, upgrading 3.1 and 4.0 on save while retaining their cipher and KDF settings. New databases use AES-256 and Argon2id with 64 MiB, three passes and two lanes. This does not retrofit stronger derivation settings into existing databases.

The complete loaded model is retained: custom String fields, CustomData, history, attachments, icon data, tags, auto-type settings, timestamps and deletion tombstones. Before each save, the generated encrypted bytes are reopened with the same key and compared to the source's persisted domain data, including explicit child-group and entry sequence checks (ordered sets otherwise compare membership only). Attachment IDs may be compacted and internal back-reference indexes rebuilt, so comparison uses attachment content by name and ignores those derived indexes. Any mismatch returns `preservation_failed` before replacement.

An XML schema guard checks decrypted XML in memory when opening or accepting a remote replacement. Unknown XML elements/attributes return `unsupported_schema` rather than silently dropping extensions the selected library cannot represent. Standard arbitrary custom field names and CustomData keys are supported. Obsolete KDBX 3 `HeaderHash` is regenerated by the format upgrade. A future KeePass extension may therefore be refused until explicit support is added. Legacy `.kdb`, challenge-response/YubiKey keys and arbitrary future KDBX variants are not supported.

Tests include public upstream KDBX 3, KDBX 3 with attachments, KDBX 4 Argon2id, KDBX 4.1 features and password + XML v2 key-file fixtures. Whole-model equality is checked across save/reopen. ABI tests cover CRUD/history/attachment retention, deletion, key-file-only creation, wrong password, recovery copies, on-disk conflict retention, password categories and null pointer handling. Icon fixtures also verify shared embedded images, group/built-in references, icon metadata/history after edits and save/reopen, deterministic export caps and preservation of empty/oversized/unused icons. Upstream fixture origin/commit and MIT license are recorded under `core/tests/fixtures/`. The root integration tests also exercise independently installed KeePassXC and an actual OpenSSH SFTP server.

## SFTP trust and synchronization

The Flutter controller schedules the safe bidirectional `sync` operation after a
successful password/fingerprint unlock and after successful local saves, including
approved browser writes. It does not blindly download after unlock. Both triggers
are enabled by default and independently configurable in Settings → Sync. A 500 ms
debounce combines pending work; checks wait for ordinary vault actions and only
one sync runs at a time. Requests are bound to the vault path, session, connection
and endpoint snapshot. Lock/dispose/rebinding cancels pending work; connection
changes are refused during an active transfer. Stale transfer results cannot
update another session. A successful local unlock/save remains successful when
the later sync fails.

During SSH connection and transfer, Rust keeps the file locks and releases the
vault mutex. Browser lookups and local search use the unlocked local data.
Flutter keeps writes disabled and sends the session ID returned by
`save(for_sync:true)` to bind the queued transfer to that unlock. Rust rechecks
the session, path, dirty state and local hash before applying the result.
A download invalidates pending browser approvals and refreshes the filtered
view. Uploads and unchanged results leave the current view intact. Search text
stays in memory for the same vault across lock and unlock.

Automatic failures and missing connection credentials/host pins are shown as a
persistent, dismissible notice with Retry sync and Sync settings actions. There
is no polling or automatic reconnect loop. A subsequent unlock/save or manual
retry checks again. SFTP passwords and private-key passphrases are not persisted
and are removed at lock; the managed SSH key supports unattended authentication.
Settings persist only the two trigger preferences and existing non-secret
connection metadata. KeePass2Android's cached-file/background-sync flow in
`PasswordActivity.cs` (around `SyncInBackgroundPreference`) informed this UX.

Configuration:

```json
{"host":"server.example","port":22,"username":"alice","password":"...","remote_path":"/vaults/main.kdbx","host_key_sha256":"SHA256:..."}
```

Alternatively use `private_key_path` with optional `private_key_passphrase`; secure RSA SHA2, Ed25519 and supported ECDSA keys are accepted. No plaintext SFTP credential settings are persisted by the core. The UI is responsible for protected settings storage and explicit fingerprint acceptance. `sftp_probe` obtains the untrusted fingerprint and disconnects before authentication; the user must verify it out of band. Every actual SFTP session requires the pin; missing or changed pins fail before authentication. No trust-on-first-use acceptance occurs.

Authentication is selected explicitly with
`auth_method:"password"|"private_key"|"managed_key"`. Password mode uses only
`password`; private-key mode uses only `private_key_path` and optional
`private_key_passphrase`. Managed-key mode uses only the existing identity in
`managed_key_directory`, supplied at runtime from native application-support
storage. Unknown/empty/null methods and missing required credentials fail closed;
failed authentication never falls back to another method. Legacy requests that
omit `auth_method` retain their previous behavior: a nonempty private-key path
selects the external key, otherwise password. The remote identity/baseline still
binds endpoint, user, remote path and host pin, independently of auth selection.

For an app-owned identity, call:

```json
{"op":"sftp_key_ensure","directory":"/absolute/private/application-support/ssh"}
```

The stateless operation works while the vault is locked. It creates missing
directories, generates one Ed25519 key using OS cryptographic randomness, and
returns only its OpenSSH `authorized_keys` public line and SHA256 fingerprint:
`{public_key:"ssh-ed25519 ... RW Pass managed SSH key",fingerprint:"SHA256:..."}`.
There is no separate public-key file. The fixed private file is
`identity_ed25519`; existing keys are reused without rewriting. No key path or
private bytes are returned. This is an original Rust implementation of the
app-owned-key workflow inspected in KeePass2Android's
`SftpPublicPrivateKeyUtils.java`; no GPL implementation was copied, and Ed25519
replaces that reference's RSA-generation choice. The user registers the public
line with the server; this operation does not contact or modify a server.

On Unix, newly created directories are mode 0700 and the key is 0600. Existing
final directories must be owned by the current effective UID with no group/other
permissions. The key must be a current-user-owned regular file with no
group/other permissions, no owner execute bit, one hard link, bounded size and a
valid unencrypted Ed25519 private/public pair. Invalid, encrypted, corrupted,
over-permissive and otherwise unsafe existing keys are never replaced or
rotated automatically. Directory/key symlinks are rejected. File operations use
an opened `O_NOFOLLOW` directory descriptor and directory-relative `openat`,
`linkat` and `unlinkat`, avoiding a path replacement between checks and key I/O.
Trusted OS/application-support parent aliases can be followed (for example
Apple's `/var` path); the final directory and key themselves cannot be links.

Cooperating Unix callers use a nonblocking advisory lock on the opened directory
inode; contention returns `managed_key_busy`, rather than blocking a worker
indefinitely. A unique exclusively created 0600 temporary file is completely
written and fsynced before an atomic no-clobber hard-link commit. Only a temporary
file successfully created by that call is eligible for its cleanup. The
committed winner is reopened/validated before returning public information, so
concurrent creation never returns a losing identity or overwrites an existing
key. The directory is fsynced after installation. A process crash in the narrow
commit-to-temporary-unlink interval can leave a second hard link and then fail
closed on the next load. Preserve the registered identity: inspect matching
inodes and remove only the leftover `.rwpass-key-<uuid>.tmp` link; do not delete
or regenerate `identity_ed25519` to resolve that state. A post-commit I/O failure
can also leave a complete identity installed; retrying ensure reuses it.

On Windows, the UI must supply its per-user Application Support/LocalAppData
location. New directories/key files inherit that profile's ACLs; Unix modes are
not an ACL guarantee there. Reparse-point directories and key files are
rejected, and no-clobber temporary-file persistence retains the installed
winner. This request did not validate a Windows build/runtime or introduce new
ACL machinery; the stronger Unix owner/mode/directory-descriptor checks do not
claim Windows equivalence. Parent support paths are trusted application inputs,
not remotely supplied paths. The directory is computed per device and is not
persisted in portable SFTP configuration.

Actual managed authentication **loads only**; it never creates a directory,
generates a missing identity or replaces an invalid one. Missing state returns
`managed_key_missing`, unsafe filesystem state `managed_key_unsafe`, and invalid
key content `key_failed`, with no private bytes in errors. The managed private
key is stored unencrypted in OS-protected application storage and is available
to the OS account independently of the vault master password. It is not backed
up inside KDBX or uploaded with a vault. Normal same-account/admin compromise,
device backup and app-data lifecycle protections remain the platform's
responsibility. Host-key pin verification remains mandatory before remote
authentication, including managed mode.

Tests exercise creation/reuse, concurrent first creation, nonblocking lock
contention, corrupt/unsafe state retention, directory/key symlinks, key hard
links/FIFOs, Unix permissions, missing-key noncreation, and real loopback SFTP
authentication. Password, external-key (legacy/explicit), managed-key and
explicit no-fallback failures are covered. Separate OpenSSH integration verifies
the generated public fingerprint, fresh-process reuse and managed/external
authentication; no personal SSH files or accounts are used.

The encrypted cache is an ordinary KDBX file suitable for offline use with the same master key. The only sidecars contain advisory locks or `{version,identity,base_hash}`. Identity is a SHA256 digest binding the host, port, username, remote path and accepted host pin; credentials are excluded. Baseline metadata is outside the encrypted vault and does not contain plaintext entries or keys. Do not treat baseline metadata as an authentication mechanism against a compromised local account.

| State relative to last synchronized hash | Action |
|---|---|
| Local bytes equal remote bytes | Record baseline, `unchanged` |
| Remote absent and no prior baseline | Create remote, `uploaded` |
| Local changed, remote equals baseline | Upload local, `uploaded` |
| Local equals baseline, remote changed | Download remote, `downloaded` |
| Both differ from baseline, unknown conflicting baseline, or remote deleted after a previous sync | Return `conflict`; retain both encrypted copies |

A first `sftp_download` creates the encrypted local cache. Re-download refuses an existing file without a matching baseline or one that changed locally. `sync` requires an unlocked vault and saves it before the network operation, so offline edits survive network failures. The usual `cache_path` is the active vault path; a separate encrypted cache path is also allowed but cannot overwrite independent cache edits. A downloaded remote replacement is decrypted and checked with the current key before replacing the unlocked vault. When downloading while locked only its KDBX signature is checked; full authenticated opening occurs at unlock. Before replacing a different existing locked/separate cache, RW Pass retains its prior encrypted bytes alongside it as `<cache>.rwpass-backup-<uuid>.kdbx`. If the new download is corrupt or uses a different key, open the backup with its original credentials and use `save_as` to create a fresh working copy. These local recovery backups are not automatically pruned and contain the vault's previous encrypted versions.

Local files are written via a 0600 temporary file in the destination directory, file fsync, atomic rename and Unix directory fsync. Cooperating RW Pass processes use `.rwpass.lock` advisory file locks. Relevant locks are held across transfers. The destination hash is rechecked after all encoding and temporary-file writing/fsync, immediately before replacement; new destinations use a no-clobber commit. This narrows the race window but cannot provide compare-and-swap against a non-cooperating editor in the final hash-check-to-rename interval. Local reads/writes and remote reads are bounded to 128 MiB. Connection timeout is 15 seconds, inactivity timeout 30 seconds and total operation timeout 120 seconds.

Remote uploads acquire a directory lock `<remote>.rwpass.lock`, use a uniquely named 0600 temporary file, verify its hash, check the remote baseline again, then rename. Replacing an existing remote file requires `posix-rename@openssh.com`; unsupported servers fail safely without deleting the original. `fsync@openssh.com` is used when advertised. A verified encrypted `<remote>.rwpass-backup-<uuid>.kdbx` recovery copy is retained before replacing an existing remote vault. Server backup rotation defaults to ten; `config.backup_count` accepts 0–1000, where 0 keeps all. A dropped connection/timeout can leave a remote lock or temporary file; inspect the remote lock before manually removing it.

After publishing, RW Pass reads and hashes the live remote path again before reporting `uploaded` or advancing its sync baseline. An immediate replacement/deletion returns `conflict`; failure to read the published path returns `sync_unconfirmed` because the upload may already have succeeded. Neither case rolls back, deletes the current remote vault, or blindly repeats the upload. Local edits are already saved. Retrying compares hashes: equal copies establish the baseline without another upload, while divergent copies remain a conflict. Backup and temporary-file handles are closed even after write/fsync failures; a failed close prevents publication. Explicit lock permission/transport failures retain their SFTP error instead of being presented as another writer. Generic SFTP v3 directory-creation failure remains ambiguous and asks the user to inspect locks and permissions.

Only after the live uploaded path has passed full readback/hash verification does
rotation run, still holding the remote lock. It considers only canonical
`<remote-basename>.rwpass-backup-<uuid>.kdbx` names in that database's directory.
The just-created verified recovery copy is always kept; other regular files are
ordered by server modification time (equal timestamps use filename order).
Symlinks, directories, other vaults, temporary files and malformed names are not
removed. Unknown type/time/size, incomplete/failed listing or failed directory
close abort cleanup before any deletion. Listings are bounded at 10,000 entries;
cleanup has a 10-second budget within the overall transfer deadline. Each deletion
rechecks type/permissions, size and mtime; changed files are retained. These are
best-effort checks, not an atomic deletion precondition against other programs.

Cleanup failures report `backup_warning` alongside a successful uploaded result;
Flutter shows that notice without failing the save. Some older files may already
have been removed if a later deletion fails. The limit can therefore temporarily
be exceeded; cleanup retries after the next verified replacement upload. No pruning
runs after failed/unconfirmed publication, unchanged checks, downloads, initial
creation, or merely changing the setting. Existing UUID backups from older versions
are eligible. Local recovery backups are not rotated. Retention is configured per
device/connection, so clients sharing a vault should use the same limit.

SFTP does not offer a server-side compare-and-swap. Hash checks and directory locks prevent concurrent saves by cooperating RW Pass clients. Another application that ignores those locks can race in the final interval between the hash check and rename. Atomic replacement prevents partial files but cannot eliminate that race; retained encrypted backups provide recovery for the version observed before replacement. The same limitation applies to local editors ignoring advisory locks. Serialize writers when multiple applications share a vault. An operation failure after a remote rename but before metadata save can leave the upload completed; retries compare content hashes and safely recognize equal copies.

The regression suite runs actual loopback SSH/SFTP sessions with password-only and private-key authentication, wrong-credential rejection and pin rejection before authentication. A deterministic server injects partial backup/upload writes, temporary-file corruption, rename failure, a concurrent remote edit and missing atomic-rename support; the original remote file is retained on each failure. It also verifies recovery after a successful upload followed by a failed metadata save, authenticated rejection of a corrupt download for an active vault, and retention/reopening of the previous locked cache. Additional cases cover write/fsync/close failures, lock contention and permission failures, immediate post-publication replacement/deletion/read failure, and a failure reply after the server has already committed the rename. They assert retained local bytes and unchanged sync metadata, safe hash-based retry, and that no rollback overwrites a competing version. These complement the separate OpenSSH/KeePassXC integration, whose original authentication coverage was private-key-only. Process termination, real network loss and disk hardware failure are not exhaustively fault-injected; stale remote locks may require the manual inspection described above.

### Safe-save source comparison (15 October 2026)

Reviewed the locally cloned upstream revisions, not assumptions about their names:

- [KeePassXC `Database::performSave`](https://github.com/keepassxreboot/keepassxc/blob/9e0f57a4a4c6c629fa6d0a593acb7d089b1d95cd/src/core/Database.cpp#L358) uses `QSaveFile` in atomic mode and supports optional previous-version backups. Its [remote handler](https://github.com/keepassxreboot/keepassxc/blob/9e0f57a4a4c6c629fa6d0a593acb7d089b1d95cd/src/gui/remote/RemoteHandler.cpp) executes configured external transfer commands; it is not a built-in SFTP transaction implementation.
- [KeePass2Android `SftpStorage::uploadFile`](https://github.com/PhilippC/keepass2android/blob/7f850cb63bed9b1a781c93ab49a953fd961d2833/src/java/JavaFileStorage/app/src/main/java/keepass2android/javafilestorage/SftpStorage.java#L183) writes a fixed `.tmp` path in transactional mode, removes the destination, then renames. That path does not itself create a previous-version backup. RW Pass deliberately retains its unique temporary filenames, verified backups, and atomic replacement with no delete-before-rename window.

The upstream merge workflows are a possible separate feature, requiring entry
UUIDs, history, timestamps and deletion records to be reconciled and reviewed.
RW Pass currently retains conflicting versions rather than silently merging or
selecting a winner. Post-publication verification detects some additional races;
it does not make third-party writers honor RW Pass's lock or provide durable
server-directory synchronization across power loss. Server backups/versioning
and serialized writes remain useful when several different apps share a vault.

## Official KeePassXC-Browser protocol boundary

The native host handles NaCl transport and verifies the encrypted client session;
the Rust core independently verifies a persistent vault-bound identification key
on each authenticated request. The supported plaintext actions are
`get-databasehash`, `associate`, `test-associate`, `get-logins`, `set-login`,
`get-totp`, `get-database-groups` and `create-new-group`. The advertised protocol
version is 2.6.6. Unsupported actions return protocol error 12 and do not mutate
the vault. Protocol responses are nested inside the normal successful core
envelope as `data.response`, including denied/invalid protocol requests with
`success:"false"`, numeric `errorCode` and a nonsecret `error`. No full vault
snapshot is part of a protocol response.

Pairing, credential/OTP release, saving and group creation require explicit app
approval. Authenticated database/group metadata and association tests do not.
The group response uses the official implementation's nested
`groups:{groups:[root]}` shape. Pairings are encrypted KDBX metadata under
`RWPass.Browser.Key.<name>` with a versioned string value `v1:<base64-key>`;
this prefix also avoids the KeePass parser's heuristic binary decoding of bare
base64 custom data. Existing KeePassXC browser pairings are not imported: pair
this app explicitly. Pairing names are unique, and an existing different key is
never overwritten. Identification keys are not returned in approval metadata.

An approval contains a random 256-bit `token`, `kind`, `action`, `database_name`
and safe display metadata. Fill/TOTP candidates contain only `id`, `title`,
`username`, normalized `url` origin and `has_totp`. Save approvals also contain
`origin`, `submit_origin`, `username`, `title`, `update`, `entries`, `group_id`
(hyphenated actual UUID) and `group_name`; the group is the requested creation
destination or the current parent for updates. Completion must supply explicit
nonempty `entry_ids` for fill. New-save completion may choose `title` and
`group_id`; explicit empty `group_id` selects the actual root and overrides any
browser-suggested destination. Update completion preserves the current title
unless explicitly overridden and always preserves the current parent. Pairing
completion accepts an optional `name` (default `Browser`). Other completion
fields cannot replace the immutable original browser request.

At most 16 approvals may be pending, each for 90 seconds. Completion consumes
the token before validation, including denial or errors, so it cannot be
replayed. Lock, reopening/replacing a vault, app mutations/saves/sync and
`browser_cancel` invalidate pending approvals; list/status reads do not. A dirty
vault blocks authenticated requests and completion until the app saves or
recovers it. Pair/save/group writes run the ordinary verified atomic encrypted
save before reporting success. On a conflict or failed save, the browser gets
failure and authorized dirty edits remain available in the app for recovery.

Matching uses parsed HTTP(S) origins, including scheme, IDNA host and effective
port; credentials in URLs are rejected. Entry paths do not broaden matching.
An entry without a recorded submit origin matches only same-origin submission.
An explicitly approved new save can bind a distinct submit origin in protected
`RWPass.Browser.SubmitOrigin`; later fill/update must match both origins exactly.
The validated full original URL is retained for newly saved entries. UUID-based
updates cannot bypass origin matching. Expired entries and entries beneath the
recycle bin, templates or `BrowserHideEntry` groups are excluded. Hidden entries
are excluded too, including imported literal `true` flags that the dependency
represents internally as base64-decoded binary custom data. TOTP requests lack an origin in the upstream protocol and
therefore require a fresh approval showing the associated entry.

Approved fill returns only the selected login/password/title/UUID/group metadata
and a current `totp` code when configured and valid; the dialog must disclose
that OTP codes can be released with credentials. Standalone `get-totp` also
requires approval and returns only a fresh code. OTP seeds, arbitrary custom
fields and attachments are never exported. Normal save updates preserve these
fields and retain the existing entry history through the KeePass change tracker.
The browser request size is limited to 64 KiB and fill candidates to 100.
Owned credential response maps/arrays are moved into the final result rather
than cloned; partially assembled responses and unused OTP temporary fields are
wiped on error or consumption. The general plaintext-copy limitations below
still apply.

This is an original implementation of the inspected protocol, not copied GPL
application code. Tests cover real KDBX persistence, association forgery,
origin/UUID/submit checks, hidden/expired/recycle/template exclusions, immutable
request contents, denial/expiry/replay/selection bounds, save conflicts, preserved
fields/history/OTP and actual public-API session invalidation.

## Security limits

No network telemetry or password logging is implemented. Generation uses OS cryptographic randomness and the bounds described above. Generated-character buffers and intermediate generated strings use zeroizing storage. Passwords, keys and SFTP credentials are zeroized where owned buffers support it; returned C response buffers are wiped by `rw_free`, and parsed request/response strings are wiped on drop. KeePass protected values and composite keys zeroize on drop. Decrypted schema XML uses a zeroizing temporary buffer. The strength estimator's internal plaintext copies are not guaranteed to be wiped.

This is defense in depth, not a guarantee that every plaintext copy is erased: the selected KeePass parser, XML/JSON libraries, immutable historical values, Dart strings, OS paging and temporary allocator copies can retain plaintext while the process runs. Native clients must clear their own credential caches on lock, redact logs and apply platform protection. The core has not received an independent security audit; production packaging and cross-platform native features require their own validation.
