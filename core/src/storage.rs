use crate::error::{Error, Result};
use fs2::FileExt;
use sha2::{Digest, Sha256};
use std::{
    fs::{File, OpenOptions},
    io::{Read, Write},
    path::{Path, PathBuf},
};

pub const MAX_VAULT_BYTES: u64 = 128 * 1024 * 1024;
pub fn hash(bytes: &[u8]) -> String {
    hex::encode(Sha256::digest(bytes))
}
pub fn read(path: &Path) -> Result<Vec<u8>> {
    let f = File::open(path)?;
    if f.metadata()?.len() > MAX_VAULT_BYTES {
        return Err(Error::new("too_large", "Vault exceeds the 128 MiB limit"));
    }
    let mut bytes = Vec::new();
    f.take(MAX_VAULT_BYTES + 1).read_to_end(&mut bytes)?;
    if bytes.len() as u64 > MAX_VAULT_BYTES {
        return Err(Error::new("too_large", "Vault exceeds the 128 MiB limit"));
    }
    Ok(bytes)
}
pub fn sidecar(path: &Path, suffix: &str) -> PathBuf {
    let mut p = path.as_os_str().to_owned();
    p.push(suffix);
    PathBuf::from(p)
}
pub fn lock(path: &Path) -> Result<File> {
    let p = sidecar(path, ".rwpass.lock");
    let mut options = OpenOptions::new();
    options.create(true).truncate(false).read(true).write(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    let f = options.open(p)?;
    f.try_lock_exclusive()
        .map_err(|_| Error::new("busy", "Another RW Pass process is saving this vault"))?;
    Ok(f)
}
/// Replace in the same directory, fsync the file and its directory. Temp files are 0600.
pub fn atomic_write(path: &Path, bytes: &[u8], create_only: bool) -> Result<()> {
    write_prepared(path, bytes, create_only, None)
}
/// Check the destination after the temporary file has been completely written
/// and synced, immediately before replacement. None means the path must not exist.
pub fn atomic_write_if_unchanged(path: &Path, bytes: &[u8], expected: Option<&str>) -> Result<()> {
    write_prepared(path, bytes, expected.is_none(), Some(expected))
}
fn write_prepared(
    path: &Path,
    bytes: &[u8],
    create_only: bool,
    expected: Option<Option<&str>>,
) -> Result<()> {
    if bytes.len() as u64 > MAX_VAULT_BYTES {
        return Err(Error::new("too_large", "Vault exceeds the 128 MiB limit"));
    }
    let parent = path
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or(Path::new("."));
    let mut tmp = tempfile::NamedTempFile::new_in(parent)?;
    tmp.write_all(bytes)?;
    tmp.as_file().sync_all()?;
    if let Some(expected) = expected {
        if current_hash(path)?.as_deref() != expected {
            return Err(Error::new(
                "conflict",
                "The destination changed before replacement; both copies retained",
            ));
        }
    }
    if create_only {
        tmp.persist_noclobber(path)
            .map_err(|e| Error::from(e.error))?;
    } else {
        tmp.persist(path).map_err(|e| Error::from(e.error))?;
    }
    #[cfg(unix)]
    File::open(parent)?.sync_all()?;
    Ok(())
}

pub fn current_hash(path: &Path) -> Result<Option<String>> {
    match std::fs::metadata(path) {
        Ok(_) => Ok(Some(hash(&read(path)?))),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(None),
        Err(e) => Err(e.into()),
    }
}
pub fn check_hash(path: &Path, expected: &str) -> Result<()> {
    if current_hash(path)?.as_deref() != Some(expected) {
        return Err(Error::new("conflict", "The vault changed on disk. Your unlocked changes have been retained; reload or save a separate copy."));
    }
    Ok(())
}

pub fn resolve(path: &Path) -> Result<PathBuf> {
    match std::fs::canonicalize(path) {
        Ok(path) => Ok(path),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
            let parent = path
                .parent()
                .filter(|p| !p.as_os_str().is_empty())
                .unwrap_or(Path::new("."));
            let name = path
                .file_name()
                .ok_or_else(|| Error::new("invalid_request", "A file path is required"))?;
            Ok(std::fs::canonicalize(parent)?.join(name))
        }
        Err(e) => Err(e.into()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn final_write_guard_preserves_changed_and_new_destinations() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("vault.kdbx");
        std::fs::write(&path, b"original encrypted vault").unwrap();
        let baseline = current_hash(&path).unwrap().unwrap();
        // Represents an edit that occurred while KDF/serialization or transfer ran.
        std::fs::write(&path, b"external encrypted edit").unwrap();
        assert_eq!(
            atomic_write_if_unchanged(&path, b"encoded local changes", Some(&baseline))
                .unwrap_err()
                .code,
            "conflict"
        );
        assert_eq!(read(&path).unwrap(), b"external encrypted edit");
        assert_eq!(
            atomic_write_if_unchanged(&path, b"new vault", None)
                .unwrap_err()
                .code,
            "conflict"
        );
        let current = current_hash(&path).unwrap().unwrap();
        atomic_write_if_unchanged(&path, b"safe replacement", Some(&current)).unwrap();
        assert_eq!(read(&path).unwrap(), b"safe replacement");
        assert_eq!(std::fs::read_dir(dir.path()).unwrap().count(), 1);
    }
}
