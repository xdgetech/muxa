//! Closing a Task's places (ADR 0068 §7, ADR 0043): a branch worktree goes
//! with its branch when it is clean and merged, or on `force`. Only the
//! worktrees on the agent's `muxa.places` label are touched, because muxa
//! made them. Read-only places and the folder always stay.

use std::path::{Path, PathBuf};

use muxa_protocol::v2::{Place, PlaceKind, WorktreeMode};
use muxa_server::TaskError;

use super::git::{self, GitError};
use super::removal;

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
    Err(TaskError::WouldLoseWork(losses.join("; ")))
}

/// Removes each branch worktree and its branch. With `remove` the caller
/// checked first, so each branch is merged by muxa's rule.
pub async fn remove(
    places: &[Place],
    mode: WorktreeMode,
    state_dir: Option<&Path>,
) -> Result<(), TaskError> {
    let mut problems = Vec::new();
    for t in trees(places).await? {
        if let Err(e) = remove_tree(&t, mode, state_dir).await {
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
        if let Some(base) = unmerged(&t.main, &t.branch).await? {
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
        git::git(&t.path)
            // A check writes nothing: the index's time says when it was used.
            .env("GIT_OPTIONAL_LOCKS", "0")
            .args(["status", "--porcelain", "--ignore-submodules=none"]),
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
    let unmerged = match unmerged(&t.main, &t.branch).await? {
        Some(base) => Some(base),
        None => unpushed_submodule(&t.path)
            .await?
            .map(|sub| format!("the remote of submodule {sub}")),
    };
    Ok(WorkState {
        clean: status.stdout.is_empty(),
        unmerged,
    })
}

/// What `git status` shows in a worktree.
#[derive(Debug, Default, PartialEq, Eq)]
pub(super) struct Work {
    /// Changed and new files, whose content no commit has.
    pub files: u64,
    /// Files only deleted: the last commit still has them.
    pub deleted: u64,
    /// A submodule with changes, or a repo inside that this one does not
    /// know. Their files are not counted.
    pub other_repo: Option<String>,
}

pub(super) async fn work_in(path: &Path) -> Result<Work, TaskError> {
    let out = git::run(
        git::git(path).env("GIT_OPTIONAL_LOCKS", "0").args([
            "status",
            "--porcelain=v2",
            "-z",
            "--untracked-files=all",
            "--ignore-submodules=none",
        ]),
        "git status",
    )
    .await
    .map_err(failed)?;
    if !out.status.success() {
        return Err(TaskError::Failed(format!(
            "cannot read the status of {}",
            path.display()
        )));
    }
    Ok(parse_work(&String::from_utf8_lossy(&out.stdout)))
}

fn parse_work(status: &str) -> Work {
    let mut work = Work::default();
    let mut entries = status.split('\0');
    while let Some(e) = entries.next() {
        if let Some(new) = e.strip_prefix("? ") {
            // git shows a repo it does not know as one folder.
            if new.ends_with('/') {
                work.other_repo.get_or_insert(new.to_owned());
            }
            work.files += 1;
            continue;
        }
        let mut fields = e.split(' ');
        let kind = fields.next();
        if !matches!(kind, Some("1" | "2" | "u")) {
            continue;
        }
        let xy = fields.next().unwrap_or_default();
        let sub = fields.next().unwrap_or_default();
        if kind == Some("2") {
            // A renamed file's old name follows as an entry of its own.
            entries.next();
        }
        if sub.starts_with('S') && sub != "S..." {
            work.other_repo.get_or_insert("a submodule".to_owned());
        }
        if matches!(xy, ".D" | "D.") {
            work.deleted += 1;
        } else {
            work.files += 1;
        }
    }
    work
}

/// How many commits of the worktree's HEAD none of `refs` has.
pub(super) async fn commits_not_in(path: &Path, refs: &[&str]) -> Result<u64, TaskError> {
    let out = git::run(
        git::git(path)
            .args(["rev-list", "--count", "HEAD", "--not"])
            .args(refs),
        "git rev-list",
    )
    .await
    .map_err(failed)?;
    git::last_line(&out.stdout)
        .filter(|_| out.status.success())
        .and_then(|n| n.parse().ok())
        .ok_or_else(|| TaskError::Failed(format!("cannot count the commits of {}", path.display())))
}

/// A worktree as git has it now.
pub(super) struct Listed {
    pub main: PathBuf,
    /// None when its HEAD is on no branch.
    pub branch: Option<String>,
}

/// The worktree at `path`; None for a main checkout, a folder git does not
/// list, and one git can no longer check.
pub(super) async fn whole_worktree(path: &Path) -> Result<Option<Listed>, TaskError> {
    if !is_toplevel(path).await {
        return Ok(None);
    }
    let main = git::main_checkout(path).await.map_err(failed)?;
    if same(Some(&main), path) {
        return Ok(None);
    }
    let all = git::worktrees(&main).await.map_err(failed)?;
    Ok(all
        .into_iter()
        .find(|(p, _)| same(Some(p), path))
        .map(|(_, branch)| Listed { main, branch }))
}

/// A submodule of the worktree with commits on no remote, which removing
/// the worktree would lose: its modules live in the worktree's git dir.
pub(super) async fn unpushed_submodule(path: &Path) -> Result<Option<String>, TaskError> {
    // `$sm_path` is git's, set per submodule; nothing here comes from input.
    // A failed `git log` fails the whole check, so the worktree stays.
    let script = "c=$(git log -1 --format=%H HEAD --branches --not --remotes) || exit 1; \
                  test -z \"$c\" || echo \"$sm_path\"";
    let out = git::run(
        git::git(path).args(["submodule", "foreach", "--quiet", "--recursive", script]),
        "git submodule foreach",
    )
    .await
    .map_err(failed)?;
    if !out.status.success() {
        return Err(TaskError::Failed(format!(
            "cannot read the submodules of {}",
            path.display()
        )));
    }
    let text = String::from_utf8_lossy(&out.stdout);
    Ok(text
        .lines()
        .find(|l| !l.trim().is_empty())
        .map(|sub| sub.trim().to_owned()))
}

/// None when the branch is in the default base, the main checkout's
/// branch or origin's copy of it (ADR 0043 §2); else the base it was
/// compared with. A local base can be far behind origin's.
pub(super) async fn unmerged(main: &Path, branch: &str) -> Result<Option<String>, TaskError> {
    let mut bases = vec![git::default_base(main).await.map_err(failed)?];
    if let Some(current) = git::current_branch(main).await {
        bases.push(format!("origin/{current}"));
        bases.push(current);
    }
    let mut seen = std::collections::HashSet::new();
    bases.retain(|b| seen.insert(b.clone()));
    let tip = format!("refs/heads/{branch}");
    for base in &bases {
        let out = git::run(
            git::git(main).args(["merge-base", "--is-ancestor", &tip, base]),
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

/// Removes `t` and its branch. With `remove`, the checks run once more here:
/// the folder goes in one step, so git does not check it again.
pub(crate) async fn remove_tree(
    t: &Tree,
    mode: WorktreeMode,
    state_dir: Option<&Path>,
) -> Result<(), String> {
    if t.health == Health::Gone {
        prune(t).await?;
        return delete_branch(t, mode).await;
    }
    if mode == WorktreeMode::Remove {
        if t.health == Health::Leftover {
            return Err(format!(
                "the worktree {} was only partly removed; remove it with force",
                t.path.display()
            ));
        }
        let losses = losses_of(t).await.map_err(|e| e.to_string())?;
        if !losses.is_empty() {
            return Err(losses.join("; "));
        }
    }
    removal::remove(state_dir, &t.main, &t.path, Some(&t.branch)).await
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
