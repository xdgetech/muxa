//! Which places muxa's Tasks hold (ADR 0102 §3): the place sweep and
//! the disk report never remove a held place.

use std::collections::{BTreeMap, HashMap};
use std::path::{Path, PathBuf};

use muxa_backend::{BackendError, SessionBackend, TerminalId, TerminalInfo};
use muxa_inbox::Inbox;
use muxa_protocol::v2::{Hold, Paused, Place, PlaceKind};

use crate::tasks::{DIR, PLACES};

/// The places that Tasks hold, and the terminals that hold them.
#[derive(Debug, Clone, Default)]
pub struct Holds {
    by_path: HashMap<PathBuf, Hold>,
    /// The folders and worktrees of a Task: what is inside is held too.
    owned: HashMap<PathBuf, Hold>,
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
        let ended = match backend.get(&TerminalId::new(id)).await {
            Ok(t) => t,
            Err(BackendError::NotFound(_)) => continue,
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
