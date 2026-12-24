use crate::{
    error::{Error, Result},
    ssh_identity, storage,
    vault::{required, Vault},
};
use russh::{
    client,
    keys::{HashAlg, PrivateKeyWithHashAlg, PublicKeyOrCertificate},
    Disconnect,
};
use russh_sftp::{
    client::{error::Error as SftpError, RawSftpSession},
    protocol::{FileAttributes, OpenFlags, Packet, StatusCode},
};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::{
    path::Path,
    sync::{Arc, Mutex},
    time::Duration,
};
use zeroize::{Zeroize, ZeroizeOnDrop};

#[derive(Deserialize, Zeroize, ZeroizeOnDrop)]
pub struct Config {
    pub host: String,
    #[serde(default = "default_port")]
    pub port: u16,
    pub username: String,
    #[serde(default)]
    pub auth_method: Option<String>,
    #[serde(default)]
    pub managed_key_directory: Option<String>,
    #[serde(default)]
    pub password: Option<String>,
    #[serde(default)]
    pub private_key_path: Option<String>,
    #[serde(default)]
    pub private_key_passphrase: Option<String>,
    #[serde(default)]
    pub remote_path: String,
    #[serde(default)]
    pub host_key_sha256: String,
    #[serde(default = "default_backup_count")]
    pub backup_count: u32,
}
fn default_backup_count() -> u32 {
    10
}
fn default_port() -> u16 {
    22
}
impl Config {
    fn parse(v: &Value) -> Result<Self> {
        if v.get("config")
            .and_then(|config| config.get("auth_method"))
            .is_some_and(|value| !value.is_string())
        {
            return Err(Error::new(
                "invalid_request",
                "SFTP auth_method must be a string",
            ));
        }
        let cfg: Self = serde_json::from_value(
            v.get("config")
                .cloned()
                .ok_or_else(|| Error::new("invalid_request", "Missing SFTP config"))?,
        )
        .map_err(|_| Error::new("invalid_request", "Invalid SFTP configuration"))?;
        if cfg.host.trim().is_empty() || cfg.username.is_empty() || cfg.port == 0 {
            return Err(Error::new(
                "invalid_request",
                "Host, username and valid port required",
            ));
        }
        cfg.auth_mode()?;
        if cfg.backup_count > 1000 {
            return Err(Error::new(
                "invalid_request",
                "Backup limit must be between 0 and 1000 (0 keeps all)",
            ));
        }
        Ok(cfg)
    }
    fn auth_mode(&self) -> Result<AuthMode> {
        match self.auth_method.as_deref() {
            Some("password") => Ok(AuthMode::Password),
            Some("private_key") => Ok(AuthMode::PrivateKey),
            Some("managed_key") => Ok(AuthMode::ManagedKey),
            None if self
                .private_key_path
                .as_deref()
                .is_some_and(|path| !path.is_empty()) =>
            {
                Ok(AuthMode::PrivateKey)
            }
            None => Ok(AuthMode::Password),
            Some(_) => Err(Error::new(
                "invalid_request",
                "SFTP auth_method must be password, private_key or managed_key",
            )),
        }
    }
    fn identity(&self) -> String {
        storage::hash(
            format!(
                "{}\0{}\0{}\0{}\0{}",
                self.host, self.port, self.username, self.remote_path, self.host_key_sha256
            )
            .as_bytes(),
        )
    }
    fn validate_pin(&self) -> Result<()> {
        if !self.host_key_sha256.starts_with("SHA256:") || self.host_key_sha256.len() < 20 {
            return Err(Error::new(
                "pin_required",
                "Explicitly verify and accept the SHA256 host key fingerprint before connecting",
            ));
        }
        if self.remote_path.is_empty()
            || self.remote_path.ends_with('/')
            || self.remote_path.contains('\0')
        {
            return Err(Error::new(
                "invalid_request",
                "A remote database file path is required",
            ));
        }
        Ok(())
    }
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum AuthMode {
    Password,
    PrivateKey,
    ManagedKey,
}
struct Handler {
    expected: Option<String>,
    observed: Arc<Mutex<Option<String>>>,
}
impl client::Handler for Handler {
    type Error = Error;
    async fn check_server_key(&mut self, key: &PublicKeyOrCertificate) -> Result<bool> {
        let actual = key.public_key().fingerprint(HashAlg::Sha256).to_string();
        *self
            .observed
            .lock()
            .map_err(|_| Error::new("internal_error", "Host key unavailable"))? =
            Some(actual.clone());
        if let Some(expected) = &self.expected {
            if *expected != actual {
                return Err(Error::new(
                    "host_key_changed",
                    "Server host key does not match the accepted fingerprint. Connection rejected.",
                ));
            }
        }
        Ok(true)
    }
}
fn run<T>(future: impl std::future::Future<Output = Result<T>>) -> Result<T> {
    tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()?
        .block_on(async {
            tokio::time::timeout(Duration::from_secs(120), future)
                .await
                .map_err(|_| Error::new("timeout", "SFTP operation timed out"))?
        })
}
async fn connect(
    c: &Config,
    probe: bool,
) -> Result<(client::Handle<Handler>, Arc<Mutex<Option<String>>>)> {
    let observed = Arc::new(Mutex::new(None));
    let handler = Handler {
        expected: if probe {
            None
        } else {
            Some(c.host_key_sha256.clone())
        },
        observed: observed.clone(),
    };
    let config = client::Config {
        inactivity_timeout: Some(Duration::from_secs(30)),
        ..Default::default()
    };
    let result = tokio::time::timeout(
        Duration::from_secs(15),
        client::connect(Arc::new(config), (c.host.as_str(), c.port), handler),
    )
    .await
    .map_err(|_| Error::new("timeout", "SSH connection timed out"))?;
    let handle = result.map_err(|e| {
        if !probe
            && observed
                .lock()
                .ok()
                .and_then(|v| v.clone())
                .is_some_and(|p| p != c.host_key_sha256)
        {
            Error::new(
                "host_key_changed",
                "Server host key changed. Connection rejected.",
            )
        } else {
            e
        }
    })?;
    Ok((handle, observed))
}
async fn session(c: &Config) -> Result<(client::Handle<Handler>, RawSftpSession, bool, bool)> {
    c.validate_pin()?;
    let private_key = match c.auth_mode()? {
        AuthMode::PrivateKey => Some(
            russh::keys::load_secret_key(
                c.private_key_path
                    .as_deref()
                    .filter(|path| !path.is_empty())
                    .ok_or_else(|| Error::new("key_failed", "SSH private-key path is required"))?,
                c.private_key_passphrase.as_deref(),
            )
            .map_err(|_| Error::new("key_failed", "Cannot load SSH private key"))?,
        ),
        AuthMode::ManagedKey => Some(ssh_identity::load(Path::new(
            c.managed_key_directory
                .as_deref()
                .filter(|path| !path.is_empty())
                .ok_or_else(|| {
                    Error::new("invalid_request", "Managed SSH directory is required")
                })?,
        ))?),
        AuthMode::Password => {
            if c.password.is_none() {
                return Err(Error::new(
                    "authentication_failed",
                    "SSH password is required",
                ));
            }
            None
        }
    };
    let (mut ssh, _) = connect(c, false).await?;
    let authenticated = if let Some(key) = private_key {
        let hash = ssh.best_supported_rsa_hash().await?.flatten();
        if key.algorithm().is_rsa() && hash.is_none() {
            return Err(Error::new(
                "unsupported_auth",
                "Server does not offer secure RSA SHA2 authentication",
            ));
        }
        ssh.authenticate_publickey(
            c.username.as_str(),
            PrivateKeyWithHashAlg::new(Arc::new(key), hash),
        )
        .await?
        .success()
    } else {
        ssh.authenticate_password(
            c.username.as_str(),
            c.password.as_deref().ok_or_else(|| {
                Error::new(
                    "authentication_failed",
                    "SSH password or private key required",
                )
            })?,
        )
        .await?
        .success()
    };
    if !authenticated {
        return Err(Error::new(
            "authentication_failed",
            "SSH authentication rejected",
        ));
    }
    let channel = ssh.channel_open_session().await?;
    channel.request_subsystem(true, "sftp").await?;
    let sftp = RawSftpSession::new(channel.into_stream());
    let version = sftp.init().await?;
    let atomic = version
        .extensions
        .get("posix-rename@openssh.com")
        .is_some_and(|v| v == "1");
    let fsync = version
        .extensions
        .get("fsync@openssh.com")
        .is_some_and(|v| v == "1");
    Ok((ssh, sftp, atomic, fsync))
}
async fn read_remote(s: &RawSftpSession, path: &str) -> Result<Option<Vec<u8>>> {
    let handle = match s
        .open(path, OpenFlags::READ, FileAttributes::default())
        .await
    {
        Ok(h) => h.handle,
        Err(SftpError::Status(s)) if s.status_code == StatusCode::NoSuchFile => return Ok(None),
        Err(e) => return Err(e.into()),
    };
    let result = async {
        let mut data = Vec::new();
        loop {
            match s.read(handle.clone(), data.len() as u64, 32768).await {
                Ok(chunk) => {
                    if chunk.data.is_empty() {
                        return Err(Error::new(
                            "sftp_error",
                            "Server returned empty data before EOF",
                        ));
                    }
                    data.extend_from_slice(&chunk.data);
                    if data.len() as u64 > storage::MAX_VAULT_BYTES {
                        return Err(Error::new("too_large", "Remote vault exceeds 128 MiB"));
                    }
                }
                Err(SftpError::Status(s)) if s.status_code == StatusCode::Eof => break,
                Err(e) => return Err(e.into()),
            }
        }
        Ok(data)
    }
    .await;
    let closed = s.close(handle).await;
    let data = result?;
    closed?;
    Ok(Some(data))
}
/// Create without clobbering, write fully, flush when supported, and close even
/// after a failed write/flush. No caller may publish an unclosed file.
async fn write_remote_file(s: &RawSftpSession, path: &str, data: &[u8], fsync: bool) -> Result<()> {
    let handle = s
        .open(
            path,
            OpenFlags::CREATE | OpenFlags::EXCLUDE | OpenFlags::WRITE,
            FileAttributes {
                permissions: Some(0o600),
                ..Default::default()
            },
        )
        .await?
        .handle;
    let written = async {
        for (i, chunk) in data.chunks(32768).enumerate() {
            s.write(handle.clone(), (i * 32768) as u64, chunk.to_vec())
                .await?;
        }
        if fsync {
            s.fsync(handle.clone()).await?;
        }
        Ok::<(), Error>(())
    }
    .await;
    let closed = s.close(handle).await;
    written?;
    closed?;
    Ok(())
}

// Match only this database's canonical RW Pass backup names. Never interpret a
// server directory entry as a path or follow symlinks during retention cleanup.
fn backup_name(name: &str, prefix: &str) -> bool {
    name.strip_prefix(prefix)
        .and_then(|s| s.strip_suffix(".kdbx"))
        .and_then(|s| uuid::Uuid::parse_str(s).ok().map(|id| id.to_string() == s))
        .unwrap_or(false)
}

async fn rotate_backups(s: &RawSftpSession, c: &Config, newest: &str) -> Result<()> {
    if c.backup_count == 0 {
        return Ok(());
    }
    // SFTP paths use POSIX separators even when the caller runs on Windows.
    let (directory, base) = match c.remote_path.rsplit_once('/') {
        Some(("", base)) => ("/", base),
        Some(pair) => pair,
        None => (".", c.remote_path.as_str()),
    };
    let prefix = format!("{base}.rwpass-backup-");
    let handle = s.opendir(directory).await?.handle;
    let listed: Result<Vec<(String, FileAttributes)>> = async {
        let mut candidates = Vec::new();
        let mut seen = std::collections::HashSet::new();
        let mut scanned = 0usize;
        loop {
            let batch = match s.readdir(handle.clone()).await {
                Ok(batch) => batch,
                Err(SftpError::Status(status)) if status.status_code == StatusCode::Eof => break,
                Err(e) => return Err(e.into()),
            };
            // Bound malformed/very large directory listings; collect everything
            // before deleting anything, so partial listings never drive pruning.
            scanned += batch.files.len().max(1);
            if scanned > 10000 {
                return Err(Error::new(
                    "backup_cleanup",
                    "Backup directory listing exceeded its safety limit",
                ));
            }
            for file in batch.files {
                if !backup_name(&file.filename, &prefix) || !seen.insert(file.filename.clone()) {
                    continue;
                }
                let path = if directory == "." {
                    file.filename
                } else {
                    format!(
                        "{}/{name}",
                        directory.trim_end_matches('/'),
                        name = file.filename
                    )
                };
                let attrs = s.lstat(path.clone()).await?.attrs;
                // Exact type check: a symlink's mode also contains the REG bit.
                match attrs.permissions.map(|p| p & 0o170000) {
                    Some(0o100000) => (),
                    Some(_) => continue,
                    None => {
                        return Err(Error::new("backup_cleanup", "Backup file type unavailable"))
                    }
                }
                if attrs.mtime.is_none() || attrs.size.is_none() {
                    return Err(Error::new(
                        "backup_cleanup",
                        "Backup timestamp or size unavailable",
                    ));
                }
                candidates.push((path, attrs));
            }
        }
        Ok(candidates)
    }
    .await;
    let closed = s.close(handle).await;
    let mut candidates = listed?;
    closed?;
    // Always retain the recovery copy made by this upload, even if the server
    // clock moved backwards. Equal mtimes have a deterministic filename order.
    let newest_name = newest.rsplit('/').next();
    candidates.sort_by(|a, b| {
        (b.0.rsplit('/').next() == newest_name)
            .cmp(&(a.0.rsplit('/').next() == newest_name))
            .then_with(|| b.1.mtime.cmp(&a.1.mtime))
            .then_with(|| b.0.cmp(&a.0))
    });
    for (path, attrs) in candidates.into_iter().skip(c.backup_count as usize) {
        let current = s.lstat(path.clone()).await?.attrs;
        if current.permissions != attrs.permissions
            || current.mtime != attrs.mtime
            || current.size != attrs.size
        {
            return Err(Error::new(
                "backup_cleanup",
                "Backup changed during cleanup; retained",
            ));
        }
        s.remove(path).await?;
    }
    Ok(())
}

async fn write_remote(
    s: &RawSftpSession,
    c: &Config,
    data: &[u8],
    expected: Option<&str>,
    atomic: bool,
    fsync: bool,
) -> Result<Option<String>> {
    if expected.is_some() && !atomic {
        return Err(Error::new(
            "atomic_save_unavailable",
            "Server must support posix-rename@openssh.com for safe replacement",
        ));
    }
    let lock = format!("{}.rwpass.lock", c.remote_path);
    let attrs = FileAttributes {
        permissions: Some(0o700),
        ..Default::default()
    };
    s.mkdir(lock.clone(), attrs).await.map_err(|error| match error {
        // SFTP v3 reports an existing directory as generic Failure. Preserve
        // explicit permission/transport errors rather than calling them busy.
        SftpError::Status(status) if status.status_code == StatusCode::Failure => Error::new(
            "remote_busy",
            "Cannot acquire remote save lock. Another client may be saving; inspect existing locks and directory permissions before retrying.",
        ),
        other => other.into(),
    })?;
    let temp = format!("{}.rwpass-{}.tmp", c.remote_path, uuid::Uuid::new_v4());
    let uploaded_hash = storage::hash(data);
    let result = async {
        let original = read_remote(s, &c.remote_path).await?;
        if original.as_ref().map(|b| storage::hash(b)).as_deref() != expected {
            return Err(Error::new(
                "conflict",
                "Remote vault changed before upload. Both copies retained.",
            ));
        }
        let mut newest_backup = None;
        // Keep an encrypted recovery snapshot before replacing an existing remote file.
        if let Some(original) = original {
            let backup = format!(
                "{}.rwpass-backup-{}.kdbx",
                c.remote_path,
                uuid::Uuid::new_v4()
            );
            write_remote_file(s, &backup, &original, fsync).await?;
            if read_remote(s, &backup).await?.as_deref() != Some(original.as_slice()) {
                return Err(Error::new(
                    "backup_failed",
                    "Encrypted remote backup verification failed; original preserved",
                ));
            }
            newest_backup = Some(backup);
        }
        write_remote_file(s, &temp, data, fsync).await?;
        if storage::hash(
            &read_remote(s, &temp)
                .await?
                .ok_or_else(|| Error::new("sftp_error", "Uploaded temporary file vanished"))?,
        ) != uploaded_hash
        {
            return Err(Error::new(
                "upload_verification_failed",
                "Remote temporary file hash mismatch",
            ));
        }
        if read_remote(s, &c.remote_path)
            .await?
            .as_ref()
            .map(|b| storage::hash(b))
            .as_deref()
            != expected
        {
            return Err(Error::new(
                "conflict",
                "Remote vault changed during upload. Both copies retained.",
            ));
        }
        if expected.is_none() {
            s.rename(temp.clone(), c.remote_path.clone()).await?;
        } else {
            let mut payload = Vec::new();
            for path in [&temp, &c.remote_path] {
                payload.extend_from_slice(&(path.len() as u32).to_be_bytes());
                payload.extend_from_slice(path.as_bytes());
            }
            match s.extended("posix-rename@openssh.com", payload).await? {
                Packet::Status(status) if status.status_code == StatusCode::Ok => (),
                _ => return Err(Error::new("sftp_error", "Atomic remote replacement failed")),
            }
        }
        // A successful rename reply does not establish that the published path
        // still contains our upload. Do not advance the baseline after another
        // client replaced/deleted it, or if the outcome cannot be verified.
        // This is detection, not server-side compare-and-swap: unrelated clients
        // can still write after this check and must be serialized operationally.
        let published = read_remote(s, &c.remote_path).await.map_err(|_| {
            Error::new(
                "sync_unconfirmed",
                "Upload may have completed, but the saved remote vault could not be verified. Local changes are saved; retry synchronization.",
            )
        })?;
        if published.as_ref().map(|bytes| storage::hash(bytes)).as_deref()
            != Some(uploaded_hash.as_str())
        {
            return Err(Error::new(
                "conflict",
                "Remote vault changed immediately after upload. Local changes are saved; synchronization was not confirmed.",
            ));
        }
        // Rotation is post-publication maintenance, under the same remote lock.
        // Failure must not turn a confirmed upload into a failed save/re-upload.
        if let Some(newest) = newest_backup {
            if !matches!(tokio::time::timeout(Duration::from_secs(10), rotate_backups(s, c, &newest)).await, Ok(Ok(()))) {
                return Ok(Some("Database uploaded and verified. Older server backups could not all be cleaned up; cleanup will be retried after the next successful upload.".into()));
            }
        }
        Ok(None)
    }
    .await;
    let _ = s.remove(temp).await;
    let _ = s.rmdir(lock).await;
    result
}
#[derive(Serialize, Deserialize)]
struct Metadata {
    version: u8,
    identity: String,
    base_hash: String,
}
fn metadata(path: &Path, c: &Config) -> Result<Option<Metadata>> {
    let p = storage::sidecar(path, ".rwpass-sync.json");
    if !p.exists() {
        return Ok(None);
    }
    let m: Metadata = serde_json::from_slice(&storage::read(&p)?).map_err(|_| {
        Error::new(
            "invalid_metadata",
            "Sync metadata is damaged; both copies retained",
        )
    })?;
    if m.version != 1 || m.identity != c.identity() {
        return Err(Error::new(
            "sync_identity_changed",
            "Cache belongs to another SFTP endpoint or host key",
        ));
    }
    Ok(Some(m))
}
fn save_meta(path: &Path, c: &Config, hash: &str) -> Result<()> {
    let data = serde_json::to_vec(&Metadata {
        version: 1,
        identity: c.identity(),
        base_hash: hash.into(),
    })
    .map_err(|_| Error::new("internal_error", "Cannot serialize metadata"))?;
    storage::atomic_write(&storage::sidecar(path, ".rwpass-sync.json"), &data, false)
}
/// A locked cache cannot authenticate incoming KDBX bytes without its key.
/// Preserve the prior encrypted version before replacing it, including when
/// synchronization uses a cache separate from the active vault.
fn replace_cache(path: &Path, bytes: &[u8], expected: Option<&str>) -> Result<()> {
    if let Some(expected) = expected {
        let previous = storage::read(path)?;
        if storage::hash(&previous) != expected {
            return Err(Error::new("conflict", "Cache changed before replacement"));
        }
        if previous == bytes {
            storage::check_hash(path, expected)?;
            return Ok(());
        }
        let backup = storage::sidecar(
            path,
            &format!(".rwpass-backup-{}.kdbx", uuid::Uuid::new_v4()),
        );
        storage::atomic_write(&backup, &previous, true)?;
    }
    storage::atomic_write_if_unchanged(path, bytes, expected)
}
#[derive(Debug, PartialEq)]
enum Decision {
    Equal,
    Upload,
    Download,
    Conflict,
}
fn decide(local: &str, remote: Option<&str>, base: Option<&str>) -> Decision {
    if remote == Some(local) {
        return Decision::Equal;
    }
    match (remote, base) {
        (None, None) => Decision::Upload,
        (Some(r), Some(b)) if local == b && r != b => Decision::Download,
        (Some(r), Some(b)) if r == b && local != b => Decision::Upload,
        _ => Decision::Conflict,
    }
}
pub fn probe(request: &Value) -> Result<Value> {
    let cfg = Config::parse(request)?;
    run(async {
        let (ssh, observed) = connect(&cfg, true).await?;
        let fingerprint = observed
            .lock()
            .map_err(|_| Error::new("ssh_error", "No server host key"))?
            .clone()
            .ok_or_else(|| Error::new("ssh_error", "No server host key"))?;
        let _ = ssh
            .disconnect(Disconnect::ByApplication, "probe complete", "en")
            .await;
        Ok(json!({"fingerprint":fingerprint,"trusted":false}))
    })
}
fn session_changed() -> Error {
    Error::new("conflict", "Vault session changed during synchronization")
}

pub fn synchronize(request: &Value, state: &Mutex<Option<Vault>>) -> Result<Value> {
    let mut guard = crate::lock_state(state)?;
    let vault = guard
        .as_mut()
        .ok_or_else(|| Error::new("locked", "Unlock a vault first"))?;
    if let Some(expected) = request.get("session_id") {
        if expected != &vault.session_id.to_string() {
            return Err(session_changed());
        }
    }
    vault.browser.pending.clear();
    let cfg = Config::parse(request)?;
    cfg.validate_pin()?;
    let cache = storage::resolve(Path::new(required(request, "cache_path")?))?;
    // Only the active encrypted vault is synchronized; separate cache copies are encrypted too.
    vault.save()?;
    let _guard = storage::lock(&cache)?;
    let _vault_guard = if cache != vault.path {
        Some(storage::lock(&vault.path)?)
    } else {
        None
    };
    storage::check_hash(&vault.path, &vault.disk_hash)?;
    let cache_before = storage::current_hash(&cache)?;
    let bytes = storage::read(&vault.path)?;
    let local = storage::hash(&bytes);
    let meta = metadata(&cache, &cfg)?;
    if cache != vault.path
        && cache_before.as_ref().is_some_and(|h| {
            h != &local && Some(h.as_str()) != meta.as_ref().map(|m| m.base_hash.as_str())
        })
    {
        return Err(Error::new(
            "conflict",
            "Cache has changes not present in the active vault; both copies retained",
        ));
    }
    // Keep the advisory file locks, but let the UI and browser use the open
    // vault while SSH waits. Only encrypted bytes leave the critical section.
    let session_id = vault.session_id;
    let path = vault.path.clone();
    drop(guard);
    let (outcome, remote_bytes, base, backup_warning) = run(async {
        let (_ssh, s, atomic, fsync) = session(&cfg).await?;
        let remote = read_remote(&s, &cfg.remote_path).await?;
        let remote_hash = remote.as_ref().map(|b| storage::hash(b));
        match decide(
            &local,
            remote_hash.as_deref(),
            meta.as_ref().map(|m| m.base_hash.as_str()),
        ) {
            Decision::Equal => Ok(("unchanged", None, local.clone(), None)),
            Decision::Conflict => Err(Error::new(
                "conflict",
                "Local and remote vaults diverged. Both encrypted copies have been retained.",
            )),
            Decision::Upload => {
                let warning =
                    write_remote(&s, &cfg, &bytes, remote_hash.as_deref(), atomic, fsync).await?;
                Ok(("uploaded", None, local.clone(), warning))
            }
            Decision::Download => Ok(("downloaded", remote, remote_hash.unwrap(), None)),
        }
    })?;
    let mut guard = crate::lock_state(state)?;
    let vault = guard.as_mut().ok_or_else(session_changed)?;
    if vault.session_id != session_id
        || vault.path != path
        || vault.dirty
        || vault.disk_hash != local
    {
        return Err(session_changed());
    }
    storage::check_hash(&path, &local)?;
    if let Some(bytes) = remote_bytes {
        vault.replace_from_encrypted(&bytes)?;
    }
    if cache != vault.path {
        storage::check_hash(&vault.path, &vault.disk_hash)?;
        if storage::current_hash(&cache)? != cache_before {
            return Err(Error::new(
                "conflict",
                "Cache changed during synchronization; local and remote vault copies retained",
            ));
        }
        replace_cache(
            &cache,
            &storage::read(&vault.path)?,
            cache_before.as_deref(),
        )?;
    }
    save_meta(&cache, &cfg, &base)?;
    Ok(
        json!({"state":outcome,"hash":base,"cache_path":cache,"vault":vault.snapshot(),"backup_warning":backup_warning}),
    )
}
pub fn download(request: &Value, state: &Mutex<Option<Vault>>) -> Result<Value> {
    let mut guard = crate::lock_state(state)?;
    let session_id = guard.as_ref().map(|v| v.session_id);
    if let Some(vault) = guard.as_mut() {
        vault.browser.pending.clear();
    }
    let cfg = Config::parse(request)?;
    cfg.validate_pin()?;
    if guard.as_ref().is_some_and(|v| v.dirty) {
        return Err(Error::new(
            "dirty_vault",
            "Save local changes before downloading",
        ));
    }
    let cache = storage::resolve(Path::new(required(request, "cache_path")?))?;
    let _guard = storage::lock(&cache)?;
    let meta = metadata(&cache, &cfg)?;
    let existing = storage::current_hash(&cache)?;
    if existing.is_some() && meta.as_ref().map(|m| m.base_hash.as_str()) != existing.as_deref() {
        return Err(Error::new(
            "conflict",
            "Local cache has unsynchronized changes or no baseline. Both copies retained.",
        ));
    }
    drop(guard);
    let bytes = run(async {
        let (_ssh, s, _, _) = session(&cfg).await?;
        read_remote(&s, &cfg.remote_path)
            .await?
            .ok_or_else(|| Error::new("not_found", "Remote database not found"))
    })?;
    if !bytes.starts_with(&[0x03, 0xd9, 0xa2, 0x9a, 0x67, 0xfb, 0x4b, 0xb5]) {
        return Err(Error::new("invalid_database", "Remote file is not KDBX"));
    }
    if storage::current_hash(&cache)? != existing {
        return Err(Error::new(
            "conflict",
            "Local cache changed during download; both copies retained",
        ));
    }
    let mut guard = crate::lock_state(state)?;
    if guard.as_ref().map(|v| v.session_id) != session_id || guard.as_ref().is_some_and(|v| v.dirty)
    {
        return Err(session_changed());
    }
    if let Some(v) = guard.as_mut().filter(|v| v.path == cache) {
        storage::check_hash(&v.path, &v.disk_hash)?;
        v.replace_from_encrypted(&bytes)?;
    } else {
        replace_cache(&cache, &bytes, existing.as_deref())?;
    }
    let hash = storage::hash(&bytes);
    save_meta(&cache, &cfg, &hash)?;
    Ok(json!({"state":"downloaded","hash":hash,"cache_path":cache}))
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn safe_sync_decisions() {
        assert_eq!(decide("a", Some("a"), None), Decision::Equal);
        assert_eq!(decide("a", None, None), Decision::Upload);
        assert_eq!(decide("b", Some("a"), Some("a")), Decision::Upload);
        assert_eq!(decide("a", Some("b"), Some("a")), Decision::Download);
        assert_eq!(decide("b", Some("c"), Some("a")), Decision::Conflict);
        assert_eq!(decide("a", Some("b"), None), Decision::Conflict);
        assert_eq!(decide("b", None, Some("a")), Decision::Conflict);
    }
    #[test]
    fn cache_replacement_retains_previous_encrypted_version() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("cache.kdbx");
        let original = include_bytes!("../tests/fixtures/test_db_with_password.kdbx");
        storage::atomic_write(&path, original, true).unwrap();
        let baseline = storage::hash(original);
        // A corrupt remote may still pass the locked-download signature check.
        let damaged = &original[..24];
        replace_cache(&path, damaged, Some(&baseline)).unwrap();
        assert_eq!(storage::read(&path).unwrap(), damaged);
        let backups: Vec<_> = std::fs::read_dir(dir.path())
            .unwrap()
            .map(|x| x.unwrap().path())
            .filter(|x| {
                x.file_name()
                    .unwrap()
                    .to_string_lossy()
                    .contains(".rwpass-backup-")
            })
            .collect();
        assert_eq!(backups.len(), 1);
        assert_eq!(storage::read(&backups[0]).unwrap(), original);
        assert_eq!(
            replace_cache(&path, b"new bytes", Some(&baseline))
                .unwrap_err()
                .code,
            "conflict"
        );
        assert_eq!(storage::read(&path).unwrap(), damaged);
        assert_eq!(std::fs::read_dir(dir.path()).unwrap().count(), 2);
    }
}
#[cfg(test)]
#[path = "sync_tests.rs"]
mod transport_tests;
