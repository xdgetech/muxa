//! `<state dir>/message-images/`: the images and files of a message to a
//! Workspace Bot, until it goes (ADR 0134, 0136), and their copies in the Bot's and the Tasks'
//! places. Blocking. The bytes never reach a log.

use std::io::ErrorKind;
use std::path::Path;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use muxa_server::TaskError;

use super::uploads;

const KEPT: &str = "message-images";
/// The server refuses larger ones already; a file of the Bot is not checked yet.
const MAX_BYTES: u64 = 10 << 20;
/// An image whose message never came.
const MAX_AGE: Duration = Duration::from_secs(7 * 24 * 60 * 60);
const MAX_NAME: usize = 255;
const MAX_TRIES: u32 = 100;

/// Keeps the image as `login-3f9a2c1b.png`, so that it has one name in every
/// place it goes to. Old ones that are not `in_use` are removed.
pub fn keep(
    state: &Path,
    name: &str,
    bytes: &[u8],
    in_use: &[String],
) -> Result<String, TaskError> {
    let dir = state.join(KEPT);
    std::fs::create_dir_all(&dir).map_err(|e| failed("make the folder for the files", &e))?;
    sweep(&dir, in_use);
    let start = SystemTime::now().duration_since(UNIX_EPOCH);
    let start = start.map_or(0, |d| d.as_micros() as u32);
    for n in 0..MAX_TRIES {
        let name = unique(name, start.wrapping_add(n));
        match uploads::create(&dir.join(&name), bytes) {
            Ok(()) => return Ok(name),
            Err(e) if e.kind() == ErrorKind::AlreadyExists => continue,
            Err(e) => return Err(failed("keep the file", &e)),
        }
    }
    Err(TaskError::Busy(
        "the file could not be kept; try again".into(),
    ))
}

/// Pure.
fn unique(name: &str, part: u32) -> String {
    let (stem, ext) = match name.rsplit_once('.') {
        Some((stem, ext)) if !stem.is_empty() => (stem, format!(".{ext}")),
        _ => (name, String::new()),
    };
    let end = format!("-{part:08x}{ext}");
    let mut stem = stem.to_owned();
    while !stem.is_empty() && stem.len() + end.len() > MAX_NAME {
        stem.pop();
    }
    format!("{stem}{end}")
}

fn sweep(dir: &Path, in_use: &[String]) {
    for entry in std::fs::read_dir(dir).into_iter().flatten().flatten() {
        let name = entry.file_name();
        let used = in_use.iter().any(|n| name == n.as_str());
        let age = entry.metadata().and_then(|m| m.modified());
        let old = age.is_ok_and(|t| t.elapsed().is_ok_and(|age| age > MAX_AGE));
        if old && !used {
            let _ = std::fs::remove_file(entry.path());
        }
    }
}

pub fn forget(state: &Path, images: &[String]) {
    for name in images {
        if let Err(e) = std::fs::remove_file(state.join(KEPT).join(name))
            && e.kind() != ErrorKind::NotFound
        {
            tracing::warn!(error = %e, "a message's file was not removed");
        }
    }
}

/// Copies kept images into a place.
pub fn place(state: &Path, to: &Path, images: &[String]) -> Result<(), TaskError> {
    copy_all(
        &state.join(KEPT),
        to,
        images,
        "is no longer on the host; add it again",
    )
}

/// Copies files of one place to another.
pub fn copy(from: &Path, to: &Path, images: &[String]) -> Result<(), TaskError> {
    copy_all(&uploads::folder(from)?, to, images, GONE)
}

const GONE: &str = "is not in your .muxa/uploads/";

/// Refuses a name that [`copy`] could not read.
pub fn check(from: &Path, images: &[String]) -> Result<(), TaskError> {
    let folder = uploads::folder(from)?;
    images
        .iter()
        .try_for_each(|name| read(&folder, name, GONE).map(drop))
}

fn copy_all(from: &Path, to: &Path, images: &[String], gone: &str) -> Result<(), TaskError> {
    let folder = uploads::folder(to)?;
    for name in images {
        let bytes = read(from, name, gone)?;
        let path = folder.join(name);
        match uploads::create(&path, &bytes) {
            Ok(()) => {}
            // It went there before.
            Err(e) if e.kind() == ErrorKind::AlreadyExists && same(&path, &bytes) => {}
            Err(e) if e.kind() == ErrorKind::AlreadyExists => {
                return Err(TaskError::Invalid(format!(
                    "the Task has another file called {name}; use a new name"
                )));
            }
            Err(e) => return Err(failed("copy the file", &e)),
        }
    }
    Ok(())
}

fn same(path: &Path, bytes: &[u8]) -> bool {
    super::bot_run::read_output(path, MAX_BYTES).is_ok_and(|b| b == bytes)
}

/// Never follows a symlink: the Bot's agent can write in its folder.
fn read(folder: &Path, name: &str, gone: &str) -> Result<Vec<u8>, TaskError> {
    let path = folder.join(name);
    if std::fs::symlink_metadata(&path).is_err() {
        return Err(TaskError::Invalid(format!("{name} {gone}")));
    }
    super::bot_run::read_output(&path, MAX_BYTES).map_err(TaskError::Invalid)
}

fn failed(what: &str, e: &std::io::Error) -> TaskError {
    TaskError::Failed(format!("could not {what}: {e}"))
}

#[cfg(test)]
#[path = "message_images_tests.rs"]
mod tests;
