//! Native-messaging manifests cannot carry arguments on Windows. This narrow
//! launcher selects the official protocol and inherits browser-owned stdio.
use std::{io, process::Command};
fn main() -> io::Result<()> {
    let current = std::env::current_exe()?;
    let executable = if cfg!(windows) {
        "rw-pass-browser-host.exe"
    } else {
        "rw-pass-browser-host"
    };
    let mut command = Command::new(current.with_file_name(executable));
    command.arg("--keepassxc").args(std::env::args_os().skip(1));
    #[cfg(unix)]
    {
        use std::os::unix::process::CommandExt;
        Err(command.exec())
    }
    #[cfg(not(unix))]
    {
        let status = command.status()?;
        std::process::exit(status.code().unwrap_or(1));
    }
}
