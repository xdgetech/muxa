//! When the user last opened each Task, from any device (ADR 0106). Kept in
//! memory only: a restart clears it, and the apps' Recent group with it.

use std::collections::HashMap;
use std::sync::{Mutex, MutexGuard};
use std::time::{SystemTime, UNIX_EPOCH};

use tokio::sync::broadcast;

/// Older entries are dropped: Recent looks back 8 hours.
const KEEP_MS: u64 = 24 * 60 * 60 * 1000;
/// Opens a lagging session may miss before it gets a resync.
const QUEUE: usize = 64;

/// One per server, in [`crate::Sessions`]; shared by every connection.
pub(crate) struct Opened {
    times: Mutex<HashMap<String, u64>>,
    changes: broadcast::Sender<String>,
}

impl Default for Opened {
    fn default() -> Self {
        Self {
            times: Mutex::new(HashMap::new()),
            changes: broadcast::channel(QUEUE).0,
        }
    }
}

impl Opened {
    fn lock(&self) -> MutexGuard<'_, HashMap<String, u64>> {
        self.times.lock().unwrap_or_else(|p| p.into_inner())
    }

    /// Records the open now and tells every subscriber which terminal it was.
    pub(crate) fn record(&self, terminal: &str) -> u64 {
        let at = now_ms();
        {
            let mut times = self.lock();
            times.retain(|_, t| at.saturating_sub(*t) < KEEP_MS);
            times.insert(terminal.to_owned(), at);
        }
        // No subscriber is fine: no session watches.
        let _ = self.changes.send(terminal.to_owned());
        at
    }

    pub(crate) fn get(&self, terminal: &str) -> Option<u64> {
        self.lock().get(terminal).copied()
    }

    /// The ids of terminals opened from now on.
    pub(crate) fn subscribe(&self) -> broadcast::Receiver<String> {
        self.changes.subscribe()
    }
}

fn now_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| u64::try_from(d.as_millis()).unwrap_or(u64::MAX))
        .unwrap_or(0)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_later_open_replaces_the_time_and_is_announced() {
        let opened = Opened::default();
        let mut changes = opened.subscribe();
        assert_eq!(opened.get("t1"), None);
        let first = opened.record("t1");
        let second = opened.record("t1");
        assert!(second >= first);
        assert_eq!(opened.get("t1"), Some(second));
        assert_eq!(changes.try_recv().ok().as_deref(), Some("t1"));
        assert_eq!(changes.try_recv().ok().as_deref(), Some("t1"));
    }
}
