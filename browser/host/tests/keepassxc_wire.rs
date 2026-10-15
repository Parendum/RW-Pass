#[cfg(unix)]
#[test]
fn upstream_tweetnacl_client_interoperates() {
    let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    if !root
        .join("references/keepassxc-browser/keepassxc-browser/background/nacl.min.js")
        .exists()
    {
        eprintln!("TweetNaCl oracle skipped: clone optional KeePassXC-Browser reference first");
        return;
    }
    let status = std::process::Command::new("node")
        .arg(std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/tweetnacl-client.cjs"))
        .arg(env!("CARGO_BIN_EXE_rw-pass-browser-host"))
        .status()
        .expect("Node.js required for independent TweetNaCl oracle");
    assert!(status.success());
}

#[cfg(unix)]
#[test]
fn native_wrapper_selects_official_protocol_without_manifest_arguments() {
    let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    if !root
        .join("references/keepassxc-browser/keepassxc-browser/background/nacl.min.js")
        .exists()
    {
        return;
    }
    let status = std::process::Command::new("node")
        .arg(std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/tweetnacl-client.cjs"))
        .arg(env!("CARGO_BIN_EXE_keepassxc-wrapper"))
        .arg("--wrapper")
        .status()
        .expect("Node.js required for independent TweetNaCl oracle");
    assert!(status.success());
}
