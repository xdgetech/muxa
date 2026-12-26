//! Git sync of the Library across hosts (ADR 0112 §4). It commits memory
//! only, pulls with a rebase (memory merges by line through `merge=union`)
//! and pushes. A conflict stops it until the user resolves it.

use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::Arc;
use std::time::Duration;

use serde::{Deserialize, Serialize};

use super::Library;

/// How often the daemon syncs while `remote_sync` is on.
pub const EVERY: Duration = Duration::from_secs(15 * 60);
const STATE_FILE: &str = "library-sync.json";
/// Kept in `.git/info/attributes`, so muxa changes no tracked file.
const ATTRIBUTES: [&str; 2] = [
    "workspaces/*/memory/** merge=union",
    "workspaces/*/projects/*/memory/** merge=union",
];
const MEMORY_PATHS: [&str; 2] = [
    ":(glob)workspaces/*/memory/**",
    ":(glob)workspaces/*/projects/*/memory/**",
];

/// The last sync, kept in the state dir.
#[derive(Debug, Default, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SyncState {
    /// Unix seconds of the last sync that finished.
    pub last: Option<u64>,
    /// Why sync stopped; it stays stopped until Sync now succeeds.
    pub problem: Option<String>,
}

/// The Library's git status for Settings.
#[derive(Debug, Default, Clone, PartialEq, Eq)]
pub struct GitStatus {
    /// The remote's URL without credentials; None without one.
    pub remote: Option<String>,
    pub ahead: u32,
    pub behind: u32,
}

fn git(root: &Path) -> Command {
    let mut c = Command::new("git");
    c.arg("-C").arg(root);
    // Never wait for a password prompt in the daemon.
    c.env("GIT_TERMINAL_PROMPT", "0");
    c
}

/// Runs `cmd`; its stderr's first line on a failure. Output never holds file
/// contents, only git's messages.
fn run(mut cmd: Command) -> Result<String, String> {
    let out = cmd.output().map_err(|e| format!("cannot run git: {e}"))?;
    if out.status.success() {
        Ok(String::from_utf8_lossy(&out.stdout).trim().to_owned())
    } else {
        let err = String::from_utf8_lossy(&out.stderr);
        Err(err.lines().next().unwrap_or("git failed").to_owned())
    }
}

/// Blocking. The remote and how far apart the Library is from it.
pub fn status(lib: &Library) -> GitStatus {
    let root = lib.root();
    let remote = run({
        let mut c = git(root);
        c.args(["remote", "get-url", "origin"]);
        c
    })
    .ok()
    .map(|u| without_credentials(&u));
    let counts = run({
        let mut c = git(root);
        c.args(["rev-list", "--left-right", "--count", "HEAD...@{upstream}"]);
        c
    })
    .ok();
    let (ahead, behind) = counts
        .and_then(|c| {
            let mut it = c.split_whitespace().map(|n| n.parse::<u32>().ok());
            Some((it.next()??, it.next()??))
        })
        .unwrap_or((0, 0));
    GitStatus {
        remote,
        ahead,
        behind,
    }
}

/// Pure. `https://user:token@host/x` as `https://host/x`.
pub fn without_credentials(url: &str) -> String {
    let Some((scheme, rest)) = url.split_once("://") else {
        return url.to_owned();
    };
    let authority = &rest[..rest.find('/').unwrap_or(rest.len())];
    match authority.rfind('@') {
        Some(at) => format!("{scheme}://{}", &rest[at + 1..]),
        None => url.to_owned(),
    }
}

/// Blocking. One sync: commit memory, pull with a rebase, push. A conflict
/// aborts the rebase, so the files stay as they were, and is the error.
pub fn sync_once(lib: &Library, host: &str, now: u64) -> Result<(), String> {
    let root = lib.root();
    let top = run({
        let mut c = git(root);
        c.args(["rev-parse", "--show-toplevel"]);
        c
    })
    .map_err(|_| "the Library is not a git repo; clone your Library repo there".to_owned())?;
    if Path::new(&top).canonicalize().ok().as_deref() != Some(root) {
        return Err("the Library must be the top of its own git repo".into());
    }
    keep_attributes(root)?;
    // git refuses a pathspec that matches nothing.
    let mut paths = Vec::new();
    for path in MEMORY_PATHS {
        let mut c = git(root);
        c.args(["ls-files", "--cached", "--others", "--", path]);
        if !run(c)?.is_empty() {
            paths.push(path);
        }
    }
    run({
        let mut c = git(root);
        c.args(["add", "-A", "--"]).args(&paths);
        c
    })?;
    let staged = git(root)
        .args(["diff", "--cached", "--quiet", "--"])
        .args(&paths)
        .status()
        .map_err(|e| format!("cannot run git: {e}"))?;
    if !paths.is_empty() && !staged.success() {
        let (y, m, d) = crate::utc::date(now);
        let message = format!("memory: {host} {y:04}-{m:02}-{d:02}");
        let mut c = git(root);
        if run({
            let mut c = git(root);
            c.args(["config", "user.email"]);
            c
        })
        .is_err()
        {
            c.args(["-c", "user.name=muxa", "-c", "user.email=muxa@localhost"]);
        }
        c.args(["commit", "-q", "-m", &message, "--only", "--"])
            .args(&paths);
        run(c)?;
    }
    let has_upstream = run({
        let mut c = git(root);
        c.args(["rev-parse", "--abbrev-ref", "@{upstream}"]);
        c
    })
    .is_ok();
    if !has_upstream {
        return Err("the Library's branch has no upstream; push it once with git push -u".into());
    }
    let pulled = run({
        let mut c = git(root);
        c.args(["pull", "-q", "--rebase", "--autostash"]);
        c
    });
    if pulled.is_err() {
        let files = run({
            let mut c = git(root);
            c.args(["diff", "--name-only", "--diff-filter=U"]);
            c
        })
        .unwrap_or_default();
        let _ = run({
            let mut c = git(root);
            c.args(["rebase", "--abort"]);
            c
        });
        let files = files.lines().collect::<Vec<_>>().join(", ");
        return Err(if files.is_empty() {
            format!("Library sync stopped: the pull failed on {host}")
        } else {
            format!("Library sync stopped: resolve {files} on {host}")
        });
    }
    run({
        let mut c = git(root);
        c.args(["push", "-q"]);
        c
    })
    .map(drop)
}

fn keep_attributes(root: &Path) -> Result<(), String> {
    let dir = run({
        let mut c = git(root);
        c.args(["rev-parse", "--git-path", "info"]);
        c
    })?;
    let dir = root.join(dir);
    std::fs::create_dir_all(&dir).map_err(|e| format!("cannot create {}: {e}", dir.display()))?;
    let path = dir.join("attributes");
    let current = std::fs::read_to_string(&path).unwrap_or_default();
    let missing: Vec<&str> = ATTRIBUTES
        .into_iter()
        .filter(|a| !current.lines().any(|l| l.trim() == *a))
        .collect();
    if missing.is_empty() {
        return Ok(());
    }
    let mut text = current;
    if !text.is_empty() && !text.ends_with('\n') {
        text.push('\n');
    }
    for line in missing {
        text.push_str(line);
        text.push('\n');
    }
    std::fs::write(&path, text).map_err(|e| format!("cannot write {}: {e}", path.display()))
}

fn state_path(state_dir: &Path) -> PathBuf {
    state_dir.join(STATE_FILE)
}

pub fn read_state(state_dir: &Path) -> SyncState {
    std::fs::read(state_path(state_dir))
        .ok()
        .and_then(|b| serde_json::from_slice(&b).ok())
        .unwrap_or_default()
}

fn write_state(state_dir: &Path, state: &SyncState) {
    let path = state_path(state_dir);
    let tmp = state_dir.join(format!(".{STATE_FILE}.tmp"));
    let written = serde_json::to_vec_pretty(state)
        .map_err(|e| e.to_string())
        .and_then(|b| std::fs::write(&tmp, b).map_err(|e| e.to_string()))
        .and_then(|()| std::fs::rename(&tmp, &path).map_err(|e| e.to_string()));
    if let Err(e) = written {
        tracing::warn!(error = %e, "the Library sync state was not kept");
    }
}

/// Blocking. One sync of `lib`, noted in the state dir.
pub fn sync_at(state_dir: &Path, lib: &Library, host: &str) -> SyncState {
    let mut state = read_state(state_dir);
    let now = crate::records::now();
    match sync_once(lib, host, now) {
        Ok(()) => {
            state.last = Some(now);
            state.problem = None;
            tracing::info!("the Library synced");
        }
        Err(problem) => {
            tracing::warn!(error = %problem, "the Library did not sync");
            state.problem = Some(problem);
        }
    }
    write_state(state_dir, &state);
    state
}

/// Blocking. The timer's sync: only with `remote_sync` on and no problem
/// standing. Sync now uses [`sync_at`].
fn timed(config: &crate::config::Config, host: &str) -> Result<(), String> {
    let state_dir = config
        .state_dir
        .as_deref()
        .ok_or("this host has no state dir")?;
    let all = config.load_workspaces()?;
    if !all.library().remote_sync || read_state(state_dir).problem.is_some() {
        return Ok(());
    }
    let lib = Library::open(all.library()).ok_or("this host has no Library folder")?;
    sync_at(state_dir, &lib, host);
    Ok(())
}

/// Syncs every [`EVERY`] while `[library] remote_sync` is on.
pub fn spawn(config: Arc<crate::config::Config>, host: String) {
    tokio::spawn(async move {
        let mut tick = tokio::time::interval(EVERY);
        tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
        loop {
            tick.tick().await;
            let (config, host) = (Arc::clone(&config), host.clone());
            let done = tokio::task::spawn_blocking(move || timed(&config, &host)).await;
            if let Ok(Err(e)) = done {
                tracing::info!(error = %e, "no Library sync");
            }
        }
    });
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::library::tests::{temp, write};

    fn sh(dir: &Path, args: &[&str]) {
        let ok = Command::new("git")
            .arg("-C")
            .arg(dir)
            .args([
                "-c",
                "user.name=t",
                "-c",
                "user.email=t@t",
                "-c",
                "init.defaultBranch=main",
            ])
            .args(args)
            .output()
            .unwrap();
        assert!(
            ok.status.success(),
            "{args:?}: {}",
            String::from_utf8_lossy(&ok.stderr)
        );
    }

    fn clone(base: &Path, remote: &Path, name: &str) -> PathBuf {
        let dir = base.join(name);
        sh(base, &["clone", "-q", &remote.to_string_lossy(), name]);
        sh(&dir, &["config", "user.name", "t"]);
        sh(&dir, &["config", "user.email", "t@t"]);
        dir.canonicalize().unwrap()
    }

    fn read(path: &Path) -> String {
        std::fs::read_to_string(path).unwrap()
    }

    #[test]
    fn memory_from_two_hosts_merges_and_nothing_else_is_committed() {
        let base = temp("sync");
        let remote = base.join("remote.git");
        sh(
            &base,
            &[
                "init",
                "-q",
                "--bare",
                "-b",
                "main",
                &remote.to_string_lossy(),
            ],
        );
        let seed = clone(&base, &remote, "seed");
        write(&seed.join("INSTRUCTIONS.md"), "hi\n");
        write(&seed.join("workspaces/app/memory/MEMORY.md"), "- one\n");
        sh(&seed, &["add", "-A"]);
        sh(&seed, &["commit", "-q", "-m", "seed"]);
        sh(&seed, &["push", "-q", "-u", "origin", "main"]);
        let a = clone(&base, &remote, "a");
        let b = clone(&base, &remote, "b");

        write(
            &a.join("workspaces/app/memory/MEMORY.md"),
            "- one\n- from a\n",
        );
        write(&a.join("INSTRUCTIONS.md"), "edited, not committed\n");
        sync_once(&Library::at(&a), "host-a", 0).unwrap();
        write(
            &b.join("workspaces/app/memory/MEMORY.md"),
            "- one\n- from b\n",
        );
        write(&b.join("workspaces/app/memory/b.md"), "b topic\n");
        let project = "workspaces/app/projects/Tax/memory/MEMORY.md";
        write(&b.join(project), "- tax\n");
        sync_once(&Library::at(&b), "host-b", 0).unwrap();
        sync_once(&Library::at(&a), "host-a", 0).unwrap();

        let merged = read(&a.join("workspaces/app/memory/MEMORY.md"));
        assert!(
            merged.contains("- from a") && merged.contains("- from b"),
            "{merged}"
        );
        assert_eq!(read(&a.join("workspaces/app/memory/b.md")), "b topic\n");
        assert_eq!(read(&a.join(project)), "- tax\n");
        assert_eq!(read(&a.join("INSTRUCTIONS.md")), "edited, not committed\n");
        assert_eq!(
            read(&b.join("INSTRUCTIONS.md")),
            "hi\n",
            "instructions were not pushed"
        );
        let log = Command::new("git")
            .arg("-C")
            .arg(&a)
            .args(["log", "--format=%s"])
            .output()
            .unwrap();
        let log = String::from_utf8_lossy(&log.stdout);
        assert!(log.contains("memory: host-a 1970-01-01"), "{log}");
        assert!(log.contains("memory: host-b"), "{log}");
        let st = status(&Library::at(&a));
        assert_eq!((st.ahead, st.behind), (0, 0));
        assert!(st.remote.is_some());
    }

    #[test]
    fn a_conflict_stops_sync_and_leaves_the_files() {
        let base = temp("sync-conflict");
        let remote = base.join("remote.git");
        sh(
            &base,
            &[
                "init",
                "-q",
                "--bare",
                "-b",
                "main",
                &remote.to_string_lossy(),
            ],
        );
        let seed = clone(&base, &remote, "seed");
        write(&seed.join("rules/x.md"), "one\n");
        write(&seed.join("workspaces/app/memory/MEMORY.md"), "- one\n");
        sh(&seed, &["add", "-A"]);
        sh(&seed, &["commit", "-q", "-m", "seed"]);
        sh(&seed, &["push", "-q", "-u", "origin", "main"]);
        let a = clone(&base, &remote, "a");
        // The user commits a rule on each host; they clash.
        write(&seed.join("rules/x.md"), "two\n");
        sh(&seed, &["commit", "-q", "-am", "two"]);
        sh(&seed, &["push", "-q"]);
        write(&a.join("rules/x.md"), "three\n");
        sh(&a, &["commit", "-q", "-am", "three"]);
        let err = sync_once(&Library::at(&a), "host-a", 0).unwrap_err();
        assert!(err.contains("resolve rules/x.md on host-a"), "{err}");
        assert_eq!(read(&a.join("rules/x.md")), "three\n");
        assert!(
            !a.join(".git/rebase-merge").exists(),
            "the rebase was aborted"
        );
    }

    #[test]
    fn a_remote_url_shows_no_credentials() {
        assert_eq!(
            without_credentials("https://me:tok@example.com/lib.git"),
            "https://example.com/lib.git"
        );
        assert_eq!(
            without_credentials("git@example.com:me/lib.git"),
            "git@example.com:me/lib.git"
        );
        assert_eq!(
            without_credentials("https://example.com/a@b"),
            "https://example.com/a@b"
        );
    }
}
