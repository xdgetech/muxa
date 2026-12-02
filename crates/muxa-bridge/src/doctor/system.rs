//! Checks of the host itself: the daemon's service, the Keychain, SSH and,
//! on Linux, lingering.

use std::net::{Ipv4Addr, SocketAddr, TcpStream};
use std::path::Path;
use std::time::Duration;

use muxa_protocol::v2::Check;

use super::{fail, ok, warn};

const SSH_PORT: u16 = 22;
const SSH_WAIT: Duration = Duration::from_millis(300);
const BRIDGE: &str = "muxa-bridge";

/// What is known about the daemon where the check runs.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Daemon {
    /// The running daemon's version; None when none answers.
    pub running: Option<String>,
    /// The LaunchAgent or systemd unit starts it at login.
    pub at_login: bool,
}

/// `bridge` is this binary. The Mac app's copy is set up from the app, not
/// with `daemon install` (ADR 0111).
pub fn daemon(d: &Daemon, bridge: &Path) -> Check {
    let id = "daemon";
    let this = env!("CARGO_PKG_VERSION");
    let app = from_app(bridge);
    let (install_text, install) = if app {
        ("Open Muxa on this Mac and choose Set Up This Mac.", None)
    } else {
        (
            "Install it to start at every login.",
            Some(format!("{BRIDGE} daemon install")),
        )
    };
    let restart = if app {
        format!("{} daemon restart", bridge.display())
    } else {
        format!("{BRIDGE} daemon restart")
    };
    match &d.running {
        None => fail(id, "muxa is not running")
            .detail("The apps reach this host through the muxa daemon.")
            .fix(
                if app {
                    install_text
                } else {
                    "Start it, and at every login."
                },
                install,
            )
            .build(),
        Some(v) if v != this => warn(id, format!("muxa {v} is running"))
            .detail(format!("This {BRIDGE} is {this}."))
            .fix("Restart muxa to run this version.", Some(restart))
            .build(),
        Some(v) if !d.at_login => warn(id, format!("muxa {v} is running"))
            .detail("It does not start at login.")
            .fix(install_text, install)
            .build(),
        Some(v) => ok(id, format!("muxa {v} is running"))
            .detail("Starts at every login.")
            .build(),
    }
}

/// The copy inside `Muxa.app/Contents/Helpers`.
fn from_app(bridge: &Path) -> bool {
    bridge.to_string_lossy().contains(".app/Contents/Helpers/")
}

/// macOS: whether this user is logged in at the Mac's screen. Until then the
/// login Keychain stays locked, and Claude Code's login and muxa's connection
/// secrets are in it (ADR 0069). `security show-keychain-info` cannot tell:
/// it fails in every background session, unlocked or not.
pub fn keychain() -> Option<Check> {
    if !cfg!(target_os = "macos") {
        return None;
    }
    let console = rustix::fs::stat("/dev/console").ok()?;
    Some(keychain_row(
        console.st_uid == rustix::process::getuid().as_raw(),
    ))
}

fn keychain_row(logged_in: bool) -> Check {
    let id = "keychain";
    if logged_in {
        return ok(id, "You are logged in at this Mac").build();
    }
    warn(id, "No GUI login: the Keychain is locked")
        .detail("Agents cannot use their logins or connection secrets until you log in.")
        .fix(
            "Log in to this Mac once, at its screen or with Screen Sharing.",
            None::<&str>,
        )
        .build()
}

/// Whether sshd answers on this host, so phones and other computers can connect.
pub fn remote_login() -> Check {
    let id = "remote-login";
    let addr = SocketAddr::from((Ipv4Addr::LOCALHOST, SSH_PORT));
    if TcpStream::connect_timeout(&addr, SSH_WAIT).is_ok() {
        return ok(id, "Remote Login is on").build();
    }
    let fix = if cfg!(target_os = "macos") {
        "Turn on Remote Login in System Settings › General › Sharing."
    } else {
        "Start the SSH server."
    };
    warn(id, "Remote Login is off")
        .detail("Other devices cannot reach this host until it is on.")
        .fix(fix, None::<&str>)
        .build()
}

/// Linux: a user unit stops at logout unless the user lingers.
pub async fn linger(user: Option<&str>) -> Option<Check> {
    if cfg!(target_os = "macos") {
        return None;
    }
    let user = user?;
    let out = tokio::process::Command::new("loginctl")
        .args(["show-user", user, "--property=Linger"])
        .output()
        .await
        .ok()?;
    let id = "linger";
    let on = String::from_utf8_lossy(&out.stdout).trim() == "Linger=yes";
    Some(if on {
        ok(id, "muxa keeps running after logout").build()
    } else {
        warn(id, "muxa stops when you log out")
            .detail("systemd ends user services at logout unless the user lingers.")
            .fix(
                "Let muxa run without a login.",
                Some(format!("loginctl enable-linger {user}")),
            )
            .build()
    })
}

#[cfg(test)]
mod tests {
    use muxa_protocol::v2::CheckState;

    use super::*;

    fn state(running: Option<&str>, at_login: bool) -> CheckState {
        daemon(
            &Daemon {
                running: running.map(str::to_owned),
                at_login,
            },
            Path::new("/usr/local/bin/muxa-bridge"),
        )
        .state
    }

    #[test]
    fn no_login_at_the_screen_is_a_warning() {
        assert_eq!(keychain_row(true).state, CheckState::Ok);
        assert_eq!(keychain_row(false).state, CheckState::Warn);
    }

    #[test]
    fn the_daemon_is_ok_only_running_this_version_at_login() {
        let this = env!("CARGO_PKG_VERSION");
        assert_eq!(state(None, true), CheckState::Fail);
        assert_eq!(state(Some("0.0.0-old"), true), CheckState::Warn);
        assert_eq!(state(Some(this), false), CheckState::Warn);
        assert_eq!(state(Some(this), true), CheckState::Ok);
    }

    #[test]
    fn the_apps_copy_is_set_up_from_the_app() {
        let stopped = Daemon {
            running: None,
            at_login: false,
        };
        let app = Path::new("/Applications/Muxa.app/Contents/Helpers/muxa-bridge");
        let fix = daemon(&stopped, app).fix.unwrap();
        assert!(fix.text.contains("Set Up This Mac"), "{}", fix.text);
        assert_eq!(fix.command, None);

        let fix = daemon(&stopped, Path::new("/home/u/.local/bin/muxa-bridge"))
            .fix
            .unwrap();
        assert_eq!(fix.command.as_deref(), Some("muxa-bridge daemon install"));

        let old = Daemon {
            running: Some("0.0.0-old".into()),
            at_login: true,
        };
        let fix = daemon(&old, app).fix.unwrap();
        assert_eq!(
            fix.command,
            Some(format!("{} daemon restart", app.display()))
        );
    }
}
