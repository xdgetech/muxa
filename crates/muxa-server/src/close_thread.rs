//! Closes every open Task of a Thread: `thread-done` (ADR 0131) and Approve
//! on the review of a finished plan (ADR 0125). All Tasks are checked before
//! the first one closes. What the user wrote never reaches a log.

use muxa_backend::{BackendError, SessionBackend, TerminalId, TerminalInfo};
use muxa_inbox::Inbox;
use muxa_protocol::v2::{ErrorCode, ThreadTask, WorktreeMode};

use crate::on_purpose::EndedOnPurpose;
use crate::paused;
use crate::session::{code_of, task_code};
use crate::task_actions::{Refusal, close_task, done_all, places_of};
use crate::task_items::turn_ended;
use crate::tasks::{Host, TaskError};
use crate::threads::{Threads, kept};

/// A Task to close; no agent when its terminal was removed outside muxa.
struct Open {
    task: ThreadTask,
    agent: Option<TerminalInfo>,
}

/// `thread-done`: ends the plan, closes the open Tasks, then marks the Thread
/// done. With `remove`, a Task that still works or holds work refuses it all,
/// and nothing changes.
pub(crate) async fn finish<B: SessionBackend, H: Host>(
    backend: &B,
    host: &H,
    on_purpose: &EndedOnPurpose,
    inbox: &Inbox,
    thread: &str,
    mode: WorktreeMode,
) -> Result<(), Refusal> {
    let (threads, _held) = held(host, thread).await?;
    let open = open_tasks(backend, host, threads, thread).await?;
    if mode == WorktreeMode::Remove {
        refuse(risks(host, &open, true).await?)?;
    }
    // First, so no waiting step starts while the others close.
    threads
        .end_plan(thread)
        .map_err(|e| (ErrorCode::Backend, e))?;
    close_all(backend, host, on_purpose, inbox, threads, &open, mode).await?;
    if !threads
        .mark_done(thread)
        .map_err(|e| (ErrorCode::Backend, e))?
    {
        let message = "the Thread is not done: one of its Tasks started again; try again";
        return Err((ErrorCode::Conflict, message.into()));
    }
    end_items(inbox, thread)
}

/// `inbox-approve` on the review of the Thread's finished plan.
pub(crate) async fn approve<B: SessionBackend, H: Host>(
    backend: &B,
    host: &H,
    on_purpose: &EndedOnPurpose,
    inbox: &Inbox,
    thread: &str,
    mode: WorktreeMode,
) -> Result<(), Refusal> {
    let (threads, _held) = held(host, thread).await?;
    let open = open_tasks(backend, host, threads, thread).await?;
    if mode == WorktreeMode::Remove {
        refuse(risks(host, &open, false).await?)?;
    }
    close_all(backend, host, on_purpose, inbox, threads, &open, mode).await
}

/// The Threads, with `thread` held: no Task starts in it meanwhile.
async fn held<'a, H: Host>(
    host: &'a H,
    thread: &str,
) -> Result<(&'a Threads, tokio::sync::OwnedMutexGuard<()>), Refusal> {
    let missing = || (ErrorCode::NotFound, format!("no Thread {thread}"));
    let threads = host.threads().ok_or_else(missing)?;
    threads.get(thread).ok_or_else(missing)?;
    Ok((threads, threads.hold(thread).await))
}

async fn open_tasks<B: SessionBackend, H: Host>(
    backend: &B,
    host: &H,
    threads: &Threads,
    thread: &str,
) -> Result<Vec<Open>, Refusal> {
    let tasks = threads.get(thread).map(|r| r.thread.tasks);
    let mut open = Vec::new();
    for task in tasks.into_iter().flatten().filter(|t| !t.closed) {
        let agent = match backend.get(&TerminalId::new(&task.terminal)).await {
            Ok(agent) => Some(agent),
            Err(BackendError::NotFound(_)) => paused::find(host, &task.terminal)
                .await
                .map(|p| paused::info_of(&p)),
            Err(e) => return Err((code_of(&e), e.to_string())),
        };
        open.push(Open { task, agent });
    }
    Ok(open)
}

/// What closing `open` would stop or lose: a line for each Task that has some.
async fn risks<H: Host>(host: &H, open: &[Open], working: bool) -> Result<Vec<String>, Refusal> {
    let looping: Vec<String> = host
        .loops()
        .await
        .into_iter()
        .filter(|l| paused::ACTIVE.contains(&l.state.as_str()))
        .map(|l| l.terminal)
        .collect();
    let mut lines = Vec::new();
    for o in open {
        let Some(agent) = &o.agent else { continue };
        let mut found = Vec::new();
        if working && let Some(why) = still_works(agent, &looping) {
            found.push(why.to_owned());
        }
        match host
            .check_close(&places_of(agent), WorktreeMode::Remove)
            .await
        {
            Ok(()) => {}
            Err(TaskError::WouldLoseWork(why)) => found.push(why),
            Err(e) => return Err((task_code(&e), format!("{:?}: {e}", o.task.title))),
        }
        if !found.is_empty() {
            lines.push(format!("{:?}: {}", o.task.title, found.join("; ")));
        }
    }
    Ok(lines)
}

/// Only by what the agent reports itself; no report is not "finished".
fn still_works(agent: &TerminalInfo, looping: &[String]) -> Option<&'static str> {
    if agent.live && !turn_ended(agent) {
        return Some(match agent.status.as_ref().map(|s| s.state.as_str()) {
            Some("blocked" | "waiting") => "its agent waits for your answer",
            Some("working") => "its agent still works",
            _ => "its agent runs and did not report that it finished",
        });
    }
    let own = looping.iter().any(|id| id == agent.id.as_str());
    own.then_some("its Task Loop still runs")
}

fn refuse(risks: Vec<String>) -> Result<(), Refusal> {
    if risks.is_empty() {
        return Ok(());
    }
    Err((ErrorCode::WouldLoseWork, risks.join("\n")))
}

/// Closes each Task. One that fails does not stop the others: the error says
/// which closed and which are left, and the same request closes the rest.
async fn close_all<B: SessionBackend, H: Host>(
    backend: &B,
    host: &H,
    on_purpose: &EndedOnPurpose,
    inbox: &Inbox,
    threads: &Threads,
    open: &[Open],
    mode: WorktreeMode,
) -> Result<(), Refusal> {
    let (mut closed, mut left) = (Vec::new(), Vec::new());
    let mut code = None;
    for o in open {
        let terminal = o.task.terminal.as_str();
        let result = if o.agent.is_some() {
            close_task(backend, host, on_purpose, inbox, terminal, mode).await
        } else {
            // Its places are not known.
            tracing::info!(terminal, "a Task to close has no agent any more");
            kept(terminal, threads.closed(terminal, "closed"));
            done_all(inbox, terminal)
        };
        match result {
            Ok(()) => closed.push(format!("{:?}", o.task.title)),
            Err((c, why)) => {
                code.get_or_insert(c);
                left.push(format!("{:?}: {why}", o.task.title));
            }
        }
    }
    let Some(code) = code else { return Ok(()) };
    // `would-lose-work` says that nothing changed.
    let code = match code {
        ErrorCode::WouldLoseWork => ErrorCode::Conflict,
        code => code,
    };
    let done = match closed.as_slice() {
        [] => String::new(),
        all => format!("Closed: {}.\n", all.join(", ")),
    };
    let left = left.join("\n");
    let message =
        format!("Not every Task closed. {done}Still open:\n{left}\nTry again to close the rest.");
    Err((code, message))
}

/// Marks the plan's own items Done; each Task's went with the Task.
pub(crate) fn end_items(inbox: &Inbox, thread: &str) -> Result<(), Refusal> {
    inbox
        .change(|b, _| {
            b.end_plan_items(thread, None);
            Ok(())
        })
        .map_err(|e| (ErrorCode::Backend, e.to_string()))
}
