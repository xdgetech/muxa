//! Finds Codex's rollouts by their last write. Codex files a rollout by the
//! day its conversation started and appends to it for weeks, so the day says
//! nothing about which one is in use.

use std::collections::HashMap;
use std::fs::File;
use std::io::{BufRead, BufReader, Read};
use std::path::{Path, PathBuf};
use std::sync::{Mutex, PoisonError};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use serde_json::Value;

use super::super::Error;
use super::super::tail::MAX_LINE;
use super::canonical;

/// A rollout's first line, which Codex never changes.
#[derive(Clone)]
enum Head {
    /// A conversation of the user's, in this cwd.
    Main(PathBuf),
    /// A subagent's rollout, or a line this does not know.
    Other,
}

/// The rollouts of every Codex home. The adapter's chats share one, so each
/// first line is read once.
pub struct Rollouts {
    /// Codex homes, searched together: one per account (ADR 0016).
    dirs: Vec<PathBuf>,
    heads: Mutex<HashMap<PathBuf, Head>>,
}

impl Rollouts {
    pub fn new(dirs: Vec<PathBuf>) -> Self {
        Self {
            dirs,
            heads: Mutex::default(),
        }
    }

    /// The last written rollout for `cwd`, a canonical path, among those
    /// written since `started`.
    pub fn find(&self, cwd: &Path, started: SystemTime) -> Result<Option<PathBuf>, Error> {
        // `ps` ages are whole seconds.
        let since = started
            .checked_sub(Duration::from_secs(1))
            .unwrap_or(UNIX_EPOCH);
        let mut found = Vec::new();
        for dir in &self.dirs {
            found.extend(written_since(dir, since)?);
        }
        found.sort_unstable_by_key(|(mtime, _)| std::cmp::Reverse(*mtime));
        // Many rollouts share a few folders: resolve each folder once.
        let mut same: HashMap<PathBuf, bool> = HashMap::new();
        Ok(found.into_iter().map(|(_, path)| path).find(|path| {
            let Some(Head::Main(c)) = self.head(path) else {
                return false;
            };
            *same.entry(c).or_insert_with_key(|c| canonical(c) == cwd)
        }))
    }

    /// None while Codex still writes the first line; it is read again then.
    fn head(&self, path: &Path) -> Option<Head> {
        let lock = || self.heads.lock().unwrap_or_else(PoisonError::into_inner);
        if let Some(head) = lock().get(path) {
            return Some(head.clone());
        }
        let head = read_head(path)?;
        lock().insert(path.to_owned(), head.clone());
        Some(head)
    }
}

/// `<home>/sessions/YYYY/MM/DD/*.jsonl` written since `since`, with the time
/// of the last write. A day that cannot be read is skipped.
pub fn written_since(home: &Path, since: SystemTime) -> Result<Vec<(SystemTime, PathBuf)>, Error> {
    let mut found = Vec::new();
    let sessions = home.join("sessions");
    for year in numbered(&sessions)? {
        for month in numbered(&year)? {
            for day in numbered(&month)? {
                found.extend(files_since(&day, since));
            }
        }
    }
    Ok(found)
}

fn files_since(day: &Path, since: SystemTime) -> Vec<(SystemTime, PathBuf)> {
    let Ok(files) = std::fs::read_dir(day) else {
        return Vec::new();
    };
    files
        .filter_map(Result::ok)
        .map(|e| e.path())
        .filter(|path| path.extension().is_some_and(|x| x == "jsonl"))
        .filter_map(|path| {
            let mtime = std::fs::metadata(&path).ok()?.modified().ok()?;
            (mtime >= since).then_some((mtime, path))
        })
        .collect()
}

/// The entries of `dir` with an all-digit name; none when it does not exist.
fn numbered(dir: &Path) -> Result<Vec<PathBuf>, Error> {
    let entries = match std::fs::read_dir(dir) {
        Ok(e) => e,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(Vec::new()),
        Err(source) => {
            return Err(Error::Io {
                path: dir.to_owned(),
                source,
            });
        }
    };
    Ok(entries
        .filter_map(Result::ok)
        .filter(|e| {
            let name = e.file_name();
            let name = name.as_encoded_bytes();
            !name.is_empty() && name.iter().all(u8::is_ascii_digit)
        })
        .map(|e| e.path())
        .collect())
}

/// The first line (`session_meta`); None when it is not complete yet.
fn read_head(path: &Path) -> Option<Head> {
    let file = File::open(path).ok()?;
    let mut line = Vec::new();
    BufReader::new(file.take(MAX_LINE as u64))
        .read_until(b'\n', &mut line)
        .ok()?;
    if line.last() != Some(&b'\n') && line.len() < MAX_LINE {
        return None;
    }
    Some(main_cwd(&line).map_or(Head::Other, Head::Main))
}

/// The cwd in a `session_meta` line; None for a subagent's rollout, which
/// names its parent thread.
fn main_cwd(line: &[u8]) -> Option<PathBuf> {
    let v: Value = serde_json::from_slice(line).ok()?;
    if v.get("type")?.as_str()? != "session_meta" {
        return None;
    }
    let p = &v["payload"];
    let subagent = p.get("parent_thread_id").is_some_and(|t| !t.is_null())
        || p["source"].get("subagent").is_some();
    if subagent {
        return None;
    }
    Some(PathBuf::from(p.get("cwd")?.as_str()?))
}
