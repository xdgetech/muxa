//! Runs the plans of ADR 0125: starts each step whose earlier ones are
//! accepted, wakes the Workspace Bot when a step needs it, and keeps one
//! Inbox item for a plan that needs the user. It ends no Task and closes
//! none. The text never reaches a log.

use std::collections::{BTreeMap, BTreeSet};
use std::time::{Duration, Instant};

use muxa_backend::{SessionBackend, TerminalInfo};
use muxa_inbox::{Extra, Inbox, NewItem};
use muxa_protocol::v2::{
    ErrorCode, ItemKind, Plan, PlanState, PlanStep, StepReport, StepState, Thread,
};

use crate::plans::{self, MAX_WAKES};
use crate::task_actions;
use crate::task_items::turn_ended;
use crate::tasks::Host;
use crate::threads::{Threads, kept, now};
use crate::workspace_bot;

/// Bytes of an Inbox note.
const MAX_NOTE: usize = 4096;
const NO_REVIEW: &str = "The agent ended its turn and did not ask for a review.";

/// How often it looks again at what no Thread change tells.
#[derive(Debug, Clone, Copy)]
pub struct Pace {
    pub tick: Duration,
    /// How long a step's agent may rest without a review.
    pub rest: Duration,
}

impl Default for Pace {
    fn default() -> Self {
        Pace {
            tick: Duration::from_secs(15),
            rest: Duration::from_secs(60),
        }
    }
}

/// Runs the plans while the Threads exist.
pub async fn watch<B: SessionBackend, H: Host>(
    backend: &B,
    host: &H,
    inbox: &Inbox,
    pace: Pace,
) -> Result<(), muxa_backend::BackendError> {
    let Some(threads) = host.threads() else {
        return Ok(());
    };
    let mut changes = threads.changes();
    let mut resting = BTreeMap::new();
    loop {
        changes.mark_unchanged();
        // A lost backend ends the watch; the caller starts it again.
        let live = backend.list().await?;
        find_rests(host, threads, &live, &mut resting, pace.rest).await;
        let mut workspaces = BTreeSet::new();
        for t in threads.list() {
            let Some(plan) = &t.plan else { continue };
            hand_over(threads, inbox, plan);
            show(inbox, &t, plan);
            workspaces.extend(t.workspace.clone());
        }
        for ws in &workspaces {
            start_steps(backend, host, inbox, threads, ws).await;
            wake(backend, host, inbox, threads, ws).await;
        }
        tokio::select! {
            r = changes.changed() => if r.is_err() { return Ok(()) },
            () = tokio::time::sleep(pace.tick) => {}
        }
    }
}

fn in_workspace<'a>(all: &'a [Thread], ws: &'a str) -> impl Iterator<Item = &'a Thread> {
    all.iter()
        .filter(move |t| t.workspace.as_deref() == Some(ws))
}

/// A step's agent that rests without a review would stop the plan in
/// silence. An active Task Loop still checks its work, and a pause is the
/// user's.
async fn find_rests<H: Host>(
    host: &H,
    threads: &Threads,
    live: &[TerminalInfo],
    resting: &mut BTreeMap<String, Instant>,
    rest: Duration,
) {
    let working: Vec<String> = threads
        .list()
        .iter()
        .filter_map(|t| t.plan.as_ref().filter(|p| p.state == PlanState::Active))
        .flat_map(|p| &p.steps)
        .filter(|s| s.state == StepState::Working)
        .filter_map(|s| s.terminal.clone())
        .collect();
    resting.retain(|id, _| working.contains(id));
    if working.is_empty() {
        return;
    }
    let paused = host.paused().await;
    let loops = host.loops().await;
    for id in working {
        let agent = live.iter().find(|t| t.id.as_str() == id);
        let busy = agent.is_some_and(|t| t.live && !turn_ended(t))
            || paused.iter().any(|p| p.terminal.id == id)
            || loops
                .iter()
                .any(|l| l.terminal == id && crate::paused::ACTIVE.contains(&l.state.as_str()));
        if busy {
            resting.remove(&id);
            continue;
        }
        let since = *resting.entry(id.clone()).or_insert_with(Instant::now);
        if since.elapsed() < rest {
            continue;
        }
        resting.remove(&id);
        let (saved, _) = if agent.is_some() {
            threads.step_asks(
                &id,
                StepReport {
                    note: NO_REVIEW.to_owned(),
                    ..StepReport::default()
                },
            )
        } else {
            threads.step_failed(&id, None, "Its agent is gone.".to_owned())
        };
        kept(&id, saved);
    }
}

/// A stopped plan leaves its open reviews and failures to the user.
fn hand_over(threads: &Threads, inbox: &Inbox, plan: &Plan) {
    if plan.state != PlanState::Stopped {
        return;
    }
    for s in &plan.steps {
        let Some(terminal) = s.terminal.as_deref() else {
            continue;
        };
        if !matches!(s.state, StepState::Review | StepState::Failed) || threads.is_closed(terminal)
        {
            continue;
        }
        step_to_user(threads, inbox, s, None);
        // The Task closed meanwhile, after its items were marked Done.
        if threads.is_closed(terminal)
            && let Err((_, e)) = task_actions::done_all(inbox, terminal)
        {
            tracing::warn!(terminal, error = %e, "a closed step's report stays in the Inbox");
        }
    }
}

/// Puts the step's report into the Inbox, with what the Bot says about it.
pub(crate) fn step_to_user(threads: &Threads, inbox: &Inbox, s: &PlanStep, says: Option<&str>) {
    let Some(terminal) = s.terminal.as_deref() else {
        return;
    };
    let report = s.report.clone().unwrap_or_default();
    let note = match says {
        Some(says) => format!("Workspace Bot: {says}\n\n{}", report.note),
        None => report.note,
    };
    let failed = s.state == StepState::Failed;
    let (kind, key, title) = if failed {
        (ItemKind::Failed, "failed", format!("{} failed", s.title))
    } else {
        (ItemKind::Review, "review", format!("Review {}", s.title))
    };
    let new = NewItem {
        kind,
        title: short(&title),
        note: Some(cut(&note)),
        workspace: None,
        due: None,
        source: "task".into(),
        key: Some(format!("{key}:{terminal}")),
        once: failed,
        terminal: Some(terminal.to_owned()),
        routine: None,
        place: None,
        extra: Extra {
            links: report.links,
            files: report.files,
            ..Extra::default()
        },
    };
    match inbox.change(|b, now| b.put(new, now).map(drop)) {
        Ok(()) => kept(terminal, threads.step_with_user(terminal)),
        Err(e) => tracing::warn!(terminal, error = %e, "a step's report is not in the Inbox"),
    }
}

/// One open item while the plan needs the user, once for each time it does.
fn show(inbox: &Inbox, t: &Thread, plan: &Plan) {
    let (kind, title, note) = match plan.state {
        PlanState::Proposed => (
            ItemKind::Decide,
            format!("Approve the plan: {}", t.title),
            plans::outline(t).unwrap_or_default(),
        ),
        PlanState::Asking => (
            ItemKind::Decide,
            format!("The plan needs you: {}", t.title),
            plan.why.clone().unwrap_or_default(),
        ),
        PlanState::Done => (
            ItemKind::Review,
            format!("Review {}", t.title),
            results(plan),
        ),
        PlanState::Active | PlanState::Stopped => {
            if let Err(e) = inbox.change(|b, _| {
                b.end_plan_items(&t.id, None);
                Ok(())
            }) {
                tracing::warn!(thread = %t.id, error = %e, "a plan's item stays");
            }
            return;
        }
    };
    if t.done {
        return;
    }
    // The creation time: ids of dropped Threads come back.
    let key = format!("plan:{}:{}:{}", t.id, t.created, plan.revision);
    let new = NewItem {
        kind,
        title: short(&title),
        note: Some(cut(&note)),
        workspace: t.workspace.clone(),
        due: None,
        source: "task".into(),
        key: Some(key.clone()),
        once: true,
        terminal: None,
        routine: None,
        place: None,
        extra: Extra {
            thread: Some(t.id.clone()),
            ..Extra::default()
        },
    };
    let shown = inbox.change(|b, now| {
        b.end_plan_items(&t.id, Some(&key));
        b.put(new, now).map(drop)
    });
    if let Err(e) = shown {
        tracing::warn!(thread = %t.id, error = %e, "a plan is not in the Inbox");
    }
}

/// The Bot's report, then why each step was accepted.
fn results(plan: &Plan) -> String {
    let mut text = plan.report.clone().unwrap_or_default();
    if !text.is_empty() {
        text.push_str("\n\n");
    }
    for s in &plan.steps {
        let why = s.accepted.as_deref().unwrap_or("accepted by you");
        text.push_str(&format!("- **{}**: {why}\n", s.title));
    }
    text
}

async fn start_steps<B: SessionBackend, H: Host>(
    backend: &B,
    host: &H,
    inbox: &Inbox,
    threads: &Threads,
    ws: &str,
) {
    // Each pass starts, fails or stops at one step, so it ends.
    loop {
        let all = threads.list();
        let next = in_workspace(&all, ws)
            .find_map(|t| Some((t.id.clone(), plans::ready(t.plan.as_ref()?)?.clone())));
        let Some((thread, step)) = next else { return };
        match workspace_bot::start_step(backend, host, inbox, ws, &thread, &step).await {
            Ok(id) => {
                tracing::info!(workspace = ws, thread, terminal = %id, "plan step started");
                // Else it would start again.
                let linked = threads.get(&thread).and_then(|r| r.thread.plan);
                let known = |p: Plan| {
                    p.steps
                        .iter()
                        .any(|s| s.terminal.as_deref() == Some(id.as_str()))
                };
                if !linked.is_some_and(known) {
                    tracing::warn!(thread, terminal = %id, "a started step was not saved");
                    return;
                }
            }
            // Three work already, or no backend: later.
            Err((ErrorCode::Conflict | ErrorCode::Backend, _)) => return,
            Err((_, why)) => {
                let why = format!("It did not start: {why}");
                let (saved, _) = threads.step_failed(&step.id, Some((&thread, &step.id)), why);
                let failed = saved.is_err();
                kept(&step.id, saved);
                if failed {
                    return;
                }
            }
        }
    }
}

async fn wake<B: SessionBackend, H: Host>(
    backend: &B,
    host: &H,
    inbox: &Inbox,
    threads: &Threads,
    ws: &str,
) {
    let at = now();
    let all = threads.list();
    let mut ids = Vec::new();
    for t in in_workspace(&all, ws).filter(|t| plans::needs_bot(t, at)) {
        let wakes = t.plan.as_ref().map_or(0, |p| p.wakes);
        let active = t
            .plan
            .as_ref()
            .is_some_and(|p| p.state == PlanState::Active);
        if wakes >= MAX_WAKES && active {
            let why = format!("The Bot worked on this {MAX_WAKES} times without a word from you.");
            kept(&t.id, threads.ask_user(&t.id, &why));
        } else {
            ids.push(t.id.clone());
        }
    }
    if ids.is_empty() {
        return;
    }
    match workspace_bot::wake(backend, host, inbox, ws).await {
        Ok(true) => {
            tracing::info!(workspace = ws, threads = ids.len(), "Workspace Bot woken");
            kept(ws, threads.told(&ids));
        }
        // It works; the next look tells it.
        Ok(false) => {}
        Err((_, e)) => {
            tracing::warn!(workspace = ws, error = %e, "the Workspace Bot was not woken")
        }
    }
}

fn cut(text: &str) -> String {
    if text.len() <= MAX_NOTE {
        return text.to_owned();
    }
    let mut end = MAX_NOTE - "…".len();
    while !text.is_char_boundary(end) {
        end -= 1;
    }
    format!("{}…", &text[..end])
}

/// An item's title is one line of at most 200 characters.
fn short(title: &str) -> String {
    title.chars().take(200).collect()
}
