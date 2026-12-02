//! Checks of the programs a host runs: herdr-core, git and the agents.
//! A login is found by the file or Keychain item the agent keeps it in;
//! no secret is read.

use std::ffi::OsStr;
use std::path::{Path, PathBuf};
use std::time::Duration;

use muxa_protocol::v2::Check;
#[cfg(test)]
use muxa_protocol::v2::CheckState;

use super::{fail, ok, warn};

/// How long `hc connect` may take to say hello.
const HC_WAIT: Duration = Duration::from_secs(5);
const CLAUDE_INSTALL: &str = "curl -fsSL https://claude.ai/install.sh | bash";
const CODEX_INSTALL: &str = "npm install -g @openai/codex";
/// Where Claude Code keeps its login on macOS.
const CLAUDE_KEYCHAIN_ITEM: &str = "Claude Code-credentials";

/// The first executable `name` on `path` (a `PATH` value).
pub fn find(name: &str, path: Option<&OsStr>) -> Option<PathBuf> {
    let program = Path::new(name);
    if program.is_absolute() {
        return is_executable(program).then(|| program.to_owned());
    }
    std::env::split_paths(path?)
        .map(|dir| dir.join(name))
        .find(|p| is_executable(p))
}

fn is_executable(path: &Path) -> bool {
    use std::os::unix::fs::PermissionsExt;
    std::fs::metadata(path).is_ok_and(|m| m.is_file() && m.permissions().mode() & 0o111 != 0)
}

/// herdr-core's own installer (Apache-2.0), at the version muxa was tested with.
fn hc_install() -> String {
    format!(
        "curl -fsSL https://releases.herdr.dev/core/install.sh | HC_VERSION={} sh",
        muxa_herdr::TESTED_VERSION
    )
}

/// `hc connect`'s hello: found, the protocol generation and features, and
/// the version against [`muxa_herdr::TESTED_VERSION`].
pub async fn hc(program: &str) -> Check {
    let id = "hc";
    let probe = tokio::time::timeout(HC_WAIT, muxa_herdr::Client::spawn(program, &["connect"]));
    let client = match probe.await {
        Err(_) => {
            return fail(id, "The terminal engine does not answer")
                .detail(format!(
                    "`{program} connect` gave no hello within {}s.",
                    HC_WAIT.as_secs()
                ))
                .build();
        }
        Ok(Err(muxa_herdr::Error::Spawn { .. })) => {
            return fail(id, "The terminal engine is not installed")
                .detail("muxa runs every agent in herdr-core (`hc`).")
                .fix("Install herdr-core, then restart muxa.", Some(hc_install()))
                .build();
        }
        Ok(Err(e)) => {
            return fail(id, "The terminal engine cannot be used")
                .detail(e.to_string())
                .fix(
                    "Install the herdr-core version muxa was tested with.",
                    Some(hc_install()),
                )
                .build();
        }
        Ok(Ok(client)) => client,
    };
    let version = client.version().to_owned();
    if version == muxa_herdr::TESTED_VERSION {
        ok(id, format!("Terminal engine {version}"))
            .detail("The version muxa was tested with.")
            .build()
    } else {
        warn(id, format!("Terminal engine {version}"))
            .detail(format!(
                "muxa was tested with {}. It may still work.",
                muxa_herdr::TESTED_VERSION
            ))
            .build()
    }
}

/// `git --version`.
pub async fn git(path: Option<&OsStr>) -> Check {
    let Some(git) = find("git", path) else {
        return fail("git", "git is not installed")
            .detail("Tasks make their worktrees with git.")
            .fix(
                "Install git: on macOS run `xcode-select --install`.",
                Some("xcode-select --install"),
            )
            .build();
    };
    let out = tokio::process::Command::new(&git)
        .arg("--version")
        .output()
        .await;
    match out {
        Ok(o) if o.status.success() => {
            let text = String::from_utf8_lossy(&o.stdout);
            let version = text.trim().trim_start_matches("git version ").trim();
            ok("git", format!("git {version}")).build()
        }
        _ => fail("git", "git does not run")
            .detail(format!("`{} --version` failed.", git.display()))
            .build(),
    }
}

/// One agent: whether it is installed and whether a login exists.
pub struct Agent {
    pub id: &'static str,
    pub name: &'static str,
    pub program: &'static str,
    pub install: &'static str,
    /// True when a login exists.
    pub logged_in: bool,
}

impl Agent {
    pub fn claude(home: Option<&Path>, keychain_item: bool) -> Self {
        let file = home.is_some_and(|h| h.join(".claude/.credentials.json").is_file());
        Agent {
            id: "claude",
            name: "Claude Code",
            program: "claude",
            install: CLAUDE_INSTALL,
            logged_in: file || keychain_item,
        }
    }

    pub fn codex(home: Option<&Path>) -> Self {
        Agent {
            id: "codex",
            name: "Codex",
            program: "codex",
            install: CODEX_INSTALL,
            logged_in: home.is_some_and(|h| h.join(".codex/auth.json").is_file()),
        }
    }

    /// `required`: no other agent is installed, so this one is missing for real.
    pub fn check(&self, path: Option<&OsStr>, required: bool) -> Check {
        let installed = find(self.program, path).is_some();
        match (installed, self.logged_in) {
            (false, _) => {
                let row = if required { fail } else { warn };
                row(self.id, format!("{} is not installed", self.name))
                    .detail(if required {
                        "Install an agent to run Tasks."
                    } else {
                        "Optional. Install it to pick it for a Workspace."
                    })
                    .fix(format!("Install {}.", self.name), Some(self.install))
                    .build()
            }
            (true, false) => warn(self.id, format!("{} is not logged in", self.name))
                .detail("Log in once. The login opens in a terminal on this host.")
                .fix(
                    format!("Run `{}` on this host and log in.", self.program),
                    None::<&str>,
                )
                .build(),
            (true, true) => ok(self.id, format!("{} is installed", self.name))
                .detail("Logged in.")
                .build(),
        }
    }

    pub fn installed(&self, path: Option<&OsStr>) -> bool {
        find(self.program, path).is_some()
    }
}

/// Whether the login Keychain holds Claude Code's item. `security` prints
/// the item's attributes only, never the secret, without `-g` or `-w`.
pub async fn claude_keychain_item() -> bool {
    if !cfg!(target_os = "macos") {
        return false;
    }
    tokio::process::Command::new("/usr/bin/security")
        .args(["find-generic-password", "-s", CLAUDE_KEYCHAIN_ITEM])
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::null())
        .status()
        .await
        .is_ok_and(|s| s.success())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn bin_dir(name: &str, programs: &[&str]) -> PathBuf {
        use std::os::unix::fs::PermissionsExt;
        let dir = std::env::temp_dir().join(format!("muxa-doctor-{}-{name}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        for p in programs {
            let file = dir.join(p);
            std::fs::write(&file, "#!/bin/sh\n").unwrap();
            std::fs::set_permissions(&file, std::fs::Permissions::from_mode(0o755)).unwrap();
        }
        dir
    }

    #[test]
    fn a_program_is_found_only_when_executable() {
        let dir = bin_dir("find", &["claude"]);
        std::fs::write(dir.join("codex"), "not executable").unwrap();
        let path = dir.as_os_str();
        assert_eq!(find("claude", Some(path)), Some(dir.join("claude")));
        assert_eq!(find("codex", Some(path)), None);
        assert_eq!(find("claude", None), None);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_missing_agent_fails_only_when_no_other_is_installed() {
        let dir = bin_dir("agents", &[]);
        let codex = Agent::codex(Some(&dir));
        let path = Some(dir.as_os_str());
        assert_eq!(codex.check(path, false).state, CheckState::Warn);
        assert_eq!(codex.check(path, true).state, CheckState::Fail);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn an_installed_agent_reports_its_login_from_its_file() {
        let dir = bin_dir("login", &["codex"]);
        let path = Some(dir.as_os_str());
        assert_eq!(
            Agent::codex(Some(&dir)).check(path, false).title,
            "Codex is not logged in"
        );
        std::fs::create_dir_all(dir.join(".codex")).unwrap();
        std::fs::write(dir.join(".codex/auth.json"), "{}").unwrap();
        assert_eq!(
            Agent::codex(Some(&dir)).check(path, false).state,
            CheckState::Ok
        );
        std::fs::remove_dir_all(&dir).unwrap();
    }

    /// The apps tell the states apart by the fix: only a missing agent has a
    /// command, the install (PROTOCOL-v2.md, Host check).
    #[test]
    fn only_a_missing_agent_has_a_fix_command() {
        let dir = bin_dir("fixes", &[]);
        let path = Some(dir.as_os_str());
        let command = |c: Check| c.fix.and_then(|f| f.command);
        assert!(command(Agent::codex(Some(&dir)).check(path, false)).is_some());
        let installed = bin_dir("fixes-installed", &["codex"]);
        let path = Some(installed.as_os_str());
        let logged_out = Agent::codex(Some(&installed)).check(path, false);
        assert_ne!(logged_out.state, CheckState::Ok);
        assert_eq!(command(logged_out), None);
        std::fs::remove_dir_all(&dir).unwrap();
        std::fs::remove_dir_all(&installed).unwrap();
    }

    #[tokio::test]
    async fn a_missing_hc_names_the_installer_at_the_tested_version() {
        let check = hc("/nonexistent/muxa-test-hc").await;
        assert_eq!(check.state, CheckState::Fail);
        assert_eq!(
            check.fix.and_then(|f| f.command).as_deref(),
            Some(
                format!(
                    "curl -fsSL https://releases.herdr.dev/core/install.sh | HC_VERSION={} sh",
                    muxa_herdr::TESTED_VERSION
                )
                .as_str()
            )
        );
    }

    #[tokio::test]
    async fn an_hc_that_does_not_say_hello_cannot_be_used() {
        let check = hc("/usr/bin/true").await;
        assert_eq!(
            (check.state, check.title.as_str()),
            (CheckState::Fail, "The terminal engine cannot be used")
        );
    }

    #[tokio::test]
    async fn no_git_on_the_path_fails() {
        let dir = bin_dir("nogit", &[]);
        assert_eq!(git(Some(dir.as_os_str())).await.state, CheckState::Fail);
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
