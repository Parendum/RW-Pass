//! Real loopback SSH/SFTP tests with deterministic server-side failures.
//! The checked-in private key is public test material, never an identity to deploy.
use super::*;
use russh::server::{self, Auth, ChannelOpenHandle, Msg, Server as _, Session};
use russh::{Channel, ChannelId};
use russh_sftp::protocol::{Attrs, Data, File, Handle, Name, Status, Version};
use std::collections::{HashMap, HashSet};
use std::net::SocketAddr;
use std::path::PathBuf;
use std::thread;

const TEST_KEY: &str = include_str!("../tests/fixtures/sftp_test_only_ed25519");
const REMOTE: &str = "/test-vault.kdbx";
const ORIGINAL: &[u8] = include_bytes!("../tests/fixtures/test_db_with_password.kdbx");
#[derive(Clone, Copy, PartialEq, Eq, Default, Debug)]
enum Fault {
    #[default]
    None,
    BackupWrite,
    TempWrite,
    CorruptTemp,
    Rename,
    ExternalEdit,
    NoAtomic,
    BackupFsync,
    TempFsync,
    BackupClose,
    TempClose,
    PublishedEdit,
    PublishedDelete,
    PublishedRead,
    RenameReplyFailure,
    LockPermission,
    BackupList,
    BackupRemove,
    BackupPartialList,
    BackupDirectoryClose,
    BackupChanged,
}
#[derive(Default)]
struct Shared {
    files: HashMap<String, Vec<u8>>,
    directories: HashSet<String>,
    fault: Fault,
    password_attempts: usize,
    publickey_attempts: usize,
    authorized_public_key: Option<russh::keys::PublicKey>,
    metadata_failure: Option<PathBuf>,
    published: bool,
    closed: HashSet<String>,
    attrs: HashMap<String, FileAttributes>,
    deleted_backups: Vec<String>,
    verified: bool,
    on_read: Option<Box<dyn FnOnce() + Send>>,
}
impl Shared {
    fn after_publish(&mut self, path: &str) -> std::result::Result<(), StatusCode> {
        self.published = true;
        match self.fault {
            Fault::PublishedEdit => {
                self.files
                    .insert(path.into(), b"independent post-publish edit".to_vec());
            }
            Fault::PublishedDelete => {
                self.files.remove(path);
            }
            Fault::RenameReplyFailure => return Err(StatusCode::Failure),
            _ => (),
        }
        Ok(())
    }
}
struct TestServer {
    port: u16,
    pin: String,
    data: Arc<Mutex<Shared>>,
    stop: server::RunningServerHandle,
    thread: Option<thread::JoinHandle<()>>,
}
impl TestServer {
    fn start() -> Self {
        let data = Arc::new(Mutex::new(Shared::default()));
        let key = russh::keys::PrivateKey::from_openssh(TEST_KEY).unwrap();
        let pin = key.public_key().fingerprint(HashAlg::Sha256).to_string();
        let (tx, rx) = std::sync::mpsc::channel();
        let shared = data.clone();
        let thread = thread::spawn(move || {
            tokio::runtime::Builder::new_current_thread()
                .enable_all()
                .build()
                .unwrap()
                .block_on(async {
                    let socket = tokio::net::TcpListener::bind(("127.0.0.1", 0))
                        .await
                        .unwrap();
                    let port = socket.local_addr().unwrap().port();
                    let config = server::Config {
                        keys: vec![key],
                        auth_rejection_time: Duration::ZERO,
                        auth_rejection_time_initial: Some(Duration::ZERO),
                        inactivity_timeout: Some(Duration::from_secs(10)),
                        ..Default::default()
                    };
                    let mut ssh = SshServer { data: shared };
                    let running = ssh.run_on_socket(Arc::new(config), &socket);
                    tx.send((port, running.handle())).unwrap();
                    running.await.unwrap();
                });
        });
        let (port, stop) = rx.recv_timeout(Duration::from_secs(10)).unwrap();
        Self {
            port,
            pin,
            data,
            stop,
            thread: Some(thread),
        }
    }
    fn config(&self) -> Config {
        Config {
            host: "127.0.0.1".into(),
            port: self.port,
            username: "test-user".into(),
            auth_method: None,
            managed_key_directory: None,
            password: Some("test-only-password".into()),
            private_key_path: None,
            private_key_passphrase: None,
            remote_path: REMOTE.into(),
            host_key_sha256: self.pin.clone(),
            backup_count: 10,
        }
    }
    fn reset(&self, fault: Fault) {
        let mut data = self.data.lock().unwrap();
        data.files.clear();
        data.directories.clear();
        data.files.insert(REMOTE.into(), ORIGINAL.to_vec());
        data.fault = fault;
        data.published = false;
        data.closed.clear();
        data.attrs.clear();
        data.deleted_backups.clear();
        data.verified = false;
    }
}
impl Drop for TestServer {
    fn drop(&mut self) {
        self.stop.shutdown("test complete".into());
        self.thread.take().unwrap().join().unwrap();
    }
}
struct SshServer {
    data: Arc<Mutex<Shared>>,
}
impl server::Server for SshServer {
    type Handler = SshHandler;
    fn new_client(&mut self, _: Option<SocketAddr>) -> Self::Handler {
        SshHandler {
            data: self.data.clone(),
            channels: HashMap::new(),
        }
    }
}
struct SshHandler {
    data: Arc<Mutex<Shared>>,
    channels: HashMap<ChannelId, Channel<Msg>>,
}
impl server::Handler for SshHandler {
    type Error = russh::Error;
    async fn auth_password(
        &mut self,
        user: &str,
        password: &str,
    ) -> std::result::Result<Auth, Self::Error> {
        self.data.lock().unwrap().password_attempts += 1;
        Ok(if user == "test-user" && password == "test-only-password" {
            Auth::Accept
        } else {
            Auth::reject()
        })
    }
    async fn auth_publickey(
        &mut self,
        user: &str,
        key: &russh::keys::PublicKey,
    ) -> std::result::Result<Auth, Self::Error> {
        let mut data = self.data.lock().unwrap();
        data.publickey_attempts += 1;
        let accepted = data.authorized_public_key.clone().unwrap_or_else(|| {
            russh::keys::PrivateKey::from_openssh(TEST_KEY)
                .unwrap()
                .public_key()
                .clone()
        });
        Ok(
            if user == "test-user" && key.key_data() == accepted.key_data() {
                Auth::Accept
            } else {
                Auth::reject()
            },
        )
    }
    async fn channel_open_session(
        &mut self,
        channel: Channel<Msg>,
        reply: ChannelOpenHandle,
        _: &mut Session,
    ) -> std::result::Result<(), Self::Error> {
        self.channels.insert(channel.id(), channel);
        reply.accept().await;
        Ok(())
    }
    async fn subsystem_request(
        &mut self,
        id: ChannelId,
        name: &str,
        session: &mut Session,
    ) -> std::result::Result<(), Self::Error> {
        if name != "sftp" {
            session.channel_failure(id)?;
            return Ok(());
        }
        session.channel_success(id)?;
        let channel = self.channels.remove(&id).unwrap();
        let sftp = SftpHandler {
            data: self.data.clone(),
            read_directories: HashSet::new(),
            stat_counts: HashMap::new(),
        };
        tokio::spawn(async move {
            russh_sftp::server::run(channel.into_stream(), sftp).await;
        });
        Ok(())
    }
}
struct SftpHandler {
    data: Arc<Mutex<Shared>>,
    read_directories: HashSet<String>,
    stat_counts: HashMap<String, usize>,
}
fn success(id: u32) -> Status {
    Status {
        id,
        status_code: StatusCode::Ok,
        error_message: String::new(),
        language_tag: String::new(),
    }
}
impl russh_sftp::server::Handler for SftpHandler {
    type Error = StatusCode;
    fn unimplemented(&self) -> Self::Error {
        StatusCode::OpUnsupported
    }
    async fn init(
        &mut self,
        _: u32,
        _: HashMap<String, String>,
    ) -> std::result::Result<Version, Self::Error> {
        let mut version = Version::new();
        if self.data.lock().unwrap().fault != Fault::NoAtomic {
            version
                .extensions
                .insert("posix-rename@openssh.com".into(), "1".into());
        }
        version
            .extensions
            .insert("fsync@openssh.com".into(), "1".into());
        Ok(version)
    }
    async fn open(
        &mut self,
        id: u32,
        path: String,
        flags: OpenFlags,
        _: FileAttributes,
    ) -> std::result::Result<Handle, Self::Error> {
        let mut data = self.data.lock().unwrap();
        if data.published && data.fault == Fault::PublishedRead && path == REMOTE {
            return Err(StatusCode::Failure);
        }
        if flags.contains(OpenFlags::CREATE) {
            if flags.contains(OpenFlags::EXCLUDE) && data.files.contains_key(&path) {
                return Err(StatusCode::Failure);
            }
            data.files.entry(path.clone()).or_default();
        } else if !data.files.contains_key(&path) {
            return Err(StatusCode::NoSuchFile);
        }
        Ok(Handle { id, handle: path })
    }
    async fn close(&mut self, id: u32, path: String) -> std::result::Result<Status, Self::Error> {
        let mut data = self.data.lock().unwrap();
        data.closed.insert(path.clone());
        if path.starts_with("directory:") && data.fault == Fault::BackupDirectoryClose {
            return Err(StatusCode::Failure);
        }
        if (data.fault == Fault::BackupClose && path.contains(".rwpass-backup-"))
            || (data.fault == Fault::TempClose && path.ends_with(".tmp"))
        {
            return Err(StatusCode::Failure);
        }
        Ok(success(id))
    }
    async fn read(
        &mut self,
        id: u32,
        path: String,
        offset: u64,
        len: u32,
    ) -> std::result::Result<Data, Self::Error> {
        let mut shared = self.data.lock().unwrap();
        if let Some(on_read) = shared.on_read.take() {
            on_read();
        }
        if shared.published && path == REMOTE {
            shared.verified = true;
        }
        let data = shared.files.get(&path).ok_or(StatusCode::NoSuchFile)?;
        let start = offset as usize;
        if start >= data.len() {
            return Err(StatusCode::Eof);
        }
        let end = (start + len as usize).min(data.len());
        let mut data = data[start..end].to_vec();
        if shared.fault == Fault::CorruptTemp && path.ends_with(".tmp") {
            data[0] ^= 1;
        }
        Ok(Data { id, data })
    }
    async fn write(
        &mut self,
        id: u32,
        path: String,
        offset: u64,
        bytes: Vec<u8>,
    ) -> std::result::Result<Status, Self::Error> {
        let mut shared = self.data.lock().unwrap();
        let fail = (shared.fault == Fault::BackupWrite && path.contains(".rwpass-backup-"))
            || (shared.fault == Fault::TempWrite && path.ends_with(".tmp"));
        let data = shared.files.get_mut(&path).ok_or(StatusCode::NoSuchFile)?;
        let start = offset as usize;
        let bytes = if fail {
            &bytes[..bytes.len() / 2]
        } else {
            &bytes[..]
        };
        data.resize(data.len().max(start + bytes.len()), 0);
        data[start..start + bytes.len()].copy_from_slice(bytes);
        if shared.fault == Fault::ExternalEdit && path.ends_with(".tmp") {
            shared.files.insert(
                REMOTE.into(),
                b"independent external encrypted edit".to_vec(),
            );
        }
        if fail {
            Err(StatusCode::Failure)
        } else {
            Ok(success(id))
        }
    }
    async fn mkdir(
        &mut self,
        id: u32,
        path: String,
        _: FileAttributes,
    ) -> std::result::Result<Status, Self::Error> {
        if self.data.lock().unwrap().fault == Fault::LockPermission {
            return Err(StatusCode::PermissionDenied);
        }
        if !self.data.lock().unwrap().directories.insert(path) {
            return Err(StatusCode::Failure);
        }
        Ok(success(id))
    }
    async fn rmdir(&mut self, id: u32, path: String) -> std::result::Result<Status, Self::Error> {
        self.data.lock().unwrap().directories.remove(&path);
        Ok(success(id))
    }
    async fn opendir(&mut self, id: u32, path: String) -> std::result::Result<Handle, Self::Error> {
        if self.data.lock().unwrap().fault == Fault::BackupList {
            return Err(StatusCode::PermissionDenied);
        }
        Ok(Handle {
            id,
            handle: format!("directory:{path}"),
        })
    }
    async fn readdir(&mut self, id: u32, handle: String) -> std::result::Result<Name, Self::Error> {
        if !self.read_directories.insert(handle) {
            if self.data.lock().unwrap().fault == Fault::BackupPartialList {
                return Err(StatusCode::Failure);
            }
            return Err(StatusCode::Eof);
        }
        let data = self.data.lock().unwrap();
        Ok(Name {
            id,
            files: data
                .files
                .keys()
                .map(|path| File::dummy(path.trim_start_matches('/')))
                .collect(),
        })
    }
    async fn lstat(&mut self, id: u32, path: String) -> std::result::Result<Attrs, Self::Error> {
        let data = self.data.lock().unwrap();
        let bytes = data.files.get(&path).ok_or(StatusCode::NoSuchFile)?;
        let count = self.stat_counts.entry(path.clone()).or_default();
        *count += 1;
        let mut attrs = data.attrs.get(&path).cloned().unwrap_or(FileAttributes {
            permissions: Some(0o100600),
            size: Some(bytes.len() as u64),
            mtime: Some(2000),
            atime: Some(2000),
            ..Default::default()
        });
        if *count > 1 && data.fault == Fault::BackupChanged {
            attrs.size = attrs.size.map(|size| size + 1);
        }
        Ok(Attrs { id, attrs })
    }
    async fn remove(&mut self, id: u32, path: String) -> std::result::Result<Status, Self::Error> {
        let mut data = self.data.lock().unwrap();
        if path.contains(".rwpass-backup-") {
            assert!(
                data.published && data.verified,
                "cleanup before verified publication"
            );
            if data.fault == Fault::BackupRemove {
                return Err(StatusCode::PermissionDenied);
            }
            data.deleted_backups.push(path.clone());
        }
        data.files.remove(&path);
        Ok(success(id))
    }
    async fn rename(
        &mut self,
        id: u32,
        from: String,
        to: String,
    ) -> std::result::Result<Status, Self::Error> {
        let mut shared = self.data.lock().unwrap();
        if shared.files.contains_key(&to) {
            return Err(StatusCode::Failure);
        }
        let bytes = shared.files.remove(&from).ok_or(StatusCode::NoSuchFile)?;
        shared.files.insert(to.clone(), bytes);
        shared.after_publish(&to)?;
        Ok(success(id))
    }
    async fn extended(
        &mut self,
        id: u32,
        request: String,
        data: Vec<u8>,
    ) -> std::result::Result<Packet, Self::Error> {
        if request == "fsync@openssh.com" {
            let shared = self.data.lock().unwrap();
            let path = std::str::from_utf8(&data[4..]).unwrap();
            if (shared.fault == Fault::BackupFsync && path.contains(".rwpass-backup-"))
                || (shared.fault == Fault::TempFsync && path.ends_with(".tmp"))
            {
                return Err(StatusCode::Failure);
            }
            return Ok(Packet::Status(success(id)));
        }
        if request != "posix-rename@openssh.com" {
            return Err(StatusCode::OpUnsupported);
        }
        let mut shared = self.data.lock().unwrap();
        if shared.fault == Fault::Rename {
            return Err(StatusCode::Failure);
        }
        let mut input = data.as_slice();
        let mut next = || {
            let n = u32::from_be_bytes(input[..4].try_into().unwrap()) as usize;
            let path = String::from_utf8(input[4..4 + n].to_vec()).unwrap();
            input = &input[4 + n..];
            path
        };
        let from = next();
        let to = next();
        let bytes = shared.files.remove(&from).ok_or(StatusCode::NoSuchFile)?;
        shared.files.insert(to.clone(), bytes);
        shared.after_publish(&to)?;
        if let Some(path) = &shared.metadata_failure {
            std::fs::remove_file(path).unwrap();
            std::fs::create_dir(path).unwrap();
        }
        Ok(Packet::Status(success(id)))
    }
}

#[test]
fn password_and_private_key_authentication_and_pinning_use_real_ssh() {
    let server = TestServer::start();
    server.reset(Fault::None);
    let mut cfg = server.config();
    run(async {
        let (_ssh, s, _, _) = session(&cfg).await?;
        assert_eq!(read_remote(&s, REMOTE).await?.unwrap(), ORIGINAL);
        Ok(())
    })
    .unwrap();
    assert_eq!(server.data.lock().unwrap().password_attempts, 1);
    cfg.password = Some("wrong-password".into());
    assert_eq!(
        run(session(&cfg)).err().unwrap().code,
        "authentication_failed"
    );
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("test-only-key");
    std::fs::write(&path, TEST_KEY).unwrap();
    cfg.password = None;
    cfg.private_key_path = Some(path.to_str().unwrap().into());
    run(async {
        let (_ssh, s, _, _) = session(&cfg).await?;
        assert_eq!(read_remote(&s, REMOTE).await?.unwrap(), ORIGINAL);
        Ok(())
    })
    .unwrap();
    assert_eq!(server.data.lock().unwrap().publickey_attempts, 1);
    cfg.username = "wrong-user".into();
    assert_eq!(
        run(session(&cfg)).err().unwrap().code,
        "authentication_failed"
    );
    let counts = {
        let data = server.data.lock().unwrap();
        (data.password_attempts, data.publickey_attempts)
    };
    cfg.host_key_sha256 = "SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA".into();
    assert_eq!(run(session(&cfg)).err().unwrap().code, "host_key_changed");
    let data = server.data.lock().unwrap();
    assert_eq!(
        (data.password_attempts, data.publickey_attempts),
        counts,
        "pin rejection must precede any authentication"
    );
}

#[test]
fn managed_key_authenticates_real_sftp_and_never_falls_back_to_password() {
    let server = TestServer::start();
    server.reset(Fault::None);
    let temporary = tempfile::tempdir().unwrap();
    let directory = temporary.path().join("ssh");
    let identity = ssh_identity::ensure(&json!({"directory":directory})).unwrap();
    let public =
        russh::keys::PublicKey::from_openssh(identity["public_key"].as_str().unwrap()).unwrap();
    server.data.lock().unwrap().authorized_public_key = Some(public);
    let mut config = server.config();
    config.auth_method = Some("managed_key".into());
    config.managed_key_directory = Some(directory.to_str().unwrap().into());
    config.private_key_path = Some("nonexistent external key deliberately ignored".into());
    run(async {
        let (_ssh, sftp, _, _) = session(&config).await?;
        assert_eq!(read_remote(&sftp, REMOTE).await?.unwrap(), ORIGINAL);
        Ok(())
    })
    .unwrap();
    {
        let data = server.data.lock().unwrap();
        assert_eq!(data.publickey_attempts, 1);
        assert_eq!(data.password_attempts, 0);
    }
    // A valid password is deliberately still present, but failed managed auth
    // must not select it when this independent public key is unauthorized.
    server.data.lock().unwrap().authorized_public_key = None;
    assert_eq!(
        run(session(&config)).err().unwrap().code,
        "authentication_failed"
    );
    assert_eq!(server.data.lock().unwrap().password_attempts, 0);
    config.host_key_sha256 = "SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA".into();
    let attempts = server.data.lock().unwrap().publickey_attempts;
    assert_eq!(
        run(session(&config)).err().unwrap().code,
        "host_key_changed"
    );
    assert_eq!(server.data.lock().unwrap().publickey_attempts, attempts);
}

#[test]
fn explicit_auth_modes_fail_closed_and_legacy_selection_remains_compatible() {
    let server = TestServer::start();
    server.reset(Fault::None);
    let temporary = tempfile::tempdir().unwrap();
    let external = temporary.path().join("external-key");
    std::fs::write(&external, TEST_KEY).unwrap();
    let mut config = server.config();
    assert_eq!(config.auth_mode().unwrap(), AuthMode::Password);
    config.private_key_path = Some(external.to_str().unwrap().into());
    assert_eq!(config.auth_mode().unwrap(), AuthMode::PrivateKey);
    config.auth_method = Some("password".into());
    config.password = Some("wrong password".into());
    assert_eq!(
        run(session(&config)).err().unwrap().code,
        "authentication_failed"
    );
    assert_eq!(server.data.lock().unwrap().publickey_attempts, 0);
    config.password = Some("test-only-password".into());
    run(async {
        session(&config).await?;
        Ok(())
    })
    .unwrap();
    config.auth_method = Some("private_key".into());
    config.password = Some("wrong password".into());
    run(async {
        session(&config).await?;
        Ok(())
    })
    .unwrap();
    let counts = {
        let data = server.data.lock().unwrap();
        (data.password_attempts, data.publickey_attempts)
    };
    config.private_key_path = Some("missing-private-key".into());
    config.password = Some("test-only-password".into());
    assert_eq!(run(session(&config)).err().unwrap().code, "key_failed");
    config.auth_method = Some("managed_key".into());
    let missing = temporary.path().join("missing-managed");
    config.managed_key_directory = Some(missing.to_str().unwrap().into());
    assert_eq!(
        run(session(&config)).err().unwrap().code,
        "managed_key_missing"
    );
    assert!(!missing.exists());
    config.auth_method = Some("invalid".into());
    assert_eq!(run(session(&config)).err().unwrap().code, "invalid_request");
    let data = server.data.lock().unwrap();
    assert_eq!((data.password_attempts, data.publickey_attempts), counts);
    for mode in [json!(null), json!(1), json!("invalid"), json!("")] {
        assert_eq!(
            Config::parse(
                &json!({"config":{"host":"127.0.0.1","username":"test","auth_method":mode}})
            )
            .err()
            .unwrap()
            .code,
            "invalid_request"
        );
    }
}

#[test]
fn failed_partial_uploads_backups_and_renames_preserve_remote_original() {
    let server = TestServer::start();
    let cfg = server.config();
    let expected = storage::hash(ORIGINAL);
    let uploaded = vec![0xa5; 100_000];
    for fault in [
        Fault::BackupWrite,
        Fault::TempWrite,
        Fault::CorruptTemp,
        Fault::Rename,
        Fault::ExternalEdit,
        Fault::NoAtomic,
    ] {
        server.reset(fault);
        let error = run(async {
            let (_ssh, s, atomic, fsync) = session(&cfg).await?;
            write_remote(&s, &cfg, &uploaded, Some(&expected), atomic, fsync).await
        })
        .unwrap_err();
        let data = server.data.lock().unwrap();
        if fault == Fault::ExternalEdit {
            assert_eq!(error.code, "conflict");
            assert_eq!(data.files[REMOTE], b"independent external encrypted edit");
        } else {
            assert_eq!(data.files[REMOTE], ORIGINAL, "{fault:?}: {error:?}");
        }
        assert!(
            data.directories.is_empty(),
            "{fault:?}: save lock must be cleaned on ordinary errors"
        );
        assert!(
            !data.files.keys().any(|p| p.ends_with(".tmp")),
            "{fault:?}: partial temp removed"
        );
        if !matches!(fault, Fault::BackupWrite | Fault::NoAtomic) {
            assert!(
                data.files
                    .iter()
                    .any(|(p, b)| p.contains(".rwpass-backup-") && b == ORIGINAL),
                "{fault:?}: previous remote snapshot retained"
            );
        }
    }
    server.reset(Fault::None);
    run(async {
        let (_ssh, s, atomic, fsync) = session(&cfg).await?;
        write_remote(&s, &cfg, &uploaded, Some(&expected), atomic, fsync).await
    })
    .unwrap();
    assert_eq!(server.data.lock().unwrap().files[REMOTE], uploaded);
}

#[test]
fn transfer_cannot_update_a_reopened_vault_even_at_the_same_path() {
    let server = TestServer::start();
    server.reset(Fault::None);
    let cfg = server.config();
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("local.kdbx");
    std::fs::write(&path, ORIGINAL).unwrap();
    save_meta(&path, &cfg, &storage::hash(ORIGINAL)).unwrap();
    let open = json!({"path":path,"password":"demopass"});
    let vault = Vault::open(&open).unwrap();
    let request = json!({"cache_path":path,"session_id":vault.session_id.to_string(),"config":{
        "host":cfg.host,"port":cfg.port,"username":cfg.username,
        "password":cfg.password,"remote_path":cfg.remote_path,"host_key_sha256":cfg.host_key_sha256
    }});
    let remote = vault.encode().unwrap();
    let state = Arc::new(Mutex::new(Some(vault)));
    let reopened = Vault::open(&open).unwrap();
    let new_session = reopened.session_id;
    {
        let state = state.clone();
        let mut data = server.data.lock().unwrap();
        data.files.insert(REMOTE.into(), remote);
        data.on_read = Some(Box::new(move || {
            // The server is still handling the read. The vault mutex must be free.
            *state.try_lock().unwrap() = Some(reopened);
        }));
    }
    assert_eq!(synchronize(&request, &state).unwrap_err().code, "conflict");
    assert_eq!(
        state.lock().unwrap().as_ref().unwrap().session_id,
        new_session
    );
    assert_eq!(storage::read(&path).unwrap(), ORIGINAL);
    assert_eq!(
        metadata(&path, &cfg).unwrap().unwrap().base_hash,
        storage::hash(ORIGINAL)
    );
    // A queued request belonging to the old unlock must also fail before SSH.
    let attempts = server.data.lock().unwrap().password_attempts;
    assert_eq!(synchronize(&request, &state).unwrap_err().code, "conflict");
    assert_eq!(server.data.lock().unwrap().password_attempts, attempts);
}

#[test]
fn upload_completed_before_metadata_failure_can_be_retried_safely() {
    let server = TestServer::start();
    server.reset(Fault::None);
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("local.kdbx");
    std::fs::write(&path, ORIGINAL).unwrap();
    let mut vault = Vault::open(&json!({"path":path,"password":"demopass"})).unwrap();
    let cfg = server.config();
    // Establish the baseline without uploading.
    save_meta(&path, &cfg, &storage::hash(ORIGINAL)).unwrap();
    vault
        .upsert(&json!({"title":"Offline changes","password":"new private test value"}))
        .unwrap();
    let metadata_path = storage::sidecar(&path, ".rwpass-sync.json");
    // The server replaces metadata with a directory after the remote rename.
    // Simulate a metadata destination suddenly becoming unwritable/unavailable.
    server.data.lock().unwrap().metadata_failure = Some(metadata_path.clone());
    let request = json!({"cache_path":path,"config":{
        "host":cfg.host,"port":cfg.port,"username":cfg.username,
        "password":cfg.password,"remote_path":cfg.remote_path,"host_key_sha256":cfg.host_key_sha256
    }});
    let state = Mutex::new(Some(vault));
    let result = synchronize(&request, &state);
    assert!(result.is_err());
    assert!(
        !state.lock().unwrap().as_ref().unwrap().dirty,
        "local changes must already be saved before network"
    );
    assert_eq!(
        server.data.lock().unwrap().files[REMOTE],
        storage::read(&path).unwrap()
    );
    std::fs::remove_dir(&metadata_path).unwrap();
    server.data.lock().unwrap().metadata_failure = None;
    assert_eq!(synchronize(&request, &state).unwrap()["state"], "unchanged");
    assert_eq!(
        metadata(&path, &cfg).unwrap().unwrap().base_hash,
        state.lock().unwrap().as_ref().unwrap().disk_hash
    );
}

#[test]
fn corrupt_download_preserves_active_vault_and_locked_cache_recovery_copy() {
    let server = TestServer::start();
    server.reset(Fault::None);
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("cached.kdbx");
    std::fs::write(&path, ORIGINAL).unwrap();
    let vault = Vault::open(&json!({"path":path,"password":"demopass"})).unwrap();
    let cfg = server.config();
    save_meta(&path, &cfg, &storage::hash(ORIGINAL)).unwrap();
    let request = json!({"cache_path":path,"config":{
        "host":cfg.host,"port":cfg.port,"username":cfg.username,
        "password":cfg.password,"remote_path":cfg.remote_path,"host_key_sha256":cfg.host_key_sha256
    }});
    let damaged = ORIGINAL[..24].to_vec();
    server
        .data
        .lock()
        .unwrap()
        .files
        .insert(REMOTE.into(), damaged.clone());
    let old_meta = storage::read(&storage::sidecar(&path, ".rwpass-sync.json")).unwrap();
    let state = Mutex::new(Some(vault));
    assert_eq!(
        download(&request, &state).unwrap_err().code,
        "unlock_failed"
    );
    assert_eq!(storage::read(&path).unwrap(), ORIGINAL);
    let vault = state.into_inner().unwrap().unwrap();
    assert_eq!(vault.disk_hash, storage::hash(ORIGINAL));
    assert_eq!(
        storage::read(&storage::sidecar(&path, ".rwpass-sync.json")).unwrap(),
        old_meta
    );
    // Locked download cannot authenticate bytes, but must retain the only known
    // good encrypted copy so a corrupt remote does not make it unrecoverable.
    download(&request, &Mutex::new(None)).unwrap();
    assert_eq!(storage::read(&path).unwrap(), damaged);
    let backups: Vec<_> = std::fs::read_dir(dir.path())
        .unwrap()
        .map(|entry| entry.unwrap().path())
        .filter(|p| {
            p.file_name()
                .unwrap()
                .to_string_lossy()
                .contains(".rwpass-backup-")
        })
        .collect();
    assert_eq!(backups.len(), 1);
    let recovered = Vault::open(&json!({"path":backups[0],"password":"demopass"})).unwrap();
    assert_eq!(recovered.disk_hash, storage::hash(ORIGINAL));
    assert_eq!(recovered.db, vault.db);
}

#[test]
fn backup_and_upload_failures_close_handles_and_never_publish() {
    let server = TestServer::start();
    let cfg = server.config();
    let expected = storage::hash(ORIGINAL);
    for fault in [
        Fault::BackupWrite,
        Fault::TempWrite,
        Fault::BackupFsync,
        Fault::TempFsync,
        Fault::BackupClose,
        Fault::TempClose,
    ] {
        server.reset(fault);
        run(async {
            let (_ssh, s, atomic, fsync) = session(&cfg).await?;
            write_remote(
                &s,
                &cfg,
                b"encrypted test upload",
                Some(&expected),
                atomic,
                fsync,
            )
            .await
        })
        .unwrap_err();
        let data = server.data.lock().unwrap();
        assert_eq!(data.files[REMOTE], ORIGINAL, "{fault:?}");
        assert!(!data.published, "{fault:?}");
        assert!(data.directories.is_empty());
        let backup_failure = matches!(
            fault,
            Fault::BackupWrite | Fault::BackupFsync | Fault::BackupClose
        );
        assert!(
            data.closed.iter().any(|p| if backup_failure {
                p.contains(".rwpass-backup-")
            } else {
                p.ends_with(".tmp")
            }),
            "{fault:?}: close must be attempted on failed writer"
        );
    }
}

#[test]
fn remote_save_lock_contention_does_not_touch_other_writers_lock_or_vault() {
    let server = TestServer::start();
    server.reset(Fault::None);
    let cfg = server.config();
    let lock = format!("{REMOTE}.rwpass.lock");
    server.data.lock().unwrap().directories.insert(lock.clone());
    let error = run(async {
        let (_ssh, s, atomic, fsync) = session(&cfg).await?;
        write_remote(
            &s,
            &cfg,
            b"new data",
            Some(&storage::hash(ORIGINAL)),
            atomic,
            fsync,
        )
        .await
    })
    .unwrap_err();
    assert_eq!(error.code, "remote_busy");
    let data = server.data.lock().unwrap();
    assert!(data.directories.contains(&lock));
    assert_eq!(data.files.len(), 1);
    assert_eq!(data.files[REMOTE], ORIGINAL);
}

#[test]
fn publication_must_be_confirmed_before_advancing_sync_baseline() {
    let server = TestServer::start();
    for fault in [
        Fault::PublishedEdit,
        Fault::PublishedDelete,
        Fault::PublishedRead,
        Fault::RenameReplyFailure,
    ] {
        server.reset(fault);
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("local.kdbx");
        std::fs::write(&path, ORIGINAL).unwrap();
        let mut vault = Vault::open(&json!({"path":path,"password":"demopass"})).unwrap();
        let cfg = server.config();
        save_meta(&path, &cfg, &storage::hash(ORIGINAL)).unwrap();
        let meta_before = storage::read(&storage::sidecar(&path, ".rwpass-sync.json")).unwrap();
        vault
            .upsert(&json!({"title":"Offline edit","password":"test-only-secret"}))
            .unwrap();
        vault.save().unwrap();
        let local_before = storage::read(&path).unwrap();
        let request = json!({"cache_path":path,"config":{
            "host":cfg.host,"port":cfg.port,"username":cfg.username,
            "password":cfg.password,"remote_path":cfg.remote_path,"host_key_sha256":cfg.host_key_sha256
        }});
        let state = Mutex::new(Some(vault));
        let error = synchronize(&request, &state).unwrap_err();
        assert_eq!(
            error.code,
            match fault {
                Fault::PublishedEdit | Fault::PublishedDelete => "conflict",
                Fault::PublishedRead => "sync_unconfirmed",
                _ => "sftp_error",
            },
            "{fault:?}"
        );
        assert_eq!(storage::read(&path).unwrap(), local_before);
        assert!(!state.lock().unwrap().as_ref().unwrap().dirty);
        assert_eq!(
            storage::read(&storage::sidecar(&path, ".rwpass-sync.json")).unwrap(),
            meta_before
        );
        {
            let data = server.data.lock().unwrap();
            assert!(data.directories.is_empty());
            assert!(!data.files.keys().any(|p| p.ends_with(".tmp")));
            assert!(data
                .files
                .iter()
                .any(|(p, b)| p.contains(".rwpass-backup-") && b == ORIGINAL));
            match fault {
                Fault::PublishedEdit => {
                    assert_eq!(data.files[REMOTE], b"independent post-publish edit")
                }
                Fault::PublishedDelete => assert!(!data.files.contains_key(REMOTE)),
                _ => assert_eq!(data.files[REMOTE], local_before),
            }
        }
        // An ambiguous acknowledgement or failed readback must be recoverable
        // by comparison, not an unconditional re-upload/rollback of the target.
        if matches!(fault, Fault::PublishedRead | Fault::RenameReplyFailure) {
            server.data.lock().unwrap().fault = Fault::None;
            assert_eq!(synchronize(&request, &state).unwrap()["state"], "unchanged");
            assert_eq!(
                metadata(&path, &cfg).unwrap().unwrap().base_hash,
                storage::hash(&local_before)
            );
        }
    }
}

#[test]
fn first_upload_also_requires_readback_of_published_path() {
    let server = TestServer::start();
    let cfg = server.config();
    for fault in [
        Fault::None,
        Fault::PublishedEdit,
        Fault::PublishedDelete,
        Fault::PublishedRead,
    ] {
        server.reset(fault);
        server.data.lock().unwrap().files.clear();
        let result = run(async {
            let (_ssh, s, atomic, fsync) = session(&cfg).await?;
            write_remote(&s, &cfg, b"first encrypted upload", None, atomic, fsync).await
        });
        if fault == Fault::None {
            result.unwrap();
        } else {
            assert!(result.is_err(), "{fault:?}");
        }
        let data = server.data.lock().unwrap();
        assert!(data.directories.is_empty());
        assert!(!data.files.keys().any(|p| p.ends_with(".tmp")));
    }
}

#[test]
fn remote_lock_permission_failure_is_not_reported_as_another_writer() {
    let server = TestServer::start();
    server.reset(Fault::LockPermission);
    let cfg = server.config();
    let error = run(async {
        let (_ssh, s, atomic, fsync) = session(&cfg).await?;
        write_remote(
            &s,
            &cfg,
            b"new data",
            Some(&storage::hash(ORIGINAL)),
            atomic,
            fsync,
        )
        .await
    })
    .unwrap_err();
    assert_eq!(error.code, "sftp_error");
    let data = server.data.lock().unwrap();
    assert!(data.directories.is_empty());
    assert_eq!(data.files.len(), 1);
    assert_eq!(data.files[REMOTE], ORIGINAL);
}

fn old_backup(index: u128) -> String {
    format!(
        "{REMOTE}.rwpass-backup-{}.kdbx",
        uuid::Uuid::from_u128(index)
    )
}
fn seed_backups(server: &TestServer, count: u128) {
    let mut data = server.data.lock().unwrap();
    for index in 1..=count {
        let path = old_backup(index);
        data.files.insert(path.clone(), ORIGINAL.to_vec());
        data.attrs.insert(
            path,
            FileAttributes {
                permissions: Some(0o100600),
                size: Some(ORIGINAL.len() as u64),
                mtime: Some(index as u32),
                atime: Some(index as u32),
                ..Default::default()
            },
        );
    }
}

#[test]
fn backup_rotation_defaults_validation_and_exact_names() {
    let base = json!({"config":{"host":"example", "username":"test"}});
    assert_eq!(Config::parse(&base).unwrap().backup_count, 10);
    for value in [json!(-1), json!(1001), json!("10"), json!(1.5)] {
        let mut request = base.clone();
        request["config"]["backup_count"] = value;
        assert!(Config::parse(&request).is_err());
    }
    let prefix = "vault.kdbx.rwpass-backup-";
    let good = format!("{prefix}{}.kdbx", uuid::Uuid::new_v4());
    assert!(backup_name(&good, prefix));
    for name in [
        format!("../{good}"),
        format!("{good}.tmp"),
        "vault.kdbx.rwpass-backup-not-a-uuid.kdbx".into(),
        format!("other-{good}"),
    ] {
        assert!(!backup_name(&name, prefix));
    }
}

#[test]
fn verified_upload_rotates_only_this_vault_and_keeps_latest_ten() {
    let server = TestServer::start();
    server.reset(Fault::None);
    seed_backups(&server, 12);
    let special = [
        "/other.kdbx.rwpass-backup-00000000-0000-0000-0000-000000000001.kdbx".to_string(),
        format!("{REMOTE}.rwpass-backup-not-a-uuid.kdbx"),
        format!("{REMOTE}.rwpass-backup-{}.kdbx.tmp", uuid::Uuid::new_v4()),
        old_backup(100), // Symlink.
        old_backup(101), // Directory.
    ];
    {
        let mut data = server.data.lock().unwrap();
        for path in &special {
            data.files.insert(path.clone(), b"unrelated".to_vec());
        }
        for (path, mode) in [(&special[3], 0o120777), (&special[4], 0o040700)] {
            data.attrs.insert(
                path.clone(),
                FileAttributes {
                    permissions: Some(mode),
                    ..Default::default()
                },
            );
        }
    }
    let cfg = server.config();
    let warning = run(async {
        let (_ssh, s, atomic, fsync) = session(&cfg).await?;
        write_remote(
            &s,
            &cfg,
            b"new encrypted data",
            Some(&storage::hash(ORIGINAL)),
            atomic,
            fsync,
        )
        .await
    })
    .unwrap();
    assert!(warning.is_none());
    let data = server.data.lock().unwrap();
    assert_eq!(data.deleted_backups.len(), 3);
    for index in 1..=3 {
        assert!(!data.files.contains_key(&old_backup(index)));
    }
    for index in 4..=12 {
        assert!(data.files.contains_key(&old_backup(index)));
    }
    for path in special {
        assert!(data.files.contains_key(&path));
    }
    assert_eq!(data.files[REMOTE], b"new encrypted data");
    assert!(data.directories.is_empty());
}

#[test]
fn configured_one_keeps_new_recovery_copy_even_with_old_server_clock_and_zero_keeps_all() {
    let server = TestServer::start();
    for count in [0, 1, 3] {
        server.reset(Fault::None);
        seed_backups(&server, 12);
        // Make all preexisting backups look newer than the upload's backup.
        for attrs in server.data.lock().unwrap().attrs.values_mut() {
            attrs.mtime = Some(4000);
        }
        let mut cfg = server.config();
        cfg.backup_count = count;
        let warning = run(async {
            let (_ssh, s, atomic, fsync) = session(&cfg).await?;
            write_remote(
                &s,
                &cfg,
                b"next encrypted version",
                Some(&storage::hash(ORIGINAL)),
                atomic,
                fsync,
            )
            .await
        })
        .unwrap();
        assert!(warning.is_none());
        let data = server.data.lock().unwrap();
        let backups: Vec<_> = data
            .files
            .keys()
            .filter(|p| p.contains(".rwpass-backup-"))
            .collect();
        assert_eq!(backups.len(), if count == 0 { 13 } else { count as usize });
        assert!(backups.iter().any(|p| !data.attrs.contains_key(*p)));
    }
}

#[test]
fn failed_or_unconfirmed_uploads_never_rotate_existing_backups() {
    let server = TestServer::start();
    for fault in [
        Fault::BackupWrite,
        Fault::BackupFsync,
        Fault::BackupClose,
        Fault::TempWrite,
        Fault::CorruptTemp,
        Fault::TempFsync,
        Fault::TempClose,
        Fault::Rename,
        Fault::ExternalEdit,
        Fault::PublishedEdit,
        Fault::PublishedDelete,
        Fault::PublishedRead,
        Fault::RenameReplyFailure,
    ] {
        server.reset(fault);
        seed_backups(&server, 12);
        let cfg = server.config();
        assert!(
            run(async {
                let (_ssh, s, atomic, fsync) = session(&cfg).await?;
                write_remote(
                    &s,
                    &cfg,
                    b"new encrypted version",
                    Some(&storage::hash(ORIGINAL)),
                    atomic,
                    fsync,
                )
                .await
            })
            .is_err(),
            "{fault:?}"
        );
        let data = server.data.lock().unwrap();
        assert!(data.deleted_backups.is_empty(), "{fault:?}");
        for index in 1..=12 {
            assert!(data.files.contains_key(&old_backup(index)), "{fault:?}");
        }
    }
}

#[test]
fn cleanup_failure_is_a_warning_after_successful_sync_and_baseline_advances() {
    let server = TestServer::start();
    for fault in [
        Fault::BackupList,
        Fault::BackupRemove,
        Fault::BackupPartialList,
        Fault::BackupDirectoryClose,
        Fault::BackupChanged,
    ] {
        server.reset(fault);
        seed_backups(&server, 12);
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("vault.kdbx");
        std::fs::write(&path, ORIGINAL).unwrap();
        let mut vault = Vault::open(&json!({"path":path,"password":"demopass"})).unwrap();
        let cfg = server.config();
        save_meta(&path, &cfg, &storage::hash(ORIGINAL)).unwrap();
        vault
            .upsert(&json!({"title":"Saved locally", "password":"test-only"}))
            .unwrap();
        let request = json!({"cache_path":path,"config":{
            "host":cfg.host,"port":cfg.port,"username":cfg.username,"password":cfg.password,
            "remote_path":cfg.remote_path,"host_key_sha256":cfg.host_key_sha256
        }});
        let state = Mutex::new(Some(vault));
        let response = synchronize(&request, &state).unwrap();
        assert_eq!(response["state"], "uploaded");
        assert!(response["backup_warning"]
            .as_str()
            .unwrap()
            .contains("uploaded and verified"));
        let bytes = storage::read(&path).unwrap();
        assert_eq!(server.data.lock().unwrap().files[REMOTE], bytes);
        assert_eq!(
            metadata(&path, &cfg).unwrap().unwrap().base_hash,
            storage::hash(&bytes)
        );
        assert_eq!(synchronize(&request, &state).unwrap()["state"], "unchanged");
        assert!(server.data.lock().unwrap().deleted_backups.is_empty());
    }
}

#[test]
fn unknown_backup_metadata_retains_all_and_warns() {
    let server = TestServer::start();
    server.reset(Fault::None);
    seed_backups(&server, 12);
    server
        .data
        .lock()
        .unwrap()
        .attrs
        .get_mut(&old_backup(1))
        .unwrap()
        .mtime = None;
    server
        .data
        .lock()
        .unwrap()
        .attrs
        .get_mut(&old_backup(1))
        .unwrap()
        .atime = None;
    let cfg = server.config();
    let warning = run(async {
        let (_ssh, s, atomic, fsync) = session(&cfg).await?;
        write_remote(
            &s,
            &cfg,
            b"encrypted version",
            Some(&storage::hash(ORIGINAL)),
            atomic,
            fsync,
        )
        .await
    })
    .unwrap();
    assert!(warning.is_some());
    assert!(server.data.lock().unwrap().deleted_backups.is_empty());
}
