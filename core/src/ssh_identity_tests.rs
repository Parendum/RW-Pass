use super::*;

#[test]
fn ensure_creates_once_reuses_across_threads_and_returns_only_public_material() {
    let temporary = tempfile::tempdir().unwrap();
    let path = temporary.path().join("missing/parents/ssh");
    let request = json!({"directory":path});
    let first = ensure(&request).unwrap();
    assert!(first["public_key"]
        .as_str()
        .unwrap()
        .starts_with("ssh-ed25519 "));
    assert!(first["fingerprint"]
        .as_str()
        .unwrap()
        .starts_with("SHA256:"));
    assert_eq!(first.as_object().unwrap().len(), 2);
    let before = std::fs::read(path.join(FILENAME)).unwrap();
    assert_eq!(ensure(&request).unwrap(), first);
    std::thread::scope(|scope| {
        let handles: Vec<_> = (0..8).map(|_| scope.spawn(|| ensure(&request))).collect();
        for handle in handles {
            match handle.join().unwrap() {
                Ok(value) => assert_eq!(value, first),
                Err(error) => assert_eq!(error.code, "managed_key_busy"),
            }
        }
    });
    assert_eq!(std::fs::read(path.join(FILENAME)).unwrap(), before);
    assert_eq!(
        load(&path).unwrap().public_key().to_openssh().unwrap(),
        first["public_key"]
    );
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        assert_eq!(std::fs::metadata(&path).unwrap().mode() & 0o777, 0o700);
        assert_eq!(
            std::fs::metadata(path.join(FILENAME)).unwrap().mode() & 0o777,
            0o600
        );
    }
}

#[test]
fn concurrent_first_creation_commits_one_identity_or_reports_busy() {
    let temporary = tempfile::tempdir().unwrap();
    let path = temporary.path().join("fresh/ssh");
    let request = json!({"directory":path});
    let results = std::thread::scope(|scope| {
        let handles: Vec<_> = (0..8).map(|_| scope.spawn(|| ensure(&request))).collect();
        handles
            .into_iter()
            .map(|handle| handle.join().unwrap())
            .collect::<Vec<_>>()
    });
    assert!(results.iter().any(Result::is_ok));
    let actual = ensure(&request).unwrap();
    for result in results {
        match result {
            Ok(value) => assert_eq!(value, actual),
            Err(error) => assert_eq!(error.code, "managed_key_busy"),
        }
    }
}

#[cfg(unix)]
#[test]
fn held_directory_lock_returns_busy_without_blocking_worker() {
    let temporary = tempfile::tempdir().unwrap();
    let path = temporary.path().join("ssh");
    ensure(&json!({"directory":path})).unwrap();
    let directory = directory(&path, false).unwrap();
    assert_eq!(
        ensure(&json!({"directory":path})).unwrap_err().code,
        "managed_key_busy"
    );
    drop(directory);
    assert!(ensure(&json!({"directory":path})).is_ok());
}

#[test]
fn missing_load_does_not_create_and_corrupt_existing_identity_is_never_overwritten() {
    let temporary = tempfile::tempdir().unwrap();
    let path = temporary.path().join("ssh");
    assert_eq!(load(&path).unwrap_err().code, "managed_key_missing");
    assert!(!path.exists());
    ensure(&json!({"directory":path})).unwrap();
    std::fs::write(path.join(FILENAME), b"corrupt public test material").unwrap();
    assert_eq!(
        ensure(&json!({"directory":path})).unwrap_err().code,
        "key_failed"
    );
    assert_eq!(
        std::fs::read(path.join(FILENAME)).unwrap(),
        b"corrupt public test material"
    );
    assert_eq!(
        ensure(&json!({"directory":"relative/ssh"}))
            .unwrap_err()
            .code,
        "invalid_request"
    );
}

#[cfg(unix)]
#[test]
fn unsafe_permissions_symlinks_hardlinks_and_special_files_fail_closed() {
    use std::os::unix::fs::{symlink, PermissionsExt};
    let temporary = tempfile::tempdir().unwrap();
    let path = temporary.path().join("ssh");
    ensure(&json!({"directory":path})).unwrap();
    let key = path.join(FILENAME);
    let bytes = std::fs::read(&key).unwrap();
    std::fs::set_permissions(&key, std::fs::Permissions::from_mode(0o644)).unwrap();
    assert_eq!(
        ensure(&json!({"directory":path})).unwrap_err().code,
        "managed_key_unsafe"
    );
    std::fs::set_permissions(&key, std::fs::Permissions::from_mode(0o600)).unwrap();
    std::fs::hard_link(&key, path.join("hardlink")).unwrap();
    assert_eq!(load(&path).unwrap_err().code, "managed_key_unsafe");
    std::fs::remove_file(path.join("hardlink")).unwrap();
    std::fs::rename(&key, path.join("original")).unwrap();
    symlink(path.join("original"), &key).unwrap();
    assert_eq!(
        ensure(&json!({"directory":path})).unwrap_err().code,
        "managed_key_unsafe"
    );
    std::fs::remove_file(&key).unwrap();
    std::fs::rename(path.join("original"), &key).unwrap();
    assert_eq!(std::fs::read(&key).unwrap(), bytes);
    std::fs::remove_file(&key).unwrap();
    {
        use std::os::unix::ffi::OsStrExt;
        let fifo = std::ffi::CString::new(key.as_os_str().as_bytes()).unwrap();
        // SAFETY: path is a valid terminated temporary filename; mode is private.
        assert_eq!(unsafe { libc::mkfifo(fifo.as_ptr(), 0o600) }, 0);
    }
    assert_eq!(load(&path).unwrap_err().code, "managed_key_unsafe");
    std::fs::remove_file(&key).unwrap();
    std::fs::write(&key, &bytes).unwrap();
    std::fs::set_permissions(&key, std::fs::Permissions::from_mode(0o600)).unwrap();
    let alias = temporary.path().join("alias");
    symlink(&path, &alias).unwrap();
    assert_eq!(
        ensure(&json!({"directory":alias})).unwrap_err().code,
        "managed_key_unsafe"
    );
    std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o755)).unwrap();
    assert_eq!(load(&path).unwrap_err().code, "managed_key_unsafe");
}
