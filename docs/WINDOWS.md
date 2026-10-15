# Windows native unlock

## Implementation and current validation

`app/windows/runner/windows_unlock.cpp` implements the platform method channel's Windows Hello unlock operations. The Windows runner owns the channel and cancels outstanding WinRT operations before destroying Flutter. The Rust DLL remains loaded by the existing Flutter FFI bridge and Windows build packaging.

**Windows build and runtime validation remain pending.** Source review does not
substitute for a native compiler or device test. Treat this integration as
implemented but unvalidated until the Windows build and manual matrix below
pass. Linux/Rust/KeePassXC/SFTP test results do not validate Windows Hello.

Build on Windows 11 with Visual Studio 2022 C++ desktop tools, Windows SDK 10.0.22000 or later including C++/WinRT headers, Flutter's Windows support and the Rust Windows target. The runner links `windowsapp`, `crypt32`, `bcrypt`, `advapi32`, `shell32` and `ole32`. Runner C++ exceptions are explicitly enabled because C++/WinRT maps failed HRESULTs to exceptions; Flutter's default `_HAS_EXCEPTIONS=0` definition is removed for this target. C++17 is sufficient because completion callbacks are used rather than coroutines.

## Honest protection boundary

Windows Hello is used through the desktop HWND-based [`IUserConsentVerifierInterop::RequestVerificationForWindowAsync`](https://learn.microsoft.com/en-us/windows/win32/api/userconsentverifierinterop/nf-userconsentverifierinterop-iuserconsentverifierinterop-requestverificationforwindowasync), whose documented minimum is Windows build 22000. The API can accept PIN, face or fingerprint according to Windows policy; RW Pass does not claim to enforce fingerprint-only authentication. Runtime interop/availability checks return `available:false` when unsupported or unconfigured, with an explanatory label.

The secret is encrypted with **current-user DPAPI**, using [`CryptProtectData`](https://learn.microsoft.com/en-us/windows/win32/api/dpapi/nf-dpapi-cryptprotectdata) and authenticated/decrypted with [`CryptUnprotectData`](https://learn.microsoft.com/en-us/windows/win32/api/dpapi/nf-dpapi-cryptunprotectdata). `CRYPTPROTECT_LOCAL_MACHINE` is never used. The DPAPI prompt mechanism is also not used; Windows Hello supplies the separate app-enforced authentication UI. Microsoft documents DPAPI's Windows logon credential boundary. Other software executing as the same Windows user can invoke DPAPI with the same public context and decrypt the blob without going through RW Pass's Hello prompt. Administrators, compromised sessions, account recovery/domain DPAPI scenarios and malware are outside this convenience feature's protection boundary.

Accordingly **`biometricStatus.weak` is always `true` on Windows**. `storeUnlockSecret` and `readUnlockSecret` require explicit `allowWeak:true`. There is no silent downgrade to a strong protection claim, and no fallback to plaintext. This is a convenience unlock feature with Windows-account encryption and an application-enforced fresh Hello check; it is not an attested, hardware-backed private key performing cryptographic unwrap after user presence. A stronger future design would require a separately validated Windows Hello/CNG hardware key flow and its recovery semantics.

## Method behavior

| Method | Behavior |
|---|---|
| `biometricStatus` | Async interop + Hello availability check; `{available,label,weak:true}` |
| `storeUnlockSecret` | Requires opt-in; verifies Hello, encrypts with current-user DPAPI, atomically stores encrypted blob |
| `readUnlockSecret` | Requires opt-in; fresh Hello verification **every call**, then DPAPI decryption; returns null for a missing secret |
| `deleteUnlockSecret` | Removes encrypted blob without requiring opt-in or Hello so users can revoke enrollment; missing file is success |
| `autofillStatus` | `{available:false,enabled:false}` |
| `configureAutofill`, `publishAutofill`, `clearAutofill` | `false`; Windows OS-wide autofill is not implemented |

Only the `Verified` result reaches the read/store worker. Cancellation, rejection, unavailable hardware/policy, failed WinRT activation and API errors fail closed with a stable method-channel error. A single pending operation is allowed at a time; overlapping requests return `busy`. Availability/Hello use WinRT completion callbacks; file encryption/I/O runs on a background worker. Flutter replies are marshalled via the runner's message queue and delivered on the UI thread. The runner unregisters its handler, marks callbacks inactive, cancels WinRT operations and releases pending results before shutting down Flutter; late worker replies are dropped.

## Storage and identifiers

Encrypted secrets live under `%LOCALAPPDATA%\RWPass\UnlockSecrets\<SHA256(vaultId)>.dpapi`. Raw vault paths/identifiers never appear in filenames, DPAPI descriptions or logs. The vault identifier is also included in DPAPI optional entropy to prevent accidentally swapping another vault's encrypted blob into the same slot; it is not a secret or independent encryption key.

The secret directory is created with a protected DACL granting full access only to the current process user SID and SYSTEM. Existing directory permissions are replaced using handle-based `SetSecurityInfo`; directory reparse points are refused. Files inherit this private ACL. Reads open the final file without following reparse points and reject directory/link handles. The parent uses the normal current-user LocalAppData boundary. These checks do not claim to prevent an attacker already executing as that user from modifying the directory tree or accessing DPAPI.

Writes use an unpredictable temporary filename, exclusive `CREATE_NEW`, `FlushFileBuffers` and same-directory `MoveFileExW` replacement with write-through. Only the DPAPI ciphertext reaches the filesystem, including temporary files. There is no plaintext master-password export. Input secrets are capped at 64 KiB and saved encrypted blobs at 128 KiB. An empty secret is supported for key-file-only vault enrollment. Temporary native secret buffers and decrypted DPAPI allocations are wiped on disposal; Flutter's codec and immutable Dart strings can still create additional copies and must be managed by the application.

## Required Windows validation

1. Build a clean release with the current Rust DLL and launch as a normal Windows 11 user. Resolve all MSVC `/W4 /WX` diagnostics; check that no SDK/C++/WinRT headers or import libraries are missing.
2. With Hello unconfigured, disabled by policy, busy and configured, confirm accurate availability and labels. Verify older unsupported Windows fails gracefully.
3. With `allowWeak:false` or missing, verify read/store returns `weak_storage_not_allowed` and does not prompt or write a secret. Confirm the UI requires deliberate opt-in and explains the account-level boundary.
4. Enroll with a fresh Hello prompt, lock, unlock and repeat. Every read must prompt, including consecutive reads and missing-secret reads. Cancel/reject each prompt and confirm the vault remains locked. Exercise the Windows-supported PIN, face and fingerprint methods available on the machine.
5. Verify plaintext does not appear in stored blobs, filenames or debug logs. Inspect directory/file ACLs with `icacls`; a second Windows user must not read/decrypt the saved blob. Confirm a damaged blob fails closed after Hello and does not trigger plaintext fallback.
6. Save separate vault identifiers including Unicode/path characters and verify independent retrieval. Swap their blobs and confirm DPAPI integrity/context checks fail. Test a key-file-only enrollment with an empty secret.
7. Delete enrollment with opt-in disabled and confirm the encrypted file disappears; deleting twice succeeds. Check read-after-delete returns null after the prompt.
8. Start a prompt and close the window, cancel, switch vaults and trigger simultaneous operations. Confirm no use-after-free, stale unlock or UI hang; test with debugger/AddressSanitizer where supported.
9. Interrupt a store/restart, inspect any encrypted temporary files and verify the previous or new blob remains decryptable. Confirm Rust vault recovery/locking still behaves as tested on Linux.

The separate browser native-messaging feature is implemented independently from Windows Hello storage. On Windows, the unlocked Flutter app uses loopback TCP with a fresh 256-bit session bearer token; the native messaging host reads the current-user-only descriptor under `%LOCALAPPDATA%\RWPass\runtime\browser.json` and connects to the app. The Windows installer registers host manifests. Every credential fill still requires approval in the unlocked app. Shared transport/authentication tests ran on Linux; Windows descriptor ACLs, registration and the complete browser flow require validation on Windows.
