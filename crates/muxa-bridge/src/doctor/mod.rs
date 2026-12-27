//! The host check (ADR 0111): `muxa-bridge doctor` and the daemon's
//! `host-check`. It reports what a host still needs before its first Task.
//! No env value, secret or file content goes into a check.

mod folders;
mod roots;
mod system;
pub mod tools;

use std::ffi::OsString;
use std::path::PathBuf;
use std::process::ExitCode;

use muxa_protocol::v2::{Check, CheckState, Fix, HostCheck};

use crate::config::Config;
pub use system::Daemon;

/// What a check needs to know about where it runs.
pub struct Input {
    /// `hc`, or `MUXA_HC`.
    pub hc: String,
    pub config: Config,
    pub daemon: Daemon,
    /// The `PATH` agents start with.
    pub path: Option<OsString>,
    pub user: Option<String>,
    /// This binary, named in a privacy fix.
    pub bridge: PathBuf,
}

/// Runs every check. Order: the service, the programs, the folders, the network.
pub async fn run(input: Input) -> HostCheck {
    let path = input.path.as_deref();
    let home = input.config.home.as_deref();
    let claude = tools::Agent::claude(home, tools::claude_keychain_item().await);
    let codex = tools::Agent::codex(home);
    let no_agent = !claude.installed(path) && !codex.installed(path);

    let mut checks = vec![
        system::daemon(&input.daemon, &input.bridge),
        tools::hc(&input.hc).await,
        tools::git(path).await,
        claude.check(path, no_agent),
        codex.check(path, false),
    ];
    checks.extend(system::keychain());

    let config = input.config.clone();
    let bridge = input.bridge.clone();
    let (folders, suggested_roots) =
        tokio::task::spawn_blocking(move || folder_checks(&config, &bridge))
            .await
            .unwrap_or_else(|e| {
                let row = fail("state-dir", "The folder checks did not finish")
                    .detail(e.to_string())
                    .build();
                (vec![row], Vec::new())
            });
    checks.extend(folders);
    checks.extend(system::linger(input.user.as_deref()).await);
    HostCheck {
        checks,
        suggested_roots,
    }
}

/// Blocking: reads the workspaces file and lists folders.
fn folder_checks(
    config: &Config,
    bridge: &std::path::Path,
) -> (Vec<Check>, Vec<muxa_protocol::v2::SuggestedRoot>) {
    let loaded = config.load_workspaces();
    let mut checks = vec![
        folders::state_dir(config.state_dir.as_deref()),
        folders::workspaces(&loaded),
    ];
    let mut suggested = Vec::new();
    if let Ok(w) = &loaded {
        checks.extend(folders::roots(w, bridge));
        checks.extend(folders::build_disk(w.host_build().dir.as_deref()));
        checks.extend(folders::secrets(w));
        if let Some(home) = &config.home {
            let used: Vec<&std::path::Path> = w.all().iter().map(|ws| ws.root.as_path()).collect();
            suggested = roots::suggested(home, &used);
        }
    }
    checks.push(system::remote_login());
    (checks, suggested)
}

/// `muxa-bridge doctor [--json]`: exits 1 when a check fails.
pub fn main(args: crate::args::Args, json: bool) -> ExitCode {
    let setup = crate::Setup::new(args);
    let runtime = match tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
    {
        Ok(rt) => rt,
        Err(e) => {
            eprintln!("muxa-bridge doctor: cannot start the runtime: {e}");
            return ExitCode::FAILURE;
        }
    };
    let report = runtime.block_on(async {
        let daemon = crate::daemon::observe(setup.daemon_dir.as_deref()).await;
        run(Input {
            hc: hc_program(),
            config: (*setup.config).clone(),
            daemon,
            path: std::env::var_os("PATH"),
            user: std::env::var("USER").ok(),
            bridge: std::env::current_exe().unwrap_or_else(|_| "muxa-bridge".into()),
        })
        .await
    });
    let printed = if json {
        serde_json::to_string_pretty(&report).map(|text| println!("{text}"))
    } else {
        println!("{}", text(&report));
        Ok(())
    };
    if let Err(e) = printed {
        eprintln!("muxa-bridge doctor: {e}");
        return ExitCode::FAILURE;
    }
    if report.worst() == CheckState::Fail {
        ExitCode::FAILURE
    } else {
        ExitCode::SUCCESS
    }
}

/// The program the daemon runs: `MUXA_HC`, else the `hc` beside this binary
/// (the Mac app's Helpers, or the one `install.sh` put there), else `hc`.
pub fn hc_program() -> String {
    let beside = std::env::current_exe()
        .ok()
        .and_then(|exe| exe.parent().map(|d| d.join("hc")))
        .filter(|p| p.is_file());
    choose_hc(std::env::var("MUXA_HC").ok(), beside)
}

fn choose_hc(env: Option<String>, beside: Option<PathBuf>) -> String {
    env.or_else(|| beside.map(|p| p.display().to_string()))
        .unwrap_or_else(|| "hc".to_owned())
}

/// The report for a terminal: one line per check, its fix indented below.
pub fn text(report: &HostCheck) -> String {
    let mut out = String::new();
    for c in &report.checks {
        let mark = match c.state {
            CheckState::Ok => "ok  ",
            CheckState::Warn => "warn",
            CheckState::Fail => "FAIL",
        };
        out.push_str(&format!("{mark}  {}", c.title));
        if !c.detail.is_empty() {
            out.push_str(&format!(": {}", c.detail));
        }
        out.push('\n');
        if let Some(fix) = &c.fix {
            out.push_str(&format!("      {}\n", fix.text));
            if let Some(cmd) = &fix.command {
                out.push_str(&format!("      $ {cmd}\n"));
            }
        }
    }
    if !report.suggested_roots.is_empty() {
        let roots: Vec<String> = report
            .suggested_roots
            .iter()
            .map(|r| format!("{} ({} repos)", r.path, r.repos))
            .collect();
        out.push_str(&format!(
            "\nFolders with repos for a first Workspace: {}\n",
            roots.join(", ")
        ));
    }
    out
}

/// A check being built: `ok("git", "git 2.47").detail(…).build()`.
pub(crate) struct Row(Check);

impl Row {
    pub fn detail(mut self, detail: impl Into<String>) -> Self {
        self.0.detail = detail.into();
        self
    }

    pub fn fix(mut self, text: impl Into<String>, command: Option<impl Into<String>>) -> Self {
        self.0.fix = Some(Fix {
            text: text.into(),
            command: command.map(Into::into),
        });
        self
    }

    pub fn build(self) -> Check {
        self.0
    }
}

fn row(state: CheckState, id: &str, title: impl Into<String>) -> Row {
    Row(Check {
        id: id.to_owned(),
        state,
        title: title.into(),
        detail: String::new(),
        fix: None,
    })
}

pub(crate) fn ok(id: &str, title: impl Into<String>) -> Row {
    row(CheckState::Ok, id, title)
}

pub(crate) fn warn(id: &str, title: impl Into<String>) -> Row {
    row(CheckState::Warn, id, title)
}

pub(crate) fn fail(id: &str, title: impl Into<String>) -> Row {
    row(CheckState::Fail, id, title)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn muxa_hc_wins_then_the_hc_beside_the_bridge() {
        let beside = Some(PathBuf::from("/Applications/Muxa.app/Contents/Helpers/hc"));
        assert_eq!(choose_hc(Some("/x/hc".into()), beside.clone()), "/x/hc");
        assert_eq!(
            choose_hc(None, beside),
            "/Applications/Muxa.app/Contents/Helpers/hc"
        );
        assert_eq!(choose_hc(None, None), "hc");
    }

    #[tokio::test]
    async fn a_bare_host_reports_each_missing_part_and_no_secret() {
        let home = std::env::temp_dir().join(format!("muxa-doctor-run-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&home);
        std::fs::create_dir_all(home.join("Projects/app/.git")).unwrap();
        let report = run(Input {
            hc: "/nonexistent/muxa-test-hc".into(),
            config: Config {
                state_dir: Some(home.join("state")),
                workspaces: Some(home.join("workspaces.toml")),
                home: Some(home.clone()),
            },
            daemon: Daemon {
                running: None,
                at_login: false,
            },
            path: Some(home.join("bin").into_os_string()),
            user: None,
            bridge: "/b/muxa-bridge".into(),
        })
        .await;
        let state = |id: &str| report.checks.iter().find(|c| c.id == id).map(|c| c.state);
        assert_eq!(state("daemon"), Some(CheckState::Fail));
        assert_eq!(state("hc"), Some(CheckState::Fail));
        assert_eq!(state("git"), Some(CheckState::Fail));
        assert_eq!(state("claude"), Some(CheckState::Fail), "no agent at all");
        assert_eq!(state("codex"), Some(CheckState::Warn));
        assert_eq!(state("state-dir"), Some(CheckState::Ok));
        assert_eq!(state("workspaces"), Some(CheckState::Warn));
        assert_eq!(report.suggested_roots.len(), 1);
        assert_eq!(report.worst(), CheckState::Fail);
        let printed = text(&report);
        assert!(printed.contains("FAIL  muxa is not running"), "{printed}");
        assert!(printed.contains("~/Projects (1 repos)"), "{printed}");
        std::fs::remove_dir_all(&home).unwrap();
    }
}
