//! The Inbox items a Task makes (ADR 0066 decision 4): Review when the Task
//! is ready, Failed when its agent fails, and one that shows while its agent
//! waits on the user (ADR 0121). Never from screen content.

use muxa_backend::{
    BackendError, Change, ChangeStream, Exit, Labels, SessionBackend, TerminalId, TerminalInfo,
};
use muxa_inbox::{Extra, Inbox, InboxError, NewItem};
use muxa_protocol::v2::{ErrorCode, ItemKind};

use crate::Sessions;
use crate::on_purpose::EndedOnPurpose;
use crate::tasks::{BOT, BRANCH, KIND, ROLE, WORKSPACE};
use crate::threads::Threads;

fn agents() -> Labels {
    Labels::from([
        (KIND.to_owned(), "task".to_owned()),
        (ROLE.to_owned(), "agent".to_owned()),
    ])
}

pub(crate) fn is_agent(t: &TerminalInfo) -> bool {
    agents().iter().all(|(k, v)| t.labels.get(k) == Some(v))
}

/// The agent reported that its turn is over.
pub(crate) fn turn_ended(t: &TerminalInfo) -> bool {
    t.status
        .as_ref()
        .is_some_and(|s| matches!(s.state.as_str(), "done" | "idle"))
}

/// What items call the Task: its branch, else its title (a folder Task).
fn branch(t: &TerminalInfo) -> &str {
    t.labels
        .get(BRANCH)
        .or(t.name.as_ref())
        .map_or("a Task", String::as_str)
}

/// Adds a Failed item for each Task agent that fails, once per terminal,
/// and keeps the waiting items equal to the agents that wait, until the
/// backend's change stream ends. An agent muxa ended on purpose
/// (a pause, a close) is not a failure. A failed step of a plan goes to its
/// Bot first (ADR 0125).
pub async fn watch_tasks<B: SessionBackend>(
    backend: &B,
    inbox: &Inbox,
    sessions: &Sessions,
    threads: Option<&Threads>,
) -> Result<(), BackendError> {
    let on_purpose = sessions.on_purpose();
    let report = |t: &TerminalInfo| report(inbox, on_purpose, threads, t);
    let (now, mut changes) = backend.subscribe(&agents()).await?;
    // Agents that failed while nobody watched.
    now.iter().for_each(report);
    waits(inbox, &now);
    while let Some(change) = changes.next().await {
        match change? {
            Change::Ended { id, .. } => {
                wait_ended(inbox, &id);
                match backend.get(&id).await {
                    Ok(t) => report(&t),
                    Err(e) => tracing::info!(terminal = %id, error = %e, "an ended agent is gone"),
                }
            }
            Change::Removed { id } => wait_ended(inbox, &id),
            // The agent as it is now: a state it already left makes no item.
            Change::Status { id, .. } => match backend.get(&id).await {
                Ok(t) if is_waiting(&t) => waiting(inbox, &t),
                Ok(_) => wait_ended(inbox, &id),
                Err(e) => {
                    tracing::info!(terminal = %id, error = %e, "a waiting agent is gone");
                    wait_ended(inbox, &id);
                }
            },
            Change::Resync(all) => {
                all.iter().for_each(report);
                waits(inbox, &all);
            }
            Change::Created(t) if is_waiting(&t) => waiting(inbox, &t),
            _ => {}
        }
    }
    Ok(())
}

/// The agent waits on the user, by its own report. A talk with a Bot shows
/// that on the Bot's page.
fn is_waiting(t: &TerminalInfo) -> bool {
    t.live
        && !t.labels.contains_key(BOT)
        && t.status
            .as_ref()
            .is_some_and(|s| matches!(s.state.as_str(), "blocked" | "waiting"))
}

/// Every agent as it is now: new waits get an item, old ones lose theirs.
fn waits(inbox: &Inbox, all: &[TerminalInfo]) {
    let now: Vec<&TerminalInfo> = all.iter().filter(|t| is_waiting(t)).collect();
    end_waits(inbox, |id| now.iter().any(|t| t.id.as_str() == id));
    for t in now {
        waiting(inbox, t);
    }
}

fn wait_ended(inbox: &Inbox, ended: &TerminalId) {
    end_waits(inbox, |id| id != ended.as_str());
}

fn end_waits(inbox: &Inbox, still: impl Fn(&str) -> bool) {
    let changed = inbox.change(|b, _| {
        b.end_waits(still);
        Ok(())
    });
    if let Err(e) = changed {
        tracing::warn!(error = %e, "an ended wait stays in the Inbox");
    }
}

/// A Decide item, so an app that does not know `waiting` still shows it.
fn waiting(inbox: &Inbox, t: &TerminalInfo) {
    let new = NewItem {
        kind: ItemKind::Decide,
        title: format!("{} waits on you", branch(t)),
        note: None,
        workspace: t.labels.get(WORKSPACE).cloned(),
        due: None,
        source: "task".into(),
        key: Some(format!("waiting:{}", t.id)),
        once: false,
        terminal: Some(t.id.as_str().to_owned()),
        routine: None,
        place: None,
        extra: Extra {
            waiting: true,
            ..Extra::default()
        },
    };
    if let Err(e) = inbox.change(|b, now| b.add(new, now).map(drop)) {
        tracing::warn!(terminal = %t.id, error = %e, "no waiting item");
    }
}

/// A non-zero exit, a crash on a signal, or a lost program. The user's own
/// kill and a clean exit are not failures.
fn failed(exit: &Exit) -> bool {
    exit.code.is_some_and(|c| c != 0)
        || (exit.signal.is_some() && exit.reason != "killed")
        || exit.reason == "lost"
}

fn report(inbox: &Inbox, on_purpose: &EndedOnPurpose, threads: Option<&Threads>, t: &TerminalInfo) {
    let Some(exit) = t.exit.as_ref().filter(|e| !t.live && failed(e)) else {
        return;
    };
    if on_purpose.contains(&t.id) {
        return;
    }
    let note = match (exit.code, exit.signal) {
        (Some(c), _) => format!("It exited with code {c}."),
        (None, Some(s)) => format!("It ended on signal {s}."),
        (None, None) => format!("It ended: {}.", exit.reason),
    };
    let new = NewItem {
        kind: ItemKind::Failed,
        title: format!("The agent of {} stopped", branch(t)),
        note: Some(note),
        workspace: None,
        due: None,
        source: "task".into(),
        key: Some(format!("failed:{}", t.id)),
        once: true,
        terminal: Some(t.id.as_str().to_owned()),
        routine: None,
        place: None,
        extra: Default::default(),
    };
    if threads.is_some_and(|all| all.took(&new)) {
        return;
    }
    if let Err(e) = inbox.change(|b, now| b.add(new, now).map(drop)) {
        tracing::warn!(terminal = %t.id, error = %e, "no Failed item");
    }
}

/// `task-review`: one open Review item for the Task of `terminal`.
pub(crate) async fn review<B: SessionBackend>(
    backend: &B,
    inbox: &Inbox,
    threads: Option<&Threads>,
    terminal: &str,
    note: Option<String>,
) -> Result<(), (ErrorCode, String)> {
    let t = backend
        .get(&TerminalId::new(terminal))
        .await
        .map_err(|e| match e {
            BackendError::NotFound(m) => (ErrorCode::NotFound, m),
            e => (ErrorCode::Backend, e.to_string()),
        })?;
    if !is_agent(&t) {
        return Err((
            ErrorCode::BadRequest,
            format!("{terminal} is not a Task's agent; start Tasks with start-task"),
        ));
    }
    let new = NewItem {
        kind: ItemKind::Review,
        title: format!("Review {}", branch(&t)),
        note,
        workspace: None,
        due: None,
        source: "task".into(),
        key: Some(format!("review:{terminal}")),
        once: false,
        terminal: Some(terminal.to_owned()),
        routine: None,
        place: None,
        extra: Default::default(),
    };
    if threads.is_some_and(|all| all.took(&new)) {
        return Ok(());
    }
    inbox
        .change(|b, now| b.add(new, now).map(drop))
        .map_err(|e| match e {
            InboxError::Invalid(m) => (ErrorCode::BadRequest, m),
            InboxError::NotFound(m) => (ErrorCode::NotFound, m),
        })
}
