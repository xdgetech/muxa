//! Which of the user's messages a Workspace Bot still answers, and whose
//! answers the user has not seen (ADR 0141). The Bot has one conversation for
//! every Project, so only the host knows where each message was written.
//!
//! In memory: after a restart no place has a mark until the next message.

use std::collections::BTreeMap;
use std::time::Duration;

use muxa_backend::{Change, ChangeStream, Labels, SessionBackend, TerminalId, TerminalInfo};
use muxa_protocol::v2::BotTalk;
use tokio::time::Instant;

use crate::tasks::{BOT, Host, KIND, ROLE, WORKSPACE};
use crate::workspace_bot::{WORKSPACE_BOT, WorkspaceBots};

/// A Bot that stays idle this long took the queued messages into the turn
/// that ended: the next turn starts at once when there is one.
const SETTLE: Duration = Duration::from_secs(5);
/// A Bot that never starts on a message in this time does not answer it.
const START_LIMIT: Duration = Duration::from_secs(5 * 60);
const TICK: Duration = Duration::from_secs(1);

/// Where the user wrote. A Thread wins over its Project.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Place {
    project: Option<String>,
    thread: Option<String>,
}

impl Place {
    pub fn new(project: Option<&str>, thread: Option<&str>) -> Self {
        Place {
            project: project.filter(|_| thread.is_none()).map(str::to_owned),
            thread: thread.map(str::to_owned),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Phase {
    /// The Bot works on something else.
    Queued,
    /// The Bot got it and has not reported `working` yet.
    Sent,
    Working,
}

#[derive(Debug, Clone)]
struct Message {
    id: u64,
    place: Place,
    phase: Phase,
}

/// What the Bot reported, as far as it matters here.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Report {
    Working,
    Waiting,
    TurnEnded,
}

impl Report {
    fn of(t: &TerminalInfo) -> Option<Self> {
        match t.status.as_ref()?.state.as_str() {
            "working" => Some(Report::Working),
            "blocked" | "waiting" => Some(Report::Waiting),
            "done" | "idle" => Some(Report::TurnEnded),
            _ => None,
        }
    }
}

/// The talks with one Workspace's Bot. Pure: the caller gives the time.
#[derive(Debug, Default)]
pub(crate) struct Talks {
    /// Not answered yet, the oldest first. At most one is not `Queued`.
    open: Vec<Message>,
    unread: Vec<Place>,
    asks: bool,
    /// Since when the Bot has no turn. None: it has one, or nobody knows.
    idle_since: Option<Instant>,
    last_id: u64,
}

impl Talks {
    /// `busy`: the Bot has a turn, maybe one nobody here knows the place of.
    /// The id is for [`Talks::not_sent`].
    pub fn said(&mut self, place: Place, busy: bool, now: Instant) -> u64 {
        self.last_id += 1;
        // Who writes here has seen the last answer.
        self.unread.retain(|p| *p != place);
        let first = !busy && self.open.is_empty();
        if first {
            self.idle_since = Some(now);
        }
        let phase = if first { Phase::Sent } else { Phase::Queued };
        self.open.push(Message {
            id: self.last_id,
            place,
            phase,
        });
        self.last_id
    }

    pub fn not_sent(&mut self, id: u64) {
        self.open.retain(|m| m.id != id);
    }

    pub fn read(&mut self, place: &Place) {
        self.unread.retain(|p| p != place);
    }

    /// The Bot's agent is gone, and its open turns with it.
    pub fn gone(&mut self) {
        self.open.clear();
        self.asks = false;
        self.idle_since = None;
    }

    fn reported(&mut self, report: Report, now: Instant) {
        self.asks = report == Report::Waiting;
        if report == Report::TurnEnded {
            // A late `done` of the turn before does not answer a `Sent` one.
            let answered = |m: &Message| m.phase == Phase::Working;
            if let Some(at) = self.open.iter().position(answered) {
                let m = self.open.remove(at);
                self.answered(m.place);
            }
            self.idle_since.get_or_insert(now);
            return;
        }
        let new_turn = self.idle_since.take().is_some();
        // `Sent` and `Working` are never behind a `Queued` one.
        if let Some(m) = self.open.first_mut()
            && (new_turn || m.phase == Phase::Sent)
        {
            m.phase = Phase::Working;
        }
    }

    fn tick(&mut self, now: Instant) {
        let Some(since) = self.idle_since else { return };
        let idle = now.duration_since(since);
        if self.open.iter().any(|m| m.phase != Phase::Queued) {
            if idle >= START_LIMIT {
                self.open.clear();
            }
        } else if idle >= SETTLE {
            for m in std::mem::take(&mut self.open) {
                self.answered(m.place);
            }
        }
    }

    fn answered(&mut self, place: Place) {
        if !self.unread.contains(&place) {
            self.unread.push(place);
        }
    }

    /// One for each place: a message without an answer hides an unread one.
    pub fn list(&self) -> Vec<BotTalk> {
        let mut shown: Vec<(&Place, &str)> = Vec::new();
        let open = self.open.iter().map(|m| {
            let state = match m.phase {
                Phase::Queued => "queued",
                _ if self.asks => "waiting",
                _ => "working",
            };
            (&m.place, state)
        });
        for (place, state) in open.chain(self.unread.iter().map(|p| (p, "unread"))) {
            if !shown.iter().any(|(p, _)| *p == place) {
                shown.push((place, state));
            }
        }
        shown
            .into_iter()
            .map(|(place, state)| BotTalk {
                project: place.project.clone(),
                thread: place.thread.clone(),
                state: state.to_owned(),
            })
            .collect()
    }
}

/// Follows what the Workspace Bots report, until the subscription ends.
pub async fn watch<B: SessionBackend, H: Host>(backend: &B, host: &H) -> Result<(), String> {
    let Some(bots) = host.workspace_bots() else {
        return std::future::pending().await;
    };
    let filter = Labels::from([
        (KIND.to_owned(), "task".to_owned()),
        (ROLE.to_owned(), "agent".to_owned()),
        (BOT.to_owned(), WORKSPACE_BOT.to_owned()),
    ]);
    let subscribed = backend.subscribe(&filter).await;
    let (now, mut changes) = subscribed.map_err(|e| e.to_string())?;
    let mut known = BTreeMap::new();
    all(backend, bots, &mut known, now).await;
    let mut tick = tokio::time::interval(TICK);
    tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
    loop {
        let change = tokio::select! {
            _ = tick.tick() => {
                bots.each_talks(|t| t.tick(Instant::now()));
                continue;
            }
            change = changes.next() => match change {
                Some(change) => change.map_err(|e| e.to_string())?,
                None => return Ok(()),
            },
        };
        match change {
            Change::Created(t) => seen(bots, &mut known, t),
            Change::Status { id, status } => {
                if let Some(t) = known.get_mut(&id) {
                    t.status = status;
                    reported(bots, t);
                }
            }
            Change::Ended { id, .. } | Change::Removed { id } => {
                if let Some(t) = known.remove(&id) {
                    ended(backend, bots, &t).await;
                }
            }
            Change::Resync(now) => all(backend, bots, &mut known, now).await,
            _ => {}
        }
    }
}

type Known = BTreeMap<TerminalId, TerminalInfo>;

/// Every Bot as it is now, after changes nobody saw.
async fn all<B: SessionBackend>(
    backend: &B,
    bots: &WorkspaceBots,
    known: &mut Known,
    now: Vec<TerminalInfo>,
) {
    known.clear();
    for t in now.into_iter().filter(|t| t.live) {
        seen(bots, known, t);
    }
    for workspace in bots.talking() {
        gone_without_agent(backend, bots, &workspace).await;
    }
}

fn seen(bots: &WorkspaceBots, known: &mut Known, t: TerminalInfo) {
    reported(bots, &t);
    known.insert(t.id.clone(), t);
}

fn reported(bots: &WorkspaceBots, t: &TerminalInfo) {
    if let (Some(workspace), Some(report)) = (t.labels.get(WORKSPACE), Report::of(t)) {
        bots.change_talks(workspace, |talks| talks.reported(report, Instant::now()));
    }
}

async fn ended<B: SessionBackend>(backend: &B, bots: &WorkspaceBots, t: &TerminalInfo) {
    if let Some(workspace) = t.labels.get(WORKSPACE) {
        gone_without_agent(backend, bots, workspace).await;
    }
}

/// A message can start the agent again while the old one ends: then the talks stay.
async fn gone_without_agent<B: SessionBackend>(backend: &B, bots: &WorkspaceBots, workspace: &str) {
    let _one = bots.delivery().await;
    match backend.list().await {
        Ok(all) if bots.has_agent(&all, workspace) => {}
        Ok(_) => {
            bots.change_talks(workspace, Talks::gone);
        }
        Err(e) => tracing::info!(workspace, error = %e, "cannot tell whether the Bot runs"),
    }
}

#[cfg(test)]
#[path = "bot_talks_tests.rs"]
mod tests;
