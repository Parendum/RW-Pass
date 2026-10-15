//! App-owned SSH identity. Crypto is portable Rust; Unix file access is directory-relative.
use crate::{
    error::{Error, Result},
    vault::required,
};
use russh::keys::{
    ssh_key::{
        private::{Ed25519Keypair, Ed25519PrivateKey},
        LineEnding,
    },
    Algorithm, HashAlg, PrivateKey,
};
use serde_json::{json, Value};
#[cfg(not(unix))]
use std::path::PathBuf;
use std::{
    fs::{File, OpenOptions},
    io::{Read, Write},
    path::Path,
};
use zeroize::Zeroizing;

#[cfg(any(windows, test))]
const FILENAME: &str = "identity_ed25519";
const MAX_KEY_BYTES: u64 = 65536;
fn unsafe_key() -> Error {
    Error::new(
        "managed_key_unsafe",
        "Managed SSH key directory or file is unsafe; no key was changed",
    )
}
fn key_failed() -> Error {
    Error::new(
        "key_failed",
        "Cannot read the existing managed SSH private key; no key was changed",
    )
}
fn missing() -> Error {
    Error::new(
        "managed_key_missing",
        "Create the app SSH key before using managed-key authentication",
    )
}

struct Directory {
    #[cfg(unix)]
    file: File,
    #[cfg(not(unix))]
    path: PathBuf,
}
fn directory(path: &Path, create: bool) -> Result<Directory> {
    if !path.is_absolute()
        || path.file_name().is_none()
        || path
            .components()
            .any(|part| matches!(part, std::path::Component::ParentDir))
    {
        return Err(Error::new(
            "invalid_request",
            "Managed SSH directory must be an absolute application-private path",
        ));
    }
    if create {
        let mut builder = std::fs::DirBuilder::new();
        builder.recursive(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::DirBuilderExt;
            builder.mode(0o700);
        }
        builder.create(path).map_err(|_| unsafe_key())?;
    }
    let metadata = std::fs::symlink_metadata(path).map_err(|error| {
        if error.kind() == std::io::ErrorKind::NotFound {
            missing()
        } else {
            unsafe_key()
        }
    })?;
    if !metadata.is_dir() || metadata.file_type().is_symlink() {
        return Err(unsafe_key());
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::{MetadataExt, OpenOptionsExt};
        let file = OpenOptions::new()
            .read(true)
            .custom_flags(libc::O_DIRECTORY | libc::O_NOFOLLOW | libc::O_CLOEXEC)
            .open(path)
            .map_err(|_| unsafe_key())?;
        let metadata = file.metadata().map_err(|_| unsafe_key())?;
        // SAFETY: geteuid takes no arguments and returns the process identity.
        if metadata.uid() != unsafe { libc::geteuid() } || metadata.mode() & 0o077 != 0 {
            return Err(unsafe_key());
        }
        // Serialize cooperating callers on the opened directory inode. This also
        // prevents another ensure observing the brief hard-link installation stage.
        fs2::FileExt::try_lock_exclusive(&file).map_err(|_| {
            Error::new(
                "managed_key_busy",
                "Cannot lock the managed SSH key directory",
            )
        })?;
        Ok(Directory { file })
    }
    #[cfg(windows)]
    {
        use std::os::windows::fs::MetadataExt;
        if metadata.file_attributes() & 0x400 != 0 {
            return Err(unsafe_key());
        }
        Ok(Directory {
            path: path.to_owned(),
        })
    }
    #[cfg(not(any(unix, windows)))]
    {
        Err(Error::new(
            "unsupported_platform",
            "Managed SSH identities require native application storage",
        ))
    }
}
impl Directory {
    fn read(&self) -> Result<Option<PrivateKey>> {
        #[cfg(unix)]
        let file = {
            use std::os::fd::{AsRawFd, FromRawFd};
            // SAFETY: directory FD is live; filename is a fixed NUL-terminated
            // component; no-follow prevents traversing a malicious key symlink.
            let fd = unsafe {
                libc::openat(
                    self.file.as_raw_fd(),
                    c"identity_ed25519".as_ptr(),
                    libc::O_RDONLY | libc::O_NOFOLLOW | libc::O_CLOEXEC | libc::O_NONBLOCK,
                )
            };
            if fd < 0 {
                let error = std::io::Error::last_os_error();
                return if error.kind() == std::io::ErrorKind::NotFound {
                    Ok(None)
                } else {
                    Err(unsafe_key())
                };
            }
            // SAFETY: openat returned a fresh owned descriptor.
            unsafe { File::from_raw_fd(fd) }
        };
        #[cfg(windows)]
        let file = {
            use std::os::windows::fs::OpenOptionsExt;
            match OpenOptions::new()
                .read(true)
                .custom_flags(0x00200000)
                .open(self.path.join(FILENAME))
            {
                Ok(file) => file,
                Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(None),
                Err(_) => return Err(unsafe_key()),
            }
        };
        #[cfg(not(any(unix, windows)))]
        return Err(unsafe_key());
        #[cfg(any(unix, windows))]
        {
            let metadata = file.metadata().map_err(|_| unsafe_key())?;
            if !metadata.is_file() || metadata.len() > MAX_KEY_BYTES {
                return Err(unsafe_key());
            }
            #[cfg(unix)]
            {
                use std::os::unix::fs::MetadataExt;
                // SAFETY: geteuid takes no arguments.
                if metadata.uid() != unsafe { libc::geteuid() }
                    || metadata.mode() & 0o177 != 0
                    || metadata.nlink() != 1
                {
                    return Err(unsafe_key());
                }
            }
            #[cfg(windows)]
            {
                use std::os::windows::fs::MetadataExt;
                if metadata.file_attributes() & 0x400 != 0 {
                    return Err(unsafe_key());
                }
            }
            let mut bytes = Zeroizing::new(Vec::new());
            file.take(MAX_KEY_BYTES + 1)
                .read_to_end(&mut bytes)
                .map_err(|_| key_failed())?;
            if bytes.len() as u64 > MAX_KEY_BYTES {
                return Err(unsafe_key());
            }
            let key = PrivateKey::from_openssh(&*bytes).map_err(|_| key_failed())?;
            if key.is_encrypted() || key.algorithm() != Algorithm::Ed25519 {
                return Err(key_failed());
            }
            let pair = key.key_data().ed25519().ok_or_else(key_failed)?;
            if Ed25519Keypair::from(pair.private.clone()).public != pair.public {
                return Err(key_failed());
            }
            Ok(Some(key))
        }
    }
    fn install(&self, key: &PrivateKey) -> Result<()> {
        let pem = key.to_openssh(LineEnding::LF).map_err(|_| key_failed())?;
        #[cfg(unix)]
        {
            use std::{
                ffi::CString,
                os::fd::{AsRawFd, FromRawFd},
            };
            struct Temporary<'a> {
                directory: &'a File,
                name: CString,
            }
            impl Drop for Temporary<'_> {
                fn drop(&mut self) {
                    // SAFETY: both descriptors/name remain valid for this scope.
                    unsafe {
                        libc::unlinkat(self.directory.as_raw_fd(), self.name.as_ptr(), 0);
                    }
                }
            }
            let name = CString::new(format!(".rwpass-key-{}.tmp", uuid::Uuid::new_v4()))
                .map_err(|_| unsafe_key())?;
            // SAFETY: fixed safe filename, valid directory; exclusive creation
            // never opens/replaces a preexisting file and uses owner-only mode.
            let fd = unsafe {
                libc::openat(
                    self.file.as_raw_fd(),
                    name.as_ptr(),
                    libc::O_CREAT
                        | libc::O_EXCL
                        | libc::O_WRONLY
                        | libc::O_NOFOLLOW
                        | libc::O_CLOEXEC,
                    0o600,
                )
            };
            if fd < 0 {
                return Err(unsafe_key());
            }
            // Only clean up a file after exclusive creation actually succeeded.
            let temp = Temporary {
                directory: &self.file,
                name,
            };
            // SAFETY: fd is a fresh owned descriptor from openat.
            let mut file = unsafe { File::from_raw_fd(fd) };
            file.write_all(pem.as_bytes()).map_err(|_| key_failed())?;
            file.sync_all().map_err(|_| key_failed())?;
            // SAFETY: valid directory/name pointers. linkat is a no-clobber
            // atomic commit of a complete synced private file, without rename races.
            let result = unsafe {
                libc::linkat(
                    self.file.as_raw_fd(),
                    temp.name.as_ptr(),
                    self.file.as_raw_fd(),
                    c"identity_ed25519".as_ptr(),
                    0,
                )
            };
            if result != 0
                && std::io::Error::last_os_error().kind() != std::io::ErrorKind::AlreadyExists
            {
                return Err(unsafe_key());
            }
            drop(temp);
            self.file.sync_all().map_err(|_| key_failed())?;
            Ok(())
        }
        #[cfg(windows)]
        {
            let mut temp = tempfile::NamedTempFile::new_in(&self.path).map_err(|_| unsafe_key())?;
            temp.write_all(pem.as_bytes()).map_err(|_| key_failed())?;
            temp.as_file().sync_all().map_err(|_| key_failed())?;
            match temp.persist_noclobber(self.path.join(FILENAME)) {
                Ok(_) => Ok(()),
                Err(error) if error.error.kind() == std::io::ErrorKind::AlreadyExists => Ok(()),
                Err(_) => Err(unsafe_key()),
            }
        }
        #[cfg(not(any(unix, windows)))]
        Err(unsafe_key())
    }
}
pub fn load(path: &Path) -> Result<PrivateKey> {
    directory(path, false)?.read()?.ok_or_else(missing)
}
pub fn ensure(request: &Value) -> Result<Value> {
    let directory = directory(Path::new(required(request, "directory")?), true)?;
    let key = match directory.read()? {
        Some(key) => key,
        None => {
            let mut seed = Zeroizing::new([0u8; 32]);
            getrandom::fill(&mut *seed)
                .map_err(|_| Error::new("random_failed", "System random source unavailable"))?;
            let pair = Ed25519Keypair::from(Ed25519PrivateKey::from_bytes(&seed));
            let generated = PrivateKey::new(pair.into(), "RW Pass managed SSH key")
                .map_err(|_| key_failed())?;
            directory.install(&generated)?;
            // Reopen the committed winner rather than returning a losing key.
            directory.read()?.ok_or_else(missing)?
        }
    };
    let public_key = key.public_key().to_openssh().map_err(|_| key_failed())?;
    let fingerprint = key.public_key().fingerprint(HashAlg::Sha256).to_string();
    Ok(json!({"public_key":public_key,"fingerprint":fingerprint}))
}

#[cfg(test)]
#[path = "ssh_identity_tests.rs"]
mod tests;
