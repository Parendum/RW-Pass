//! Safari delivers one native request per connection. Keep the existing
//! encrypted protocol in the app's helper, separately for each browser client.
use super::{
    forward, forward_with_timeout,
    keepassxc::{busy_response, Protocol},
    read_frame, write_frame,
};
use serde_json::{json, Value};
use std::{
    collections::HashMap,
    fs,
    io::{self, Read},
    os::unix::{
        fs::{FileTypeExt, PermissionsExt},
        net::{UnixListener, UnixStream},
    },
    path::Path,
    sync::{Arc, Mutex},
    time::{Duration, Instant},
};

type Sessions = Mutex<HashMap<String, (Instant, Arc<Mutex<Protocol>>)>>;

fn dispatch(request: &Value, sessions: &Sessions) -> Value {
    let Some(id) = request["clientID"].as_str().filter(|v| v.len() == 32) else {
        return json!({"unavailable":true});
    };
    let poll = request["action"] == "safari-poll";
    let session = {
        let mut map = sessions.lock().unwrap();
        map.retain(|_, (last, _)| last.elapsed() < Duration::from_secs(300));
        if request["action"] == "change-public-keys" {
            if map.len() >= 16 && !map.contains_key(id) {
                if let Some(key) = map
                    .iter()
                    .min_by_key(|(_, (last, _))| last)
                    .map(|(k, _)| k.clone())
                {
                    map.remove(&key);
                }
            }
            map.insert(id.to_owned(), (Instant::now(), Arc::default()));
        }
        let Some((last, state)) = map.get_mut(id) else {
            return json!({"unavailable":true});
        };
        *last = Instant::now();
        state.clone()
    };
    if poll {
        // Never queue a heartbeat behind a pending user approval.
        let Ok(mut protocol) = session.try_lock() else {
            return json!({});
        };
        let event = protocol.poll(|body| forward_with_timeout(body, Duration::from_secs(1)));
        return json!({"event":event});
    }
    let mut protocol = if request["action"] == "get-databasehash" {
        match session.try_lock() {
            Ok(p) => p,
            Err(_) => return json!({"reply":busy_response(request)}),
        }
    } else {
        session.lock().unwrap()
    };
    let reply = protocol.handle(request, forward);
    json!({"reply":reply,"event":protocol.take_notification()})
}

fn serve(mut stream: UnixStream, sessions: &Sessions) -> io::Result<()> {
    let timeout = Some(Duration::from_secs(5));
    stream.set_read_timeout(timeout)?;
    stream.set_write_timeout(timeout)?;
    if let Some(frame) = read_frame(&mut stream)? {
        let message = serde_json::from_slice(&frame)?;
        write_frame(
            &mut stream,
            &serde_json::to_vec(&dispatch(&message, sessions))?,
        )?;
    }
    Ok(())
}

pub fn run(group: &Path) -> io::Result<()> {
    let path = group.join("rw.sock");
    if let Ok(meta) = path.symlink_metadata() {
        if !meta.file_type().is_socket()
            || !matches!(UnixStream::connect(&path),
            Err(e) if e.kind() == io::ErrorKind::ConnectionRefused)
        {
            return Err(io::Error::from(io::ErrorKind::AddrInUse));
        }
        fs::remove_file(&path)?;
    }
    let listener = UnixListener::bind(&path)?;
    fs::set_permissions(&path, fs::Permissions::from_mode(0o600))?;

    // Only the containing app holds the other end of this pipe. An app crash
    // must not leave the helper and its session keys alive.
    std::thread::spawn(move || {
        let _ = io::stdin().read(&mut [0u8]);
        let _ = fs::remove_file(path);
        std::process::exit(0);
    });
    let sessions = Arc::new(Sessions::default());
    let workers = Arc::new(());
    for incoming in listener.incoming() {
        let stream = incoming?;
        if Arc::strong_count(&workers) > 10 {
            continue;
        }
        let token = workers.clone();
        let sessions = sessions.clone();
        std::thread::spawn(move || {
            let _token = token;
            let _ = serve(stream, &sessions);
        });
    }
    Ok(())
}
