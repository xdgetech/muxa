//! `disk-unused` (ADR 0143): every worktree and iOS Simulator that no Task,
//! Thread or Inbox item is tied to, and why each other one stays. The first
//! pass only lists; the second removes what the first chose and that still
//! goes. A worktree's branch always stays.

use std::collections::HashMap;
use std::path::{Path, PathBuf};

use muxa_protocol::v2::{DiskKind, DiskRow, UnusedWorktree, WorkLosses};
use muxa_server::holds::Holds;
use muxa_server::{DiskUnused, TaskError, UnusedAsk};

use super::disk::{self, Found, Scan};
use super::simulators::{self, Simctl};
use super::{close, git, removal};
use crate::config::Config;

/// Lists; nothing changes.
pub async fn plan(
    config: &Config,
    holds: &Holds,
    simctl: &Simctl,
    ask: UnusedAsk,
) -> Result<DiskUnused, TaskError> {
    let mut out = DiskUnused::default();
    if ask.worktrees {
        let Scan { mut found, blocked } = worktrees(config, holds).await?;
        disk::sizes(&mut found, blocked).await;
        out.worktrees = judge_all(found, holds, ask.force)
            .await?
            .into_iter()
            .map(|(row, _)| row)
            .collect();
    }
    if ask.simulators {
        match simulators::find(simctl, config).await {
            Ok(list) => out.simulators = list,
            Err(why) => out.simulators_off = Some(why),
        }
    }
    Ok(out)
}

/// Removes what `plan` chose. `holds` are newer than the plan's, and each
/// row is checked again: work may have started since.
pub async fn remove(
    config: &Config,
    holds: &Holds,
    simctl: &Simctl,
    ask: UnusedAsk,
    mut plan: DiskUnused,
) -> Result<DiskUnused, TaskError> {
    if plan.worktrees.iter().any(|w| w.remove) {
        let found = worktrees(config, holds).await?.found;
        let mut now: HashMap<String, (UnusedWorktree, Option<Target>)> =
            judge_all(found, holds, ask.force)
                .await?
                .into_iter()
                .map(|(row, target)| (row.row.path.clone(), (row, target)))
                .collect();
        for w in plan.worktrees.iter_mut().filter(|w| w.remove) {
            let why = match now.remove(&w.row.path) {
                Some((_, Some(target))) => {
                    w.losses = target.losses;
                    take(config, target).await.err()
                }
                Some((row, None)) => row.row.why,
                None => Some("it is gone already".into()),
            };
            w.remove = why.is_none();
            w.row.why = why;
        }
    }
    if plan.simulators.iter().any(|s| s.remove) {
        let list = plan.simulators.clone();
        match simulators::remove(simctl, config, list).await {
            Ok(done) => plan.simulators = done,
            // The worktrees are gone already; the answer must still say so.
            Err(e) => {
                for s in plan.simulators.iter_mut().filter(|s| s.remove) {
                    s.remove = false;
                    s.why = format!("could not check it again: {e}");
                }
            }
        }
    }
    Ok(plan)
}

/// A worktree that goes, and what is needed for it.
struct Target {
    main: PathBuf,
    path: PathBuf,
    build: Vec<PathBuf>,
    losses: Option<WorkLosses>,
}

async fn take(config: &Config, t: Target) -> Result<(), String> {
    removal::remove(config.state_dir.as_deref(), &t.main, &t.path, None).await?;
    disk::forget(config, &t.path, t.build).await;
    Ok(())
}

async fn worktrees(config: &Config, holds: &Holds) -> Result<Scan, TaskError> {
    let mut scan = disk::scan(config, holds).await?;
    scan.found.retain(|f| {
        matches!(
            f.row.kind,
            DiskKind::TaskWorktree | DiskKind::Worktree | DiskKind::ClaudeWorktree
        )
    });
    Ok(scan)
}

async fn judge_all(
    found: Vec<Found>,
    holds: &Holds,
    force: bool,
) -> Result<Vec<(UnusedWorktree, Option<Target>)>, TaskError> {
    let cwds = tokio::task::spawn_blocking(crate::agents::all_process_cwds)
        .await
        .map_err(|e| TaskError::Failed(e.to_string()))?
        .map_err(|e| TaskError::Failed(e.to_string()))?;
    // This process is always in the list, so an empty one is a failure.
    if cwds.is_empty() {
        return Err(TaskError::Failed(
            "cannot tell which folders processes use; nothing was removed".into(),
        ));
    }
    let paths: Vec<PathBuf> = found.iter().map(|f| PathBuf::from(&f.row.path)).collect();
    let mut out = Vec::new();
    for f in found {
        let path = Path::new(&f.row.path);
        let nested = paths.iter().any(|p| p != path && p.starts_with(path));
        let mut losses = None;
        let judged = match in_use(&f, path, holds, &cwds, nested) {
            Some(why) => Err(why),
            None => judge(&f, path, force, &mut losses).await,
        };
        let (why, main) = match judged {
            Ok(main) => (None, Some(main)),
            Err(why) => (Some(why), None),
        };
        let target = main.map(|main| Target {
            main,
            path: path.to_owned(),
            build: f.build.clone(),
            losses,
        });
        let row = UnusedWorktree {
            remove: why.is_none(),
            losses,
            row: DiskRow { why, ..f.row },
        };
        out.push((row, target));
    }
    Ok(out)
}

/// Why it stays whatever the user asks: something uses it.
fn in_use(
    f: &Found,
    path: &Path,
    holds: &Holds,
    cwds: &HashMap<u32, PathBuf>,
    nested: bool,
) -> Option<String> {
    if f.row.held.is_some() {
        return Some(disk::held_by(f.row.held));
    }
    if let Some(title) = holds.thread_of(path) {
        return Some(format!("the Thread \"{title}\" is open"));
    }
    // Processes report their folder without links.
    let real = path.canonicalize().unwrap_or_else(|_| path.to_owned());
    if let Some(pid) = cwds
        .iter()
        .filter(|(_, cwd)| cwd.starts_with(&real))
        .map(|(pid, _)| *pid)
        .min()
    {
        return Some(format!("process {pid} works there"));
    }
    if nested {
        return Some("another worktree is inside it".into());
    }
    f.fresh.map(str::to_owned)
}

/// The main checkout of a worktree that goes, or why it stays. Work that no
/// kept branch would hold stays also with `force`.
async fn judge(
    f: &Found,
    path: &Path,
    force: bool,
    losses: &mut Option<WorkLosses>,
) -> Result<PathBuf, String> {
    let name_it = "to remove it, name its path with --force";
    if let Some((from, to)) = &f.moved {
        return Err(format!(
            "someone went on there after the Task: it moved from {from} to {to}; {name_it}"
        ));
    }
    if !path.exists() {
        return Err("its folder is gone; git worktree prune forgets it".into());
    }
    let Some(tree) = close::whole_worktree(path)
        .await
        .map_err(|e| e.to_string())?
    else {
        return Err(format!("git cannot check it; {name_it}"));
    };
    if git::locked_worktrees(&tree.main)
        .await
        .map_err(|e| e.to_string())?
        .iter()
        .any(|p| p == path)
    {
        return Err("it is locked; git worktree unlock frees it".into());
    }
    let work = close::work_in(path).await.map_err(|e| e.to_string())?;
    let commits = close::commits_not_in(path, &["--remotes"])
        .await
        .map_err(|e| e.to_string())?;
    let found = WorkLosses {
        files: work.files,
        deleted: work.deleted,
        commits,
    };
    *losses = Some(found);
    if let Some(what) = work.other_repo {
        return Err(format!("{what} has work of its own; look at it first"));
    }
    if let Some(sub) = close::unpushed_submodule(path)
        .await
        .map_err(|e| e.to_string())?
    {
        return Err(format!("submodule {sub} has commits that no remote has"));
    }
    let unmerged = match &tree.branch {
        Some(branch) => close::unmerged(&tree.main, branch)
            .await
            .map_err(|e| e.to_string())?,
        None => {
            let every = ["--branches", "--remotes", "--tags"];
            let lost = close::commits_not_in(path, &every)
                .await
                .map_err(|e| e.to_string())?;
            if lost > 0 {
                return Err(format!(
                    "it is on no branch, and {lost} of its commits are on none; make a branch first"
                ));
            }
            None
        }
    };
    if !force && found.files + found.deleted > 0 {
        return Err("uncommitted changes; --force removes it".into());
    }
    if let (false, Some(base)) = (force, unmerged) {
        return Err(format!("commits not in {base}; --force removes it"));
    }
    Ok(tree.main)
}

#[cfg(test)]
#[path = "unused_tests.rs"]
mod tests;
