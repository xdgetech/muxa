//! Stops what a paused or closed Task left running in its places (ADR 0108):
//! processes whose working directory is inside a folder or branch worktree,
//! such as dev servers an agent started. A process on a terminal stays: a
//! live session runs it, and every terminal of the Task has already ended.

use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::time::Duration;

use muxa_protocol::v2::{Place, PlaceKind};
use tokio::process::Command;
use tokio::time::Instant;

use super::git;

/// How long a process has to end after TERM before it gets KILL.
pub const TERM_WAIT: Duration = Duration::from_secs(5);
const POLL: Duration = Duration::from_millis(200);

/// One line of `ps`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct Proc {
    pub pid: u32,
    pub ppid: u32,
    pub on_terminal: bool,
}

#[derive(Debug, Default, PartialEq, Eq)]
pub(crate) struct Stopped {
    /// Ended after TERM.
    pub ended: usize,
    /// Still ran after the wait and got KILL.
    pub killed: usize,
}

/// Stops every process left in the folders and branch worktrees of
/// `places`. Read-only places, checkouts and main checkouts are shared and
/// never searched. Failures are logged: the caller goes on either way.
pub async fn stop_in(places: &[Place]) -> Stopped {
    let dirs = owned_dirs(places).await;
    if dirs.is_empty() {
        return Stopped::default();
    }
    let found = tokio::task::spawn_blocking(move || find(&dirs, std::process::id())).await;
    let pids = match found {
        Ok(Ok(pids)) => pids,
        Ok(Err(e)) => {
            tracing::warn!(error = %e, "cannot list the processes in a Task's places");
            return Stopped::default();
        }
        Err(e) => {
            tracing::warn!(error = %e, "cannot list the processes in a Task's places");
            return Stopped::default();
        }
    };
    if pids.is_empty() {
        return Stopped::default();
    }
    let stopped = stop(&pids, TERM_WAIT).await;
    tracing::info!(
        ended = stopped.ended,
        killed = stopped.killed,
        "stopped the processes left in a Task's places"
    );
    stopped
}

async fn owned_dirs(places: &[Place]) -> Vec<PathBuf> {
    let mut out = Vec::new();
    for p in places {
        let path = Path::new(&p.path);
        let owned = match p.kind {
            PlaceKind::Folder => true,
            PlaceKind::Branch => !is_main_checkout(path).await,
            PlaceKind::Read | PlaceKind::Checkout => false,
        };
        if owned && path.exists() {
            out.push(canonical(path));
        }
    }
    out
}

async fn is_main_checkout(path: &Path) -> bool {
    git::main_checkout(path)
        .await
        .is_ok_and(|main| canonical(&main) == canonical(path))
}

/// Blocking: the pids to stop in `dirs`, never `me` or its ancestors.
fn find(dirs: &[PathBuf], me: u32) -> Result<Vec<u32>, String> {
    let procs = list()?;
    let cwds = crate::agents::all_process_cwds().map_err(|e| e.to_string())?;
    Ok(targets(&procs, &cwds, dirs, me))
}

/// The processes whose working directory is inside one of `dirs` and that
/// run on no terminal, except `me` and its ancestors.
pub(crate) fn targets(
    procs: &[Proc],
    cwds: &HashMap<u32, PathBuf>,
    dirs: &[PathBuf],
    me: u32,
) -> Vec<u32> {
    let parent: HashMap<u32, u32> = procs.iter().map(|p| (p.pid, p.ppid)).collect();
    let mut mine = HashSet::new();
    let mut at = Some(me);
    while let Some(pid) = at.filter(|p| *p > 1 && mine.insert(*p)) {
        at = parent.get(&pid).copied();
    }
    let mut out: Vec<u32> = procs
        .iter()
        .filter(|p| p.pid > 1 && !p.on_terminal && !mine.contains(&p.pid))
        .filter(|p| {
            cwds.get(&p.pid)
                .is_some_and(|cwd| dirs.iter().any(|d| cwd.starts_with(d)))
        })
        .map(|p| p.pid)
        .collect();
    out.sort_unstable();
    out
}

fn list() -> Result<Vec<Proc>, String> {
    let out = std::process::Command::new("ps")
        .args(["-A", "-o", "pid=,ppid=,tty="])
        .output()
        .map_err(|e| format!("cannot run ps: {e}"))?;
    if !out.status.success() {
        return Err(format!("ps exited with {}", out.status));
    }
    Ok(parse_ps(&String::from_utf8_lossy(&out.stdout)))
}

/// Lines of `pid ppid tty`; macOS writes `??` and Linux `?` for no terminal.
pub(crate) fn parse_ps(text: &str) -> Vec<Proc> {
    text.lines()
        .filter_map(|line| {
            let mut f = line.split_whitespace();
            let pid = f.next()?.parse().ok()?;
            let ppid = f.next()?.parse().ok()?;
            let tty = f.next().unwrap_or("?");
            Some(Proc {
                pid,
                ppid,
                on_terminal: !matches!(tty, "?" | "??" | "-"),
            })
        })
        .collect()
}

/// TERM, then KILL for what still runs after `wait`.
pub(crate) async fn stop(pids: &[u32], wait: Duration) -> Stopped {
    signal("TERM", pids).await;
    let deadline = Instant::now() + wait;
    let mut left = alive(pids).await;
    while !left.is_empty() && Instant::now() < deadline {
        tokio::time::sleep(POLL).await;
        left = alive(&left).await;
    }
    if !left.is_empty() {
        signal("KILL", &left).await;
    }
    Stopped {
        ended: pids.len() - left.len(),
        killed: left.len(),
    }
}

async fn signal(name: &str, pids: &[u32]) {
    let out = Command::new("kill")
        .arg(format!("-{name}"))
        .args(pids.iter().map(u32::to_string))
        .output()
        .await;
    // kill fails when one of the pids has already ended; the others got it.
    if let Err(e) = out {
        tracing::warn!(signal = name, error = %e, "cannot run kill");
    }
}

/// The pids of `pids` that still run; a zombie has ended.
async fn alive(pids: &[u32]) -> Vec<u32> {
    let list: Vec<String> = pids.iter().map(u32::to_string).collect();
    let out = Command::new("ps")
        .args(["-o", "pid=,stat=", "-p", &list.join(",")])
        .output()
        .await;
    let Ok(out) = out else {
        return pids.to_vec();
    };
    String::from_utf8_lossy(&out.stdout)
        .lines()
        .filter_map(|line| {
            let mut f = line.split_whitespace();
            let pid = f.next()?.parse().ok()?;
            let stat = f.next().unwrap_or("");
            (!stat.starts_with('Z')).then_some(pid)
        })
        .collect()
}

fn canonical(p: &Path) -> PathBuf {
    p.canonicalize().unwrap_or_else(|_| p.to_owned())
}

#[cfg(test)]
#[path = "place_processes_tests.rs"]
mod tests;
