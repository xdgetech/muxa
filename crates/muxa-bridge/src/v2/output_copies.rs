//! `<state dir>/thread-outputs/<thread>/<task>/`: a copy of each file that a
//! Task's last review named, so it opens after its worktree is gone (ADR 0138).
//! Only paths, sizes and errors reach the log.

use std::collections::HashSet;
use std::fs::{self, File};
use std::io::ErrorKind;
use std::path::{Path, PathBuf};
use std::time::{Duration, UNIX_EPOCH};

use muxa_server::threads::{OutputPlace, Threads};
use tokio::sync::Mutex;

use super::output::{self, Loaded};
use super::{talk, thread_store, uploads};
use crate::docs::files;

const FOLDER: &str = "thread-outputs";
/// Where a new set of copies is made before it replaces the old one.
const STAGE: &str = ".new";
/// All copies of one Thread. A review names at most 10 files of at most
/// 11 MiB each, so the largest one fits in an empty Thread.
const MAX_THREAD: u64 = 128 << 20;

pub struct OutputCopies {
    /// None without a state dir: nothing is copied.
    root: Option<PathBuf>,
    max_thread: u64,
    /// One writer at a time: they share the stage and count the space.
    writing: Mutex<()>,
}

impl OutputCopies {
    pub fn new(state_dir: Option<&Path>) -> Self {
        OutputCopies {
            root: state_dir.map(|d| d.join(FOLDER)),
            max_thread: MAX_THREAD,
            writing: Mutex::default(),
        }
    }

    /// Copies what a new review of the Task of `terminal` names, in place of
    /// the old copies. What cannot be copied is logged and left at its source.
    pub async fn replace(&self, threads: &Threads, terminal: &str, files: &[String]) {
        // `watch` copies them once the Task has a Thread.
        if let Some(at) = threads.output_place(terminal) {
            self.save(&at, files, false).await;
        }
    }

    /// Copies the outputs without a copy, now and after each change: those from
    /// before this version, and those of a Task that had no Thread yet.
    pub async fn watch(&self, threads: &Threads) {
        let mut changes = threads.changes();
        let mut tried = HashSet::new();
        loop {
            for (at, outputs) in threads.output_files() {
                if tried.insert((at.thread.clone(), at.terminal.clone(), outputs.at)) {
                    self.save(&at, &outputs.files, true).await;
                }
            }
            if changes.changed().await.is_err() {
                return;
            }
        }
    }

    /// The copy of `rel`, a path without `.` parts.
    pub(super) async fn read(&self, at: &OutputPlace, rel: &str) -> Option<Loaded> {
        let (dir, rel) = (self.folder(at)?, rel.to_owned());
        let read = tokio::task::spawn_blocking(move || {
            let file = dir.join(&rel);
            let found = fs::symlink_metadata(&file).is_ok();
            found.then(|| files::read_bytes(&file, &dir, &rel, output::max(&rel)))
        });
        match read.await.ok()?? {
            Ok((bytes, mtime)) => Some(Loaded { bytes, mtime }),
            Err(e) => {
                tracing::warn!(thread = %at.thread, error = %e, "an output's copy cannot be read");
                None
            }
        }
    }

    /// Blocking. The Task's agent runs again as the terminal `new`.
    pub(super) fn moved(&self, thread: &str, old: &str, new: &str) {
        let Some(root) = &self.root else { return };
        let (from, to) = (task_dir(root, thread, old), task_dir(root, thread, new));
        if !from.is_dir() {
            return;
        }
        if let Err(e) = remove(&to).and_then(|()| fs::rename(&from, &to)) {
            tracing::warn!(thread, terminal = new, error = %e, "the outputs' copies did not move");
        }
    }

    /// Blocking. Removes the copies of every Thread that is not in `threads`.
    pub(super) fn keep_only<'a>(&self, threads: impl Iterator<Item = &'a str>) {
        let Some(root) = &self.root else { return };
        let entries = match fs::read_dir(root) {
            Ok(entries) => entries,
            Err(e) if e.kind() == ErrorKind::NotFound => return,
            Err(e) => return tracing::warn!(error = %e, "old output copies stay"),
        };
        let keep: HashSet<&str> = threads.chain([STAGE]).collect();
        for entry in entries.flatten() {
            let name = entry.file_name();
            if name.to_str().is_some_and(|n| keep.contains(n)) {
                continue;
            }
            if let Err(e) = remove(&entry.path()) {
                tracing::warn!(thread = ?name, error = %e, "a Thread's output copies stay");
            }
        }
    }

    fn folder(&self, at: &OutputPlace) -> Option<PathBuf> {
        let root = self.root.as_ref()?;
        Some(task_dir(root, &at.thread, &at.terminal))
    }

    /// `only_missing`: a Task that has copies keeps them.
    async fn save(&self, at: &OutputPlace, files: &[String], only_missing: bool) {
        let (Some(root), Some(to)) = (&self.root, self.folder(at)) else {
            return;
        };
        let _writing = self.writing.lock().await;
        if only_missing && to.exists() {
            return;
        }
        let stage = root.join(STAGE);
        let made = self.fill(root, &stage, at, files).await;
        // The agent may have moved to this terminal with its copies meanwhile.
        if only_missing && to.exists() {
            return;
        }
        let put = made.and_then(|()| {
            // Also when the new ones fail: an old copy is not what the new
            // review named.
            remove(&to)?;
            if files.is_empty() {
                return Ok(());
            }
            fs::create_dir_all(root.join(&at.thread))?;
            fs::rename(&stage, &to)
        });
        if let Err(e) = put {
            tracing::warn!(thread = %at.thread, terminal = %at.terminal, error = %e,
                "a review's files were not copied");
            let _ = remove(&to);
        }
    }

    /// Puts the files into an empty `stage`, in their order, while they fit.
    async fn fill(
        &self,
        root: &Path,
        stage: &Path,
        at: &OutputPlace,
        files: &[String],
    ) -> std::io::Result<()> {
        thread_store::make_dir(root).map_err(std::io::Error::other)?;
        remove(stage)?;
        fs::create_dir(stage)?;
        let own = task_dir(root, &at.thread, &at.terminal);
        let mut used = size(&root.join(&at.thread))?.saturating_sub(size(&own)?);
        for path in files {
            match self.copy(stage, at, path, used).await {
                Ok(bytes) => used += bytes,
                Err(why) => tracing::warn!(thread = %at.thread, terminal = %at.terminal,
                    path = %path, %why, "an output was not copied"),
            }
        }
        Ok(())
    }

    /// The bytes it added; none when an earlier entry named the same file.
    async fn copy(
        &self,
        stage: &Path,
        at: &OutputPlace,
        path: &str,
        used: u64,
    ) -> Result<u64, String> {
        let rel = output::plain(path).map_err(|e| e.to_string())?;
        let to = stage.join(&rel);
        if to.exists() {
            return Ok(0);
        }
        let file = output::load(&at.dir, at.branch.as_deref(), path)
            .await
            .map_err(|e| e.to_string())?;
        let bytes = file.bytes.len() as u64;
        if used + bytes > self.max_thread {
            return Err(format!(
                "{bytes} bytes more than the {used} there are over the Thread's limit of {}",
                self.max_thread
            ));
        }
        let written = tokio::task::spawn_blocking(move || write(&to, &file)).await;
        written
            .map_err(|e| e.to_string())?
            .map_err(|e| e.to_string())?;
        Ok(bytes)
    }
}

/// A terminal id is the backend's own text, so its hash names the folder.
fn task_dir(root: &Path, thread: &str, terminal: &str) -> PathBuf {
    root.join(thread).join(talk::hash(terminal.as_bytes()))
}

fn write(to: &Path, file: &Loaded) -> std::io::Result<()> {
    if let Some(parent) = to.parent() {
        fs::create_dir_all(parent)?;
    }
    uploads::create(to, &file.bytes)?;
    match file.mtime {
        Some(at) => File::options()
            .write(true)
            .open(to)?
            .set_modified(UNIX_EPOCH + Duration::from_secs(at)),
        None => Ok(()),
    }
}

/// The bytes of the files under `dir`; 0 when it is not there.
fn size(dir: &Path) -> std::io::Result<u64> {
    let entries = match fs::read_dir(dir) {
        Err(e) if e.kind() == ErrorKind::NotFound => return Ok(0),
        entries => entries?,
    };
    let mut total = 0;
    for entry in entries {
        let entry = entry?;
        let meta = entry.metadata()?;
        total += if meta.is_dir() {
            size(&entry.path())?
        } else {
            meta.len()
        };
    }
    Ok(total)
}

fn remove(dir: &Path) -> std::io::Result<()> {
    match fs::remove_dir_all(dir) {
        Err(e) if e.kind() == ErrorKind::NotFound => Ok(()),
        done => done,
    }
}

#[cfg(test)]
#[path = "output_copies_tests.rs"]
mod tests;
