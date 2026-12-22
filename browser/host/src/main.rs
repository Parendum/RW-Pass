use serde_json::{json, Value};
use std::io::{self, Read, Write};
use zeroize::Zeroizing;

mod keepassxc;
#[cfg(target_os = "macos")]
mod safari;

const MAX_MESSAGE: usize = 1024 * 1024;

fn read_frame(reader: &mut impl Read) -> io::Result<Option<Zeroizing<Vec<u8>>>> {
    let mut prefix = [0u8; 4];
    // EOF between messages is normal; partial prefixes are invalid.
    if reader.read(&mut prefix[..1])? == 0 {
        return Ok(None);
    }
    reader.read_exact(&mut prefix[1..])?;
    let len = u32::from_ne_bytes(prefix) as usize;
    if len == 0 || len > MAX_MESSAGE {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            "Invalid frame length",
        ));
    }
    let mut data = Zeroizing::new(vec![0; len]);
    reader.read_exact(&mut data)?;
    Ok(Some(data))
}

fn write_frame(writer: &mut impl Write, data: &[u8]) -> io::Result<()> {
    if data.len() > MAX_MESSAGE {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            "Reply too large",
        ));
    }
    writer.write_all(&(data.len() as u32).to_ne_bytes())?;
    writer.write_all(data)?;
    writer.flush()
}

#[cfg(unix)]
fn forward_with_timeout(
    request: &[u8],
    timeout: std::time::Duration,
) -> io::Result<Zeroizing<Vec<u8>>> {
    use std::os::unix::net::UnixStream;
    use std::time::Duration;
    let home = std::env::var_os("HOME")
        .ok_or_else(|| io::Error::new(io::ErrorKind::NotFound, "No home directory"))?;
    let path = std::path::PathBuf::from(home).join(".rw-pass/runtime/browser.sock");
    let mut socket = UnixStream::connect(path)?;
    socket.set_read_timeout(Some(timeout))?;
    socket.set_write_timeout(Some(timeout.min(Duration::from_secs(5))))?;
    socket.write_all(request)?;
    socket.write_all(b"\n")?;
    let mut response = Zeroizing::new(Vec::new());
    let mut byte = [0];
    loop {
        if socket.read(&mut byte)? == 0 || byte[0] == b'\n' {
            break;
        }
        if response.len() >= MAX_MESSAGE {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                "Reply too large",
            ));
        }
        response.push(byte[0]);
    }
    if response.is_empty() {
        return Err(io::Error::new(
            io::ErrorKind::UnexpectedEof,
            "App disconnected",
        ));
    }
    Ok(response)
}

#[cfg(any(windows, test))]
fn forward_tcp_timeout(
    request: &[u8],
    descriptor: &Value,
    timeout: std::time::Duration,
) -> io::Result<Zeroizing<Vec<u8>>> {
    use std::net::{Ipv4Addr, SocketAddrV4, TcpStream};
    use std::time::Duration;
    let port = descriptor["port"]
        .as_u64()
        .filter(|p| *p > 0 && *p <= 65535)
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidData, "Invalid browser port"))?;
    let token = descriptor["token"]
        .as_str()
        .filter(|t| t.len() == 64 && t.bytes().all(|c| c.is_ascii_hexdigit()))
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidData, "Invalid browser session"))?;
    let address = SocketAddrV4::new(Ipv4Addr::LOCALHOST, port as u16);
    let mut socket =
        TcpStream::connect_timeout(&address.into(), timeout.min(Duration::from_secs(5)))?;
    socket.set_read_timeout(Some(timeout))?;
    socket.set_write_timeout(Some(timeout.min(Duration::from_secs(5))))?;
    let mut value: Value = serde_json::from_slice(request)?;
    value["token"] = Value::String(token.to_owned());
    let encoded = Zeroizing::new(serde_json::to_vec(&value)?);
    keepassxc::wipe(&mut value);
    socket.write_all(&encoded)?;
    socket.write_all(b"\n")?;
    let mut response = Zeroizing::new(Vec::new());
    let mut byte = [0];
    loop {
        if socket.read(&mut byte)? == 0 || byte[0] == b'\n' {
            break;
        }
        if response.len() >= MAX_MESSAGE {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                "Reply too large",
            ));
        }
        response.push(byte[0]);
    }
    if response.is_empty() {
        return Err(io::Error::new(
            io::ErrorKind::UnexpectedEof,
            "App disconnected",
        ));
    }
    Ok(response)
}

#[cfg(windows)]
fn forward_with_timeout(
    request: &[u8],
    timeout: std::time::Duration,
) -> io::Result<Zeroizing<Vec<u8>>> {
    let appdata = std::env::var_os("LOCALAPPDATA")
        .ok_or_else(|| io::Error::new(io::ErrorKind::NotFound, "No application data directory"))?;
    let path = std::path::PathBuf::from(appdata).join("RWPass/runtime/browser.json");
    let file = std::fs::File::open(path)?;
    let mut data = Zeroizing::new(Vec::new());
    file.take(8193).read_to_end(&mut data)?;
    if data.len() > 8192 {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            "Descriptor too large",
        ));
    }
    let descriptor: Value = serde_json::from_slice(&data)?;
    forward_tcp_timeout(request, &descriptor, timeout)
}

#[cfg(not(any(unix, windows)))]
fn forward_with_timeout(
    _request: &[u8],
    _timeout: std::time::Duration,
) -> io::Result<Zeroizing<Vec<u8>>> {
    Err(io::Error::new(
        io::ErrorKind::Unsupported,
        "Unsupported platform",
    ))
}

fn forward(request: &[u8]) -> io::Result<Zeroizing<Vec<u8>>> {
    forward_with_timeout(request, std::time::Duration::from_secs(65))
}
#[cfg(test)]
fn forward_tcp(request: &[u8], descriptor: &Value) -> io::Result<Zeroizing<Vec<u8>>> {
    forward_tcp_timeout(request, descriptor, std::time::Duration::from_secs(65))
}
fn official_loop() -> io::Result<()> {
    use std::sync::{
        atomic::{AtomicUsize, Ordering},
        mpsc::{sync_channel, RecvTimeoutError, TrySendError},
        Arc, Mutex,
    };
    use std::time::Duration;
    let (sender, receiver) = sync_channel(8);
    let output = Arc::new(Mutex::new(io::stdout()));
    let pending_approvals = Arc::new(AtomicUsize::new(0));
    let reader_output = output.clone();
    let reader_pending = pending_approvals.clone();
    std::thread::spawn(move || {
        let stdin = io::stdin();
        let mut input = stdin.lock();
        loop {
            match read_frame(&mut input) {
                Ok(Some(frame)) => {
                    let parsed = serde_json::from_slice::<Value>(&frame).ok();
                    let action = parsed.as_ref().and_then(|value| value["action"].as_str());
                    // Official status probes can time out after 500 ms. Do not
                    // queue them behind an approval that can last 50 seconds.
                    // This rejection has an incremented nonce, so the official
                    // client resolves the exact probe without action/FIFO matching.
                    if action == Some("get-databasehash")
                        && reader_pending.load(Ordering::SeqCst) != 0
                    {
                        let response = keepassxc::busy_response(parsed.as_ref().unwrap());
                        let result = serde_json::to_vec(&response).and_then(|bytes| {
                            write_frame(&mut *reader_output.lock().unwrap(), &bytes)
                                .map_err(serde_json::Error::io)
                        });
                        if result.is_err() {
                            break;
                        }
                        continue;
                    }
                    let approval = matches!(
                        action,
                        Some(
                            "associate"
                                | "get-logins"
                                | "set-login"
                                | "get-totp"
                                | "create-new-group"
                        )
                    );
                    if approval {
                        reader_pending.fetch_add(1, Ordering::SeqCst);
                    }
                    match sender.try_send(Ok((frame, approval))) {
                        Ok(()) => {}
                        Err(failure) => {
                            if approval {
                                reader_pending.fetch_sub(1, Ordering::SeqCst);
                            }
                            match failure {
                                TrySendError::Disconnected(_) => break,
                                TrySendError::Full(_) => {
                                    // Keep reading status even under a bounded
                                    // queue burst. Reject only the excess frame.
                                    let response = parsed.as_ref().map(keepassxc::busy_response)
                                        .unwrap_or_else(|| json!({"action":"","errorCode":"13","error":"Invalid browser request"}));
                                    let result = serde_json::to_vec(&response).and_then(|bytes| {
                                        write_frame(&mut *reader_output.lock().unwrap(), &bytes)
                                            .map_err(serde_json::Error::io)
                                    });
                                    if result.is_err() {
                                        break;
                                    }
                                }
                            }
                        }
                    }
                }
                Ok(None) => break,
                Err(error) => {
                    let _ = sender.send(Err(error));
                    break;
                }
            }
        }
    });
    let mut protocol = keepassxc::Protocol::default();
    loop {
        match receiver.recv_timeout(Duration::from_secs(1)) {
            Ok(request) => {
                let (request, approval) = request?;
                let response = match serde_json::from_slice::<Value>(&request) {
                    Ok(value) => protocol.handle(&value, forward),
                    Err(_) => {
                        json!({"action":"","errorCode":"13","error":"Invalid browser request"})
                    }
                };
                write_frame(
                    &mut *output.lock().unwrap(),
                    &serde_json::to_vec(&response)?,
                )?;
                if approval {
                    pending_approvals.fetch_sub(1, Ordering::SeqCst);
                }
                if let Some(event) = protocol.take_notification() {
                    write_frame(&mut *output.lock().unwrap(), &serde_json::to_vec(&event)?)?;
                }
            }
            Err(RecvTimeoutError::Disconnected) => return Ok(()),
            Err(RecvTimeoutError::Timeout) => {
                if let Some(event) =
                    protocol.poll(|request| forward_with_timeout(request, Duration::from_secs(1)))
                {
                    write_frame(&mut *output.lock().unwrap(), &serde_json::to_vec(&event)?)?;
                }
            }
        }
    }
}
fn main() -> io::Result<()> {
    #[cfg(target_os = "macos")]
    if std::env::args().nth(1).as_deref() == Some("--safari") {
        let group = std::env::args_os()
            .nth(2)
            .ok_or_else(|| io::Error::from(io::ErrorKind::InvalidInput))?;
        return safari::run(std::path::Path::new(&group));
    }
    if std::env::args().any(|arg| arg == "--keepassxc") {
        return official_loop();
    }
    let stdin = io::stdin();
    let stdout = io::stdout();
    let mut input = stdin.lock();
    let mut output = stdout.lock();
    while let Some(request) = read_frame(&mut input)? {
        let parsed = serde_json::from_slice::<Value>(&request);
        let valid = parsed.as_ref().is_ok_and(|v| {
            v["op"] == "fill" && v["origin"].as_str().is_some_and(|s| s.len() <= 2048)
        });
        let response = if !valid {
            Zeroizing::new(serde_json::to_vec(
                &json!({"ok":false,"error":"Invalid fill request"}),
            )?)
        } else {
            match forward(&request) {
                Ok(value) => value,
                Err(_) => Zeroizing::new(serde_json::to_vec(
                    &json!({"ok":false,"error":"Open and unlock RW Pass, enable browser integration, then try again."}),
                )?),
            }
        };
        write_frame(&mut output, &response)?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn authenticated_loopback_transport() {
        use std::io::BufRead;
        use std::net::TcpListener;
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let descriptor =
            json!({"port": listener.local_addr().unwrap().port(), "token": "a".repeat(64)});
        let thread = std::thread::spawn(move || {
            let (mut stream, _) = listener.accept().unwrap();
            let mut line = String::new();
            std::io::BufReader::new(&mut stream)
                .read_line(&mut line)
                .unwrap();
            let value: Value = serde_json::from_str(&line).unwrap();
            assert_eq!(value["token"], "a".repeat(64));
            assert_eq!(value["origin"], "https://example.org");
            assert_eq!(value["requestUnlock"], true);
            stream
                .write_all(b"{\"ok\":false,\"error\":\"declined\"}\n")
                .unwrap();
        });
        let reply = forward_tcp(
            br#"{"op":"fill","origin":"https://example.org","requestUnlock":true}"#,
            &descriptor,
        )
        .unwrap();
        assert_eq!(
            serde_json::from_slice::<Value>(&reply).unwrap()["ok"],
            false
        );
        thread.join().unwrap();
        assert!(forward_tcp(b"{}", &json!({"port": 999999, "token": "x"})).is_err());
    }
    #[test]
    fn round_trip_and_eof() {
        let mut wire = Vec::new();
        write_frame(&mut wire, b"{\"op\":\"fill\"}").unwrap();
        let mut cursor = io::Cursor::new(wire);
        assert_eq!(
            &**read_frame(&mut cursor).unwrap().unwrap(),
            b"{\"op\":\"fill\"}"
        );
        assert!(read_frame(&mut cursor).unwrap().is_none());
    }
    #[test]
    fn reject_bad_lengths_and_truncated_frames() {
        for data in [
            0u32.to_ne_bytes().to_vec(),
            ((MAX_MESSAGE + 1) as u32).to_ne_bytes().to_vec(),
            vec![1, 0],
            vec![2, 0, 0, 0, 42],
        ] {
            assert!(read_frame(&mut io::Cursor::new(data)).is_err());
        }
    }
}
