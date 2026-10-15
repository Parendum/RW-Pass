#[cfg(unix)]
#[test]
fn explicit_fill_unlock_intent_survives_native_framing_and_private_app_transport() {
    use std::io::{BufRead, Read, Write};
    use std::os::unix::net::UnixListener;
    use std::process::{Command, Stdio};
    use std::time::{SystemTime, UNIX_EPOCH};
    let directory = std::env::temp_dir().join(format!(
        "rw-pass-own-unlock-{}-{}",
        std::process::id(),
        SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos()
    ));
    let runtime = directory.join(".rw-pass/runtime");
    std::fs::create_dir_all(&runtime).unwrap();
    let listener = UnixListener::bind(runtime.join("browser.sock")).unwrap();
    let server = std::thread::spawn(move || {
        let (mut stream, _) = listener.accept().unwrap();
        let mut line = String::new();
        std::io::BufReader::new(&mut stream)
            .read_line(&mut line)
            .unwrap();
        let request: serde_json::Value = serde_json::from_str(&line).unwrap();
        assert_eq!(request["op"], "fill");
        assert_eq!(request["origin"], "https://example.org");
        assert_eq!(request["requestUnlock"], true);
        stream
            .write_all(
                b"{\"ok\":false,\"errorCode\":\"vault_locked\",\"error\":\"Unlock the vault\"}\n",
            )
            .unwrap();
    });
    let mut host = Command::new(env!("CARGO_BIN_EXE_rw-pass-browser-host"))
        .env("HOME", &directory)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .unwrap();
    let request = br#"{"op":"fill","origin":"https://example.org","requestUnlock":true}"#;
    let mut input = host.stdin.take().unwrap();
    input
        .write_all(&(request.len() as u32).to_ne_bytes())
        .unwrap();
    input.write_all(request).unwrap();
    drop(input);
    let mut output = Vec::new();
    host.stdout
        .take()
        .unwrap()
        .read_to_end(&mut output)
        .unwrap();
    assert!(host.wait().unwrap().success());
    server.join().unwrap();
    let length = u32::from_ne_bytes(output[..4].try_into().unwrap()) as usize;
    assert_eq!(length, output.len() - 4);
    let response: serde_json::Value = serde_json::from_slice(&output[4..]).unwrap();
    assert_eq!(response["ok"], false);
    assert_eq!(response["errorCode"], "vault_locked");
    std::fs::remove_dir_all(directory).unwrap();
}
