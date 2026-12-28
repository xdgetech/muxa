//! Removing a worktree so that it always ends (ADR 0142). The folder is
//! renamed first, in one step, and its files go in the background. A record
//! in `<state dir>/removals.json` lets the next sweep finish what a stopped
//! host left, and shows that muxa, not the user, removed it.

use std::collections::HashSet;
use std::io;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::sync::{Mutex, PoisonError};

use serde::{Deserialize, Serialize};

use super::git;
use crate::records::lock::Lock;
use crate::routines::store::{StateError, read_json, write_json};

const ID: &str = "removals";
const VERSION: u32 = 1;
/// Paths only; thousands of removals fit.
const MAX_FILE: u64 = 4 << 20;
const PREFIX: &str = ".muxa-removing-";

/// One worktree muxa decided to remove.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
struct Removal {
    main: PathBuf,
    path: PathBuf,
    /// Where the folder goes first: beside `path`, so on the same disk.
    moved: PathBuf,
    /// The branch to delete too; None keeps it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    branch: Option<Branch>,
    /// Unix seconds.
    at: u64,
}

/// A branch, and its commit when muxa decided. It goes only while it still
/// points there.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
struct Branch {
    name: String,
    tip: String,
}

#[derive(Debug, Default, Serialize, Deserialize)]
struct Removals {
    #[serde(default)]
    version: u32,
    #[serde(default)]
    removals: Vec<Removal>,
}

/// Removes the worktree at `path`, and `branch` when given. The caller
/// checked what would be lost. When it returns, the folder is gone from
/// `path` and from git; its files may still be going.
pub(super) async fn remove(
    state_dir: Option<&Path>,
    main: &Path,
    path: &Path,
    branch: Option<&str>,
) -> Result<(), String> {
    refuse_locked(main, path).await?;
    let branch = match branch {
        Some(name) => Some(Branch {
            name: name.to_owned(),
            tip: tip(main, name)
                .await?
                .ok_or_else(|| format!("the branch {name} is gone"))?,
        }),
        None => None,
    };
    let removal = Removal {
        main: main.to_owned(),
        path: path.to_owned(),
        moved: aside(path)?,
        branch,
        at: crate::records::now(),
    };
    let claim = Claim::of(&removal.moved).ok_or("it is being removed already")?;
    let (state, r) = (state_dir.map(Path::to_owned), removal.clone());
    blocking(move || start(state.as_deref(), &r)).await?;
    finish(state_dir, removal, claim).await
}

/// Goes on with every removal that a stopped host left. Failures are
/// logged, and the next call tries again.
pub(super) async fn resume(state_dir: &Path) {
    let dir = state_dir.to_owned();
    let left = match blocking(move || read(&dir).map_err(|e| e.to_string())).await {
        Ok(list) => list,
        Err(e) => {
            tracing::warn!(error = %e, "cannot read the removals to finish");
            return;
        }
    };
    for r in left {
        let Some(claim) = Claim::of(&r.moved) else {
            continue;
        };
        // The host stopped before the rename: nothing is removed yet, and
        // the usual checks decide again.
        let not_started = !r.moved.exists() && r.path.exists();
        if not_started || !well_formed(&r) {
            drop_record(Some(state_dir), &r.moved);
            continue;
        }
        let path = r.path.clone();
        tracing::info!(path = %path.display(), "finishing a removal that stopped");
        if let Err(e) = finish(Some(state_dir), r, claim).await {
            tracing::warn!(path = %path.display(), error = %e, "cannot finish a removal");
        }
    }
}

/// Records the removal, then renames the folder. Blocking.
fn start(state_dir: Option<&Path>, r: &Removal) -> Result<(), String> {
    if let Some(dir) = state_dir {
        update(dir, |list| list.push(r.clone())).map_err(|e| e.to_string())?;
    }
    std::fs::rename(&r.path, &r.moved).map_err(|e| {
        drop_record(state_dir, &r.moved);
        format!("could not remove the worktree {}: {e}", r.path.display())
    })
}

/// What is left after the rename. The files go even when git refuses, and
/// the record stays until both are done.
async fn finish(state_dir: Option<&Path>, r: Removal, claim: Claim) -> Result<(), String> {
    let forgotten = forget(&r).await;
    let branch = match &forgotten {
        Ok(()) => delete_branch(&r).await,
        Err(_) => Ok(()),
    };
    delete_later(state_dir.map(Path::to_owned), r, claim, forgotten.is_ok());
    forgotten.and(branch)
}

/// Drops git's entry of the worktree. Only this one: `git worktree prune`
/// would also drop worktrees on a disk that is not mounted now.
async fn forget(r: &Removal) -> Result<(), String> {
    if r.path.exists() || !r.main.exists() || !listed(&r.main, &r.path).await? {
        return Ok(());
    }
    let out = git::run(
        git::git(&r.main)
            .args(["worktree", "remove", "--force"])
            .arg(&r.path),
        "git worktree remove",
    )
    .await
    .map_err(|e| e.to_string())?;
    if out.status.success() {
        return Ok(());
    }
    Err(format!(
        "could not remove the worktree {} from git: {}",
        r.path.display(),
        git::last_line(&out.stderr).unwrap_or_default()
    ))
}

async fn listed(main: &Path, path: &Path) -> Result<bool, String> {
    let all = git::worktrees(main).await.map_err(|e| e.to_string())?;
    Ok(all.iter().any(|(p, _)| same_place(p, path)))
}

/// Compares a folder that may be gone: its parent is there.
fn same_place(a: &Path, b: &Path) -> bool {
    let whole = |p: &Path| {
        let parent = p.parent().and_then(|d| d.canonicalize().ok());
        match (parent, p.file_name()) {
            (Some(d), Some(name)) => d.join(name),
            _ => p.to_owned(),
        }
    };
    a == b || whole(a) == whole(b)
}

async fn delete_branch(r: &Removal) -> Result<(), String> {
    let Some(b) = &r.branch else { return Ok(()) };
    // A worktree made again at the same path may use the branch.
    if r.path.exists() || !r.main.exists() {
        return Ok(());
    }
    match tip(&r.main, &b.name).await? {
        None => return Ok(()),
        Some(now) if now != b.tip => {
            tracing::info!(branch = b.name, "a branch moved on since; kept");
            return Ok(());
        }
        Some(_) => {}
    }
    let out = git::run(
        git::git(&r.main).args(["branch", "-D", "--", &b.name]),
        "git branch",
    )
    .await
    .map_err(|e| e.to_string())?;
    if out.status.success() {
        return Ok(());
    }
    Err(format!(
        "could not delete the branch {}: {}",
        b.name,
        git::last_line(&out.stderr).unwrap_or_default()
    ))
}

/// The branch's commit; None when there is no such branch.
async fn tip(main: &Path, branch: &str) -> Result<Option<String>, String> {
    let out = git::run(
        git::git(main).args([
            "for-each-ref",
            "--format=%(objectname) %(refname)",
            &format!("refs/heads/{branch}"),
        ]),
        "git for-each-ref",
    )
    .await
    .map_err(|e| e.to_string())?;
    if !out.status.success() {
        return Err(format!("cannot read the branch {branch}"));
    }
    let want = format!(" refs/heads/{branch}");
    Ok(String::from_utf8_lossy(&out.stdout)
        .lines()
        .find_map(|l| l.strip_suffix(&want))
        .map(str::to_owned))
}

/// The user locked it with `git worktree lock`; `--force` keeps it too.
async fn refuse_locked(main: &Path, path: &Path) -> Result<(), String> {
    let locked = git::locked_worktrees(main)
        .await
        .map_err(|e| e.to_string())?;
    if locked.iter().any(|p| same_place(p, path)) {
        return Err(format!(
            "could not remove the worktree {}: it is locked; run git worktree unlock first",
            path.display()
        ));
    }
    Ok(())
}

/// A new name beside `path`.
fn aside(path: &Path) -> Result<PathBuf, String> {
    let is_folder = path
        .symlink_metadata()
        .map_err(|e| format!("cannot read {}: {e}", path.display()))?
        .is_dir();
    let (Some(parent), Some(name), true) = (path.parent(), path.file_name(), is_folder) else {
        return Err(format!("{} is not a folder", path.display()));
    };
    let mut id = [0u8; 4];
    getrandom::fill(&mut id).map_err(|e| format!("no random name: {e}"))?;
    let id = u32::from_ne_bytes(id);
    Ok(parent.join(format!("{PREFIX}{id:08x}-{}", name.to_string_lossy())))
}

/// `moved` is a name [`aside`] makes, so a damaged file deletes nothing else.
fn well_formed(r: &Removal) -> bool {
    let ok = r.moved.is_absolute()
        && r.moved.parent() == r.path.parent()
        && r.moved
            .file_name()
            .is_some_and(|n| n.to_string_lossy().starts_with(PREFIX));
    if !ok {
        tracing::warn!(path = %r.moved.display(), "not a folder muxa set aside; kept");
    }
    ok
}

/// Deletes the files on a thread of its own: gigabytes take minutes, and a
/// host that stops must not wait for them. One removal at a time.
fn delete_later(state_dir: Option<PathBuf>, r: Removal, claim: Claim, forgotten: bool) {
    static ONE: Mutex<()> = Mutex::new(());
    let moved = r.moved.clone();
    let spawned = std::thread::Builder::new()
        .name("remove-worktree".into())
        .spawn(move || {
            let _one = ONE.lock().unwrap_or_else(PoisonError::into_inner);
            match delete(&r.moved) {
                Ok(()) if forgotten => drop_record(state_dir.as_deref(), &r.moved),
                Ok(()) => {}
                Err(e) => {
                    tracing::warn!(path = %r.moved.display(), error = %e, "cannot delete a removed worktree's files yet")
                }
            }
            drop(claim);
        });
    if let Err(e) = spawned {
        tracing::warn!(path = %moved.display(), error = %e, "cannot delete a removed worktree's files yet");
    }
}

fn delete(dir: &Path) -> io::Result<()> {
    let result = match std::fs::remove_dir_all(dir) {
        // Some tools make their folders read-only, such as Go's module cache.
        Err(e) if e.kind() == io::ErrorKind::PermissionDenied => {
            make_writable(dir);
            std::fs::remove_dir_all(dir)
        }
        other => other,
    };
    match result {
        Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(()),
        other => other,
    }
}

/// Gives the user write access to `dir` and the folders in it. What it
/// cannot change shows when the delete is tried again.
fn make_writable(dir: &Path) {
    let _ = std::fs::set_permissions(dir, std::fs::Permissions::from_mode(0o700));
    let Ok(entries) = std::fs::read_dir(dir) else {
        return;
    };
    for e in entries.filter_map(Result::ok) {
        if e.file_type().is_ok_and(|t| t.is_dir()) {
            make_writable(&e.path());
        }
    }
}

/// Held while this process works on a removal, so the sweep does not start
/// the same one again.
struct Claim(PathBuf);

static CLAIMED: Mutex<Option<HashSet<PathBuf>>> = Mutex::new(None);

impl Claim {
    fn of(moved: &Path) -> Option<Claim> {
        let mut all = CLAIMED.lock().unwrap_or_else(PoisonError::into_inner);
        all.get_or_insert_default()
            .insert(moved.to_owned())
            .then(|| Claim(moved.to_owned()))
    }
}

impl Drop for Claim {
    fn drop(&mut self) {
        let mut all = CLAIMED.lock().unwrap_or_else(PoisonError::into_inner);
        if let Some(set) = all.as_mut() {
            set.remove(&self.0);
        }
    }
}

/// Blocking.
fn read(state_dir: &Path) -> Result<Vec<Removal>, StateError> {
    let file: Option<Removals> = read_json(&state_dir.join(format!("{ID}.json")), ID, MAX_FILE)?;
    Ok(file.map(|f| f.removals).unwrap_or_default())
}

/// Blocking, under the file's lock.
fn update(state_dir: &Path, f: impl FnOnce(&mut Vec<Removal>)) -> Result<(), StateError> {
    super::thread_store::make_dir(state_dir)?;
    let _lock = Lock::acquire(state_dir, ID, true)?;
    let mut removals = read(state_dir)?;
    f(&mut removals);
    let file = Removals {
        version: VERSION,
        removals,
    };
    write_json(state_dir, ID, &file, MAX_FILE)
}

/// Blocking. A record that stays is only looked at again.
fn drop_record(state_dir: Option<&Path>, moved: &Path) {
    let Some(dir) = state_dir else { return };
    if let Err(e) = update(dir, |list| list.retain(|r| r.moved != moved)) {
        tracing::warn!(error = %e, "cannot update the list of removals");
    }
}

async fn blocking<T: Send + 'static>(
    f: impl FnOnce() -> Result<T, String> + Send + 'static,
) -> Result<T, String> {
    tokio::task::spawn_blocking(f)
        .await
        .map_err(|e| e.to_string())?
}

#[cfg(test)]
#[path = "removal_tests.rs"]
mod tests;
