//! `<state dir>/threads.json`: the Threads (ADR 0123). A file that cannot be
//! read is left as it is, and no Thread changes until the user moves it away.

use std::fs::DirBuilder;
use std::os::unix::fs::DirBuilderExt;
use std::path::Path;
use std::sync::Arc;

use muxa_protocol::v2::ThreadRecord;
use muxa_server::threads::Threads;
use serde::{Deserialize, Serialize};

use super::output_copies::OutputCopies;
use crate::records::lock::Lock;
use crate::routines::store::{StateError, read_json, write_json};

const ID: &str = "threads";
const VERSION: u32 = 1;
const DIR_MODE: u32 = 0o700;
/// The model keeps at most 16 MiB of text; JSON escapes may double it.
const MAX_FILE: u64 = 64 << 20;

#[derive(Debug, Default, Serialize, Deserialize)]
struct ThreadFile {
    #[serde(default)]
    version: u32,
    #[serde(default)]
    threads: Vec<ThreadRecord>,
}

/// Blocking. Without a state dir the Threads are in memory only. The copies of
/// a Thread's outputs move with its Tasks and go with it (ADR 0138).
pub fn open(state_dir: Option<&Path>, copies: &Arc<OutputCopies>) -> Threads {
    let Some(dir) = state_dir.map(Path::to_owned) else {
        return Threads::memory();
    };
    match read(&dir) {
        Ok(list) => {
            let (saved, moved) = (Arc::clone(copies), Arc::clone(copies));
            let save = move |list: &[ThreadRecord]| {
                write(&dir, list).map_err(|e| e.to_string())?;
                // Before a new Thread can get the id of one that went.
                saved.keep_only(list.iter().map(|r| r.thread.id.as_str()));
                Ok(())
            };
            Threads::new(list, Box::new(save)).with_moved(Box::new(move |thread, old, new| {
                moved.moved(thread, old, new)
            }))
        }
        Err(e) => {
            tracing::error!(error = %e, "Threads cannot be read; they are off");
            let why = format!("{e}; move threads.json out of the state dir to use Threads again");
            Threads::new(Vec::new(), Box::new(move |_| Err(why.clone())))
        }
    }
}

/// Blocking. An error when the Threads are off, so that nothing takes the
/// empty list for the truth.
pub(super) fn known(state_dir: Option<&Path>) -> Result<(), String> {
    match state_dir {
        Some(dir) => read(dir).map(drop).map_err(|e| e.to_string()),
        None => Ok(()),
    }
}

fn read(dir: &Path) -> Result<Vec<ThreadRecord>, StateError> {
    let file: Option<ThreadFile> = read_json(&dir.join(format!("{ID}.json")), ID, MAX_FILE)?;
    Ok(file.map(|f| f.threads).unwrap_or_default())
}

/// Blocking. The state dir, which only the user can read.
pub(super) fn make_dir(dir: &Path) -> Result<(), StateError> {
    DirBuilder::new()
        .recursive(true)
        .mode(DIR_MODE)
        .create(dir)
        .map_err(|source| StateError::Io {
            action: "create",
            path: dir.to_owned(),
            source,
        })
}

fn write(dir: &Path, list: &[ThreadRecord]) -> Result<(), StateError> {
    make_dir(dir)?;
    let _lock = Lock::acquire(dir, ID, true)?;
    let file = ThreadFile {
        version: VERSION,
        threads: list.to_vec(),
    };
    write_json(dir, ID, &file, MAX_FILE)
}
