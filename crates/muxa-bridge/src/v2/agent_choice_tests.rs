use std::path::PathBuf;

use super::*;

/// Puts an executable `name` that does nothing into `bin`.
pub(crate) fn program(bin: &Path, name: &str) {
    use std::os::unix::fs::PermissionsExt;
    std::fs::create_dir_all(bin).unwrap();
    let file = bin.join(name);
    std::fs::write(&file, "#!/bin/sh\n").unwrap();
    std::fs::set_permissions(&file, std::fs::Permissions::from_mode(0o755)).unwrap();
}

/// A temp home with a `bin` that holds `programs`.
struct Machine {
    home: PathBuf,
}

impl Machine {
    fn new(name: &str, programs: &[&str]) -> Self {
        let home = std::env::temp_dir().join(format!("muxa-choice-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&home);
        std::fs::create_dir_all(home.join("root")).unwrap();
        for p in programs {
            program(&home.join("bin"), p);
        }
        Machine { home }
    }

    /// `why_not` for the Workspace `w` with `extra` in its table.
    fn why(&self, top: &str, extra: &str, kind: WorkerAgent) -> Option<String> {
        let file = self.home.join("workspaces.toml");
        let root = self.home.join("root");
        let text = format!(
            "{top}[[workspace]]\nname = \"w\"\nroot = \"{}\"\n{extra}",
            root.display()
        );
        std::fs::write(&file, text).unwrap();
        let config = crate::config::Config {
            state_dir: None,
            workspaces: Some(file),
            home: Some(self.home.clone()),
        };
        let all = config.load_workspaces().unwrap();
        let bin = self.home.join("bin");
        let host = OnHost {
            subscriptions: all.subscriptions(),
            path: Some(bin.as_os_str()),
            home: Some(&self.home),
        };
        why_not(all.get("w").unwrap(), kind, &host)
    }
}

impl Drop for Machine {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.home);
    }
}

const SUBS: &str = "[[subscription]]\nname = \"work\"\nagent = \"claude-code\"\nhome = \"~/c\"\n\
                    [[subscription]]\nname = \"gpt\"\nagent = \"codex\"\nhome = \"~/x\"\n";

#[test]
fn a_missing_program_or_login_says_what_to_do() {
    let none = Machine::new("none", &[]);
    let why = none.why("", "", WorkerAgent::Codex).unwrap();
    assert!(why.contains("Codex is not installed"), "{why}");

    let m = Machine::new("login", &["codex", "claude"]);
    let why = m.why("", "", WorkerAgent::Codex).unwrap();
    assert!(why.contains("Run `codex` there and log in"), "{why}");
    std::fs::create_dir_all(m.home.join(".codex")).unwrap();
    assert_eq!(m.why("", "", WorkerAgent::Codex), None);

    // A Workspace that lists logins uses only those.
    let one = "subscriptions = [\"work\"]\n";
    let why = m.why(SUBS, one, WorkerAgent::Codex).unwrap();
    assert!(why.contains("\"w\" has no Codex login"), "{why}");
    let both = "subscriptions = [\"work\", \"gpt\"]\n";
    assert_eq!(m.why(SUBS, both, WorkerAgent::Codex), None);
    let gpt = "subscriptions = [\"gpt\"]\n[workspace.agent]\ncommand = \"codex\"\n";
    let why = m.why(SUBS, gpt, WorkerAgent::ClaudeCode).unwrap();
    assert!(why.contains("has no Claude Code login"), "{why}");
}

#[test]
fn an_mcp_server_codex_cannot_use_is_a_reason_for_codex_only() {
    let m = Machine::new("sse", &["codex", "claude"]);
    for login in [".codex", ".claude"] {
        std::fs::create_dir_all(m.home.join(login)).unwrap();
    }
    let sse =
        "[[workspace.mcp]]\nname = \"old\"\nurl = \"https://example.com/sse\"\ntype = \"sse\"\n";
    let why = m.why("", sse, WorkerAgent::Codex).unwrap();
    assert!(why.contains("SSE server"), "{why}");
    assert_eq!(m.why("", sse, WorkerAgent::ClaudeCode), None);
}
