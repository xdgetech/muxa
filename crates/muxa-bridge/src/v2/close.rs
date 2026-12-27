//! Closing a Task's places (ADR 0068 §7, ADR 0043): a branch worktree goes
//! with its branch when it is clean and merged, or on `force`. Only the
//! worktrees on the agent's `muxa.places` label are touched, because muxa
//! made them. Read-only places and the folder always stay.

use std::path::{Path, PathBuf};

use muxa_protocol::v2::{Place, PlaceKind, WorktreeMode};
use muxa_server::TaskError;

use super::git::{self, GitError};

/// A Task's branch worktree that git still lists.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Tree {
    pub main: PathBuf,
    pub path: PathBuf,
    pub branch: String,
    pub health: Health,
}

/// What is left of a listed worktree. A removal that stopped halfway leaves
/// files without the `.git` link, which git can no longer check.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Health {
    Whole,
    Leftover,
    Gone,
}

/// With `remove`, refuses when a worktree would lose work and says which.
pub async fn check(places: &[Place], mode: WorktreeMode) -> Result<(), TaskError> {
    if mode == WorktreeMode::Force {
        return Ok(());
    }
    let mut losses = Vec::new();
    for t in trees(places).await? {
        losses.extend(losses_of(&t).await?);
    }
    if losses.is_empty() {
        return Ok(());
    }
    Err(TaskError::WouldLoseWork(format!(
        "{}. Approve with force to remove them anyway",
        losses.join("; ")
    )))
}

/// Removes each branch worktree and its branch. With `remove` the caller
/// checked first, so each branch is merged by muxa's rule.
pub async fn remove(places: &[Place], mode: WorktreeMode) -> Result<(), TaskError> {
    let mut problems = Vec::new();
    for t in trees(places).await? {
        if let Err(e) = remove_tree(&t, mode).await {
            problems.push(e);
        }
    }
    if problems.is_empty() {
        Ok(())
    } else {
        Err(TaskError::Failed(problems.join("; ")))
    }
}

/// The branch places whose worktree git still lists on their branch, whole
/// or not. A place git no longer lists, or a main checkout, is skipped.
async fn trees(places: &[Place]) -> Result<Vec<Tree>, TaskError> {
    let mut out = Vec::new();
    for p in places.iter().filter(|p| p.kind == PlaceKind::Branch) {
        let Some(branch) = &p.branch else { continue };
        if let Some(t) = tree(Path::new(&p.path), branch).await? {
            out.push(t);
        }
    }
    Ok(out)
}

/// The worktree at `path` if git lists it on `branch` and it is not a main
/// checkout. Its folder may be whole, half removed, or gone.
pub(crate) async fn tree(path: &Path, branch: &str) -> Result<Option<Tree>, TaskError> {
    let Some(main) = main_of(path, branch).await? else {
        if path.exists() {
            tracing::warn!(path = %path.display(), "a Task place is in no repo that lists it; kept");
        }
        return Ok(None);
    };
    if same(Some(&main), path) || !lists(&main, path, branch).await? {
        if path.exists() {
            tracing::warn!(path = %path.display(), "a Task place no longer holds its branch; kept");
        }
        return Ok(None);
    }
    let health = if !path.exists() {
        Health::Gone
    } else if is_toplevel(path).await {
        Health::Whole
    } else {
        Health::Leftover
    };
    Ok(Some(Tree {
        main,
        path: path.to_owned(),
        branch: branch.to_owned(),
        health,
    }))
}

/// The main checkout that lists `path` as a worktree: git's own answer
/// from inside it, else the repo that `git::worktree_path` names.
async fn main_of(path: &Path, branch: &str) -> Result<Option<PathBuf>, TaskError> {
    if path.is_dir()
        && let Ok(main) = git::main_checkout(path).await
        && (same(Some(&main), path) || lists(&main, path, branch).await?)
    {
        return Ok(Some(main));
    }
    let Some(main) = named_main(path, branch) else {
        return Ok(None);
    };
    let is_main = main.is_dir()
        && git::main_checkout(&main)
            .await
            .is_ok_and(|m| same(Some(&m), &main));
    Ok(is_main.then_some(main))
}

/// `<parent>/<repo>` for a path `<parent>/.worktrees/<repo>-<branch>`.
pub(super) fn named_main(path: &Path, branch: &str) -> Option<PathBuf> {
    let worktrees = path.parent()?;
    if worktrees.file_name()? != ".worktrees" {
        return None;
    }
    let name = path.file_name()?.to_str()?;
    let repo = name.strip_suffix(&format!("-{}", branch.replace('/', "-")))?;
    let main = worktrees.parent()?.join(repo);
    (git::worktree_path(&main, branch) == path).then_some(main)
}

async fn lists(main: &Path, path: &Path, branch: &str) -> Result<bool, TaskError> {
    let all = git::worktrees(main).await.map_err(failed)?;
    Ok(all
        .iter()
        .any(|(p, b)| b.as_deref() == Some(branch) && same(Some(p), path)))
}

/// Whether `dir` is the top of a git worktree of its own.
async fn is_toplevel(dir: &Path) -> bool {
    matches!(git::toplevel(dir).await, Ok(Some(top)) if same(Some(&top), dir))
}

fn same(a: Option<&Path>, b: &Path) -> bool {
    let canon = |p: &Path| p.canonicalize().unwrap_or_else(|_| p.to_owned());
    a.is_some_and(|a| canon(a) == canon(b))
}

/// Whether a worktree holds work that removing it would lose.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct WorkState {
    pub clean: bool,
    /// The base the branch is not in; None when merged.
    pub unmerged: Option<String>,
}

/// What closing `t` would lose: uncommitted changes, commits not merged,
/// and the files of a half-removed worktree, which git cannot check.
pub(crate) async fn losses_of(t: &Tree) -> Result<Vec<String>, TaskError> {
    if t.health != Health::Whole {
        let mut out = Vec::new();
        if t.health == Health::Leftover {
            out.push(format!(
                "the worktree of {} in {} was only partly removed, and git can no longer check the files left there",
                t.branch,
                t.path.display()
            ));
        }
        if let Some(base) = unmerged(t).await? {
            out.push(format!("{} has commits that are not in {base}", t.branch));
        }
        return Ok(out);
    }
    let state = work_state(t).await?;
    let mut out = Vec::new();
    if !state.clean {
        out.push(format!(
            "{} has uncommitted changes in {}",
            t.branch,
            t.path.display()
        ));
    }
    if let Some(base) = state.unmerged {
        out.push(format!("{} has commits that are not in {base}", t.branch));
    }
    Ok(out)
}

pub(crate) async fn work_state(t: &Tree) -> Result<WorkState, TaskError> {
    if t.health != Health::Whole {
        return Err(TaskError::Failed(format!(
            "{} is not a whole worktree any more; git cannot read its status",
            t.path.display()
        )));
    }
    let status = git::run(
        git::git(&t.path).args(["status", "--porcelain", "--ignore-submodules=none"]),
        "git status",
    )
    .await
    .map_err(failed)?;
    if !status.status.success() {
        return Err(TaskError::Failed(format!(
            "cannot read the status of {}",
            t.path.display()
        )));
    }
    let unmerged = match unmerged(t).await? {
        Some(base) => Some(base),
        None => unpushed_submodule(t).await?,
    };
    Ok(WorkState {
        clean: status.stdout.is_empty(),
        unmerged,
    })
}

/// A submodule of the worktree with commits on no remote, which removing
/// the worktree would lose: its modules live in the worktree's git dir.
async fn unpushed_submodule(t: &Tree) -> Result<Option<String>, TaskError> {
    // `$sm_path` is git's, set per submodule; nothing here comes from input.
    // A failed `git log` fails the whole check, so the worktree stays.
    let script = "c=$(git log -1 --format=%H HEAD --branches --not --remotes) || exit 1; \
                  test -z \"$c\" || echo \"$sm_path\"";
    let out = git::run(
        git::git(&t.path).args(["submodule", "foreach", "--quiet", "--recursive", script]),
        "git submodule foreach",
    )
    .await
    .map_err(failed)?;
    if !out.status.success() {
        return Err(TaskError::Failed(format!(
            "cannot read the submodules of {}",
            t.path.display()
        )));
    }
    let text = String::from_utf8_lossy(&out.stdout);
    Ok(text
        .lines()
        .find(|l| !l.trim().is_empty())
        .map(|sub| format!("the remote of submodule {}", sub.trim())))
}

/// None when the branch is in the default base, the main checkout's
/// branch or origin's copy of it (ADR 0043 §2); else the base it was
/// compared with. A local base can be far behind origin's.
async fn unmerged(t: &Tree) -> Result<Option<String>, TaskError> {
    let mut bases = vec![git::default_base(&t.main).await.map_err(failed)?];
    if let Some(current) = git::current_branch(&t.main).await {
        bases.push(format!("origin/{current}"));
        bases.push(current);
    }
    let mut seen = std::collections::HashSet::new();
    bases.retain(|b| seen.insert(b.clone()));
    let tip = format!("refs/heads/{}", t.branch);
    for base in &bases {
        let out = git::run(
            git::git(&t.main).args(["merge-base", "--is-ancestor", &tip, base]),
            "git merge-base",
        )
        .await
        .map_err(failed)?;
        if out.status.success() {
            return Ok(None);
        }
    }
    Ok(bases.into_iter().next())
}

pub(crate) async fn remove_tree(t: &Tree, mode: WorktreeMode) -> Result<(), String> {
    match t.health {
        Health::Whole => remove_whole(t, mode).await?,
        Health::Leftover => {
            if mode != WorktreeMode::Force {
                return Err(format!(
                    "the worktree {} was only partly removed; remove it with force",
                    t.path.display()
                ));
            }
            remove_leftover(&t.path).await?;
            prune(t).await?;
        }
        Health::Gone => prune(t).await?,
    }
    delete_branch(t, mode).await
}

async fn remove_whole(t: &Tree, mode: WorktreeMode) -> Result<(), String> {
    match remove_worktree(t, mode == WorktreeMode::Force).await {
        // git refuses any worktree with submodules without `--force`, even a
        // clean one. Check it again, submodules too, before forcing.
        Err(e) if mode == WorktreeMode::Remove && e.contains("containing submodules") => {
            let state = work_state(t).await.map_err(|e| e.to_string())?;
            if !state.clean || state.unmerged.is_some() {
                return Err(e);
            }
            remove_worktree(t, true).await?;
        }
        other => other?,
    }
    Ok(())
}

/// Deletes what a halfway removal left. Nothing else may still write
/// there: the caller stopped the place's processes first.
async fn remove_leftover(path: &Path) -> Result<(), String> {
    let path = path.to_owned();
    tokio::task::spawn_blocking(move || {
        std::fs::remove_dir_all(&path).map_err(|e| {
            format!(
                "could not remove what is left of the worktree {}: {e}",
                path.display()
            )
        })
    })
    .await
    .map_err(|e| e.to_string())?
}

async fn prune(t: &Tree) -> Result<(), String> {
    let what = format!("prune the worktree {}", t.path.display());
    expect_ok(git::git(&t.main).args(["worktree", "prune"]), &what).await?;
    tracing::info!(path = %t.path.display(), "a broken Task worktree was pruned");
    Ok(())
}

async fn delete_branch(t: &Tree, mode: WorktreeMode) -> Result<(), String> {
    let flag = match mode {
        WorktreeMode::Remove => "-d",
        WorktreeMode::Force => "-D",
    };
    let what = format!("delete the branch {}", t.branch);
    let deleted = expect_ok(git::git(&t.main).args(["branch", flag, &t.branch]), &what).await;
    match deleted {
        // Merged into origin's base but not the local one, which `-d` checks.
        Err(_) if mode == WorktreeMode::Remove => {
            expect_ok(git::git(&t.main).args(["branch", "-D", &t.branch]), &what).await
        }
        other => other,
    }
}

async fn remove_worktree(t: &Tree, force: bool) -> Result<(), String> {
    let mut rm = git::git(&t.main);
    rm.args(["worktree", "remove"]);
    if force {
        rm.arg("--force");
    }
    rm.arg(&t.path);
    expect_ok(
        &mut rm,
        &format!("remove the worktree {}", t.path.display()),
    )
    .await
}

async fn expect_ok(cmd: &mut tokio::process::Command, what: &str) -> Result<(), String> {
    let out = git::run(cmd, what).await.map_err(|e| e.to_string())?;
    if out.status.success() {
        return Ok(());
    }
    let why = git::last_line(&out.stderr).unwrap_or_default();
    Err(format!(
        "could not {what}: {}",
        why.trim_start_matches("fatal: ")
    ))
}

fn failed(e: GitError) -> TaskError {
    TaskError::Failed(e.to_string())
}

#[cfg(test)]
#[path = "close_tests.rs"]
mod tests;
