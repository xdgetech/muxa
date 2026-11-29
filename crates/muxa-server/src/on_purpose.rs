//! The agents muxa ended on purpose (pause, close-task, inbox-approve), so
//! the Task watch makes no Failed item for them whatever their exit code:
//! a `sh -c` wrapper exits 129 on the hang-up instead of on the signal.

use std::collections::VecDeque;
use std::sync::{Mutex, MutexGuard};

use muxa_backend::TerminalId;

/// Ids kept; an id is only needed until the watch sees its end.
const KEEP: usize = 256;

/// One per server, in [`crate::Sessions`]; shared with the Task watch.
#[derive(Default)]
pub(crate) struct EndedOnPurpose {
    ids: Mutex<VecDeque<TerminalId>>,
}

impl EndedOnPurpose {
    fn lock(&self) -> MutexGuard<'_, VecDeque<TerminalId>> {
        self.ids.lock().unwrap_or_else(|p| p.into_inner())
    }

    /// Call before the kill, so the watch never sees the end unmarked.
    pub(crate) fn mark(&self, id: &TerminalId) {
        let mut ids = self.lock();
        if ids.contains(id) {
            return;
        }
        if ids.len() == KEEP {
            ids.pop_front();
        }
        ids.push_back(id.clone());
    }

    /// For a kill that failed: the agent still runs, and may still crash.
    pub(crate) fn forget(&self, id: &TerminalId) {
        self.lock().retain(|i| i != id);
    }

    pub(crate) fn contains(&self, id: &TerminalId) -> bool {
        self.lock().contains(id)
    }
}
