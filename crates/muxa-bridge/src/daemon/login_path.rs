//! The daemon's `PATH` at start (ADR 0111): the one `daemon install`
//! recorded, plus what the user's login shell adds now. A program installed
//! later in a new folder (Homebrew, `~/.local/bin`) is found after a restart.

use std::ffi::OsStr;
use std::io::Read;
use std::process::{Command, Stdio};
use std::sync::mpsc;
use std::time::Duration;

/// Set in the environment of the daemon that already merged its `PATH`.
pub const MERGED: &str = "MUXA_LOGIN_PATH";
/// A login shell may print a banner; the `PATH` follows this mark.
const MARK: &str = "__muxa_path__";
const SHELL_WAIT: Duration = Duration::from_secs(5);

/// `recorded`, then each folder of `login` that `recorded` lacks.
pub fn merge(recorded: &str, login: &str) -> String {
    let mut out: Vec<&str> = recorded.split(':').filter(|d| !d.is_empty()).collect();
    for dir in login.split(':') {
        if !dir.is_empty() && !out.contains(&dir) {
            out.push(dir);
        }
    }
    out.join(":")
}

/// The `PATH` that `shell -l` sets up; None when it fails or hangs.
pub fn from_login_shell(shell: &OsStr) -> Option<String> {
    let mut child = Command::new(shell)
        .args(["-lc", &format!("printf '\\n{MARK}%s' \"$PATH\"")])
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .ok()?;
    let mut stdout = child.stdout.take()?;
    let (tx, rx) = mpsc::channel();
    std::thread::spawn(move || {
        let mut text = String::new();
        let _ = stdout.read_to_string(&mut text);
        let _ = tx.send(text);
    });
    let text = match rx.recv_timeout(SHELL_WAIT) {
        Ok(text) => text,
        Err(_) => {
            tracing::warn!("the login shell did not print its PATH in time");
            let _ = child.kill();
            let _ = child.wait();
            return None;
        }
    };
    let status = child.wait().ok()?;
    if !status.success() {
        return None;
    }
    let path = text.rsplit_once(MARK)?.1.trim();
    (!path.is_empty()).then(|| path.to_owned())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn new_login_folders_go_after_the_recorded_ones_once() {
        assert_eq!(
            merge(
                "/usr/bin:/bin",
                "/opt/homebrew/bin:/usr/bin:/Users/u/.local/bin"
            ),
            "/usr/bin:/bin:/opt/homebrew/bin:/Users/u/.local/bin"
        );
        assert_eq!(merge("", "/a"), "/a");
        assert_eq!(merge("/a", ""), "/a");
    }

    fn shell(name: &str, body: &str) -> std::path::PathBuf {
        use std::os::unix::fs::PermissionsExt;
        let file = std::env::temp_dir().join(format!("muxa-shell-{}-{name}", std::process::id()));
        std::fs::write(&file, format!("#!/bin/sh\n{body}\n")).unwrap();
        std::fs::set_permissions(&file, std::fs::Permissions::from_mode(0o755)).unwrap();
        file
    }

    #[test]
    fn the_path_after_a_banner_is_read() {
        // Stands in for `zsh -lc …`: a banner, then what the command prints.
        let sh = shell(
            "banner",
            "echo 'Welcome!'; PATH=/opt/homebrew/bin:/usr/bin; shift; eval \"$1\"",
        );
        assert_eq!(
            from_login_shell(sh.as_os_str()).as_deref(),
            Some("/opt/homebrew/bin:/usr/bin")
        );
        std::fs::remove_file(sh).unwrap();
    }

    #[test]
    fn a_failing_shell_gives_nothing() {
        let sh = shell("fail", "exit 1");
        assert_eq!(from_login_shell(sh.as_os_str()), None);
        std::fs::remove_file(sh).unwrap();
        assert_eq!(from_login_shell(OsStr::new("/nonexistent/sh")), None);
    }
}
