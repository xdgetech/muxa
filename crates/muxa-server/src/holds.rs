//! Which places muxa's Tasks hold (ADR 0102 §3): the place sweep and
//! the disk report never remove a held place.

use std::collections::{BTreeMap, HashMap};
use std::path::{Path, PathBuf};

use muxa_backend::{BackendError, SessionBackend, TerminalId, TerminalInfo};
use muxa_inbox::Inbox;
use muxa_protocol::v2::{Hold, Paused, Place, PlaceKind, Thread};

use crate::tasks::{DIR, PLACES};

/// The places that Tasks hold, and the terminals that hold them.
#[derive(Debug, Clone, Default)]
pub struct Holds {
    by_path: HashMap<PathBuf, Hold>,
    /// The folders and worktrees of a Task: what is inside is held too.
    owned: HashMap<PathBuf, Hold>,
    /// The places of open Threads' Tasks, with the Thread's title.
    threads: Vec<(PathBuf, String)>,
    /// Ended agents that an open Inbox item names and the backend forgot.
    forgotten: Vec<String>,
    pub terminals: Vec<TerminalInfo>,
}

impl Holds {
    /// What holds `path`: a Task that names it, one that works inside it, or
    /// one whose own folder or worktree it is in.
    pub fn of(&self, path: &Path) -> Option<Hold> {
        let inside = self.by_path.iter().filter(|(p, _)| p.starts_with(path));
        let around = self.owned.iter().filter(|(p, _)| path.starts_with(p));
        inside.chain(around).map(|(_, h)| *h).min_by_key(rank)
    }

    /// The title of an open Thread with a Task at, in or around `path` that
    /// is not closed. Only [`Holds::add_threads`] fills it.
    pub fn thread_of(&self, path: &Path) -> Option<&str> {
        self.threads
            .iter()
            .find(|(p, _)| p.starts_with(path) || path.starts_with(p))
            .map(|(_, title)| title.as_str())
    }

    /// Adds the Tasks of open Threads. A Thread also knows where an agent
    /// worked that the backend forgot.
    pub async fn add_threads<B: SessionBackend>(
        &mut self,
        backend: &B,
        threads: &[Thread],
    ) -> Result<(), String> {
        for thread in threads {
            for task in &thread.tasks {
                if let Some(dir) = &task.dir
                    && self.forgotten.contains(&task.terminal)
                {
                    put(&mut self.by_path, dir, Hold::Ended);
                }
                if thread.done || task.closed {
                    continue;
                }
                let mut paths: Vec<PathBuf> = task.dir.iter().map(PathBuf::from).collect();
                match backend.get(&TerminalId::new(task.terminal.clone())).await {
                    // What a Task only reads does not tie it to the Thread.
                    Ok(t) => paths.extend(
                        places_of(&t)
                            .into_iter()
                            .filter(|p| p.kind != PlaceKind::Read)
                            .map(|p| PathBuf::from(p.path)),
                    ),
                    Err(BackendError::NotFound(_)) => {}
                    Err(e) => return Err(e.to_string()),
                }
                for p in paths {
                    let real = p.canonicalize().ok().filter(|r| *r != p);
                    for p in real.into_iter().chain([p]) {
                        self.threads.push((p, thread.title.clone()));
                    }
                }
            }
        }
        Ok(())
    }

    fn add(&mut self, labels: &BTreeMap<String, String>, hold: Hold) {
        let places = places_in(labels);
        let owned = places
            .iter()
            .filter(|p| matches!(p.kind, PlaceKind::Folder | PlaceKind::Branch));
        for p in owned {
            put(&mut self.owned, &p.path, hold);
        }
        for p in &places {
            put(&mut self.by_path, &p.path, hold);
        }
        if let Some(dir) = labels.get(DIR) {
            put(&mut self.by_path, dir, hold);
        }
    }
}

/// The strongest hold first.
fn rank(hold: &Hold) -> u8 {
    match hold {
        Hold::Live => 0,
        Hold::Paused => 1,
        Hold::Ended => 2,
    }
}

/// Also under its real path: git lists worktrees without links.
fn put(map: &mut HashMap<PathBuf, Hold>, path: &str, hold: Hold) {
    let path = PathBuf::from(path);
    let real = path.canonicalize().ok();
    for p in real.into_iter().chain([path]) {
        let held = map.entry(p).or_insert(hold);
        if rank(&hold) < rank(held) {
            *held = hold;
        }
    }
}

/// Live terminals and paused Tasks hold their places. An ended agent holds
/// its places while an open Inbox item names it: the user has not decided yet.
pub async fn holds<B: SessionBackend>(
    backend: &B,
    inbox: &Inbox,
    paused: &[Paused],
) -> Result<Holds, String> {
    let mut out = Holds {
        terminals: backend.list().await.map_err(|e| e.to_string())?,
        ..Holds::default()
    };
    for t in out.terminals.clone() {
        out.add(&t.labels, Hold::Live);
    }
    for p in paused {
        out.add(&p.terminal.labels, Hold::Paused);
    }
    for item in inbox.view().items {
        if let Some(place) = &item.place {
            put(&mut out.by_path, &place.path, Hold::Ended);
        }
        let Some(id) = item.terminal else { continue };
        if out.terminals.iter().any(|t| t.id.as_str() == id) {
            continue;
        }
        let ended = match backend.get(&TerminalId::new(id.clone())).await {
            Ok(t) => t,
            Err(BackendError::NotFound(_)) => {
                out.forgotten.push(id);
                continue;
            }
            // Its places are not known, so none can be shown free.
            Err(e) => return Err(e.to_string()),
        };
        out.add(&ended.labels, Hold::Ended);
        out.terminals.push(ended);
    }
    Ok(out)
}

/// The terminal's `muxa.places`; none when it has no readable label.
pub fn places_of(t: &TerminalInfo) -> Vec<Place> {
    places_in(&t.labels)
}

fn places_in(labels: &BTreeMap<String, String>) -> Vec<Place> {
    labels
        .get(PLACES)
        .and_then(|raw| serde_json::from_str(raw).ok())
        .unwrap_or_default()
}
