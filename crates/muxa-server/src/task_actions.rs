//! The Task actions of an Inbox item: Approve closes the Task of a Review
//! item (ADR 0068 §7, ADR 0043), Request changes gives the user's reply to
//! its agent (ADR 0122), and Retry runs again what made a Failed item (ADR 0072).
//! The comment is the user's own input (invariant 2); it never reaches a log.

use std::collections::BTreeMap;
use std::path::Path;
use std::time::Duration;

use muxa_backend::{BackendError, SessionBackend, TerminalId, TerminalInfo};
use muxa_inbox::{Inbox, InboxError};
use muxa_protocol::v2::{ErrorCode, InboxItem, ItemKind, LoopSpec, Place, PlaceKind, WorktreeMode};

use crate::on_purpose::EndedOnPurpose;
use crate::paused;
use crate::session::{code_of, start_code, task_code};
use crate::shells;
use crate::task_items::is_agent;
use crate::tasks::{self, DIR, Host, PLACES};
use crate::threads::{Threads, kept};
use crate::workspace_bot;

pub(crate) type Refusal = (ErrorCode, String);

/// The longest comment Request changes types, in bytes.
pub const MAX_COMMENT: usize = 8 * 1024;
/// A killed terminal is removed once its program has ended.
const REMOVE_TRIES: u32 = 20;
const REMOVE_WAIT: Duration = Duration::from_millis(100);

/// `inbox-approve`: ends the agent, removes the Task's branch worktrees,
/// then marks the item Done. Nothing changes when the host refuses the close.
pub(crate) async fn approve<B: SessionBackend, H: Host>(
    backend: &B,
    host: &H,
    on_purpose: &EndedOnPurpose,
    inbox: &Inbox,
    id: &str,
    mode: WorktreeMode,
) -> Result<(), Refusal> {
    let item = inbox.item(id).map_err(inbox_refused)?;
    if item.kind == ItemKind::Review
        && let (Some(thread), Some(threads)) = (&item.thread, host.threads())
    {
        approve_thread(backend, host, on_purpose, inbox, threads, thread, mode).await?;
        return done(inbox, id);
    }
    let item = linked(inbox, id, ItemKind::Review)?;
    // A step of a running plan keeps its Task: later steps start from it.
    if let (Some(threads), Some(terminal)) = (host.threads(), &item.terminal)
        && threads
            .user_accepts(terminal)
            .map_err(|e| (ErrorCode::Backend, e))?
    {
        return done(inbox, id);
    }
    let agent = task_agent(backend, &item).await?;
    end_task(backend, host, on_purpose, &agent, mode).await?;
    if let Some(threads) = host.threads() {
        let id = agent.id.as_str();
        kept(id, threads.closed(id, "approved"));
    }
    done(inbox, id)
}

/// Closes every open Task of the Thread (ADR 0125). All are checked first, so
/// work that is not merged stops it before anything is removed.
async fn approve_thread<B: SessionBackend, H: Host>(
    backend: &B,
    host: &H,
    on_purpose: &EndedOnPurpose,
    inbox: &Inbox,
    threads: &Threads,
    thread: &str,
    mode: WorktreeMode,
) -> Result<(), Refusal> {
    let Some(record) = threads.get(thread) else {
        return Err((ErrorCode::NotFound, format!("no Thread {thread}")));
    };
    let mut open = Vec::new();
    for t in record.thread.tasks.iter().filter(|t| !t.closed) {
        let agent = match backend.get(&TerminalId::new(&t.terminal)).await {
            Ok(agent) => Some(agent),
            Err(BackendError::NotFound(_)) => paused::find(host, &t.terminal)
                .await
                .map(|p| paused::info_of(&p)),
            Err(e) => return Err((code_of(&e), e.to_string())),
        };
        if let Some(agent) = &agent {
            host.check_close(&places_of(agent), mode)
                .await
                .map_err(refused)?;
        }
        open.push((t.terminal.as_str(), agent.is_some()));
    }
    for (terminal, there) in open {
        if there {
            close_task(backend, host, on_purpose, inbox, terminal, mode).await?;
        } else {
            // Its agent was removed outside muxa; its places are not known.
            tracing::info!(terminal, "an approved Task has no agent any more");
            kept(terminal, threads.closed(terminal, "closed"));
        }
    }
    Ok(())
}

/// `close-task` (ADR 0079): closes the Task of `terminal` as Approve does,
/// without an item, and marks the Task's open items Done.
pub(crate) async fn close_task<B: SessionBackend, H: Host>(
    backend: &B,
    host: &H,
    on_purpose: &EndedOnPurpose,
    inbox: &Inbox,
    terminal: &str,
    mode: WorktreeMode,
) -> Result<(), Refusal> {
    let agent = match backend.get(&TerminalId::new(terminal.to_owned())).await {
        Ok(agent) => agent,
        Err(e @ BackendError::NotFound(_)) => {
            return match paused::find(host, terminal).await {
                Some(p) => paused::close(backend, host, inbox, &p, mode).await,
                None => Err((code_of(&e), e.to_string())),
            };
        }
        Err(e) => return Err((code_of(&e), e.to_string())),
    };
    if !is_agent(&agent) {
        let message = format!("{terminal} is not a Task's agent; only a Task closes this way");
        return Err((ErrorCode::BadRequest, message));
    }
    end_task(backend, host, on_purpose, &agent, mode).await?;
    if let Some(threads) = host.threads() {
        kept(terminal, threads.closed(terminal, "closed"));
    }
    // A pause whose terminal was not removed ends with it.
    host.pause_drop(terminal).await.map_err(refused)?;
    done_all(inbox, terminal)
}

/// Marks every open item of the agent `terminal` Done.
pub(crate) fn done_all(inbox: &Inbox, terminal: &str) -> Result<(), Refusal> {
    let open: Vec<String> = inbox
        .view()
        .items
        .into_iter()
        .filter(|i| i.terminal.as_deref() == Some(terminal))
        .map(|i| i.id)
        .collect();
    for id in open {
        done(inbox, &id)?;
    }
    Ok(())
}

/// Ends the agent, its loop and its shells, then removes the Task's branch
/// worktrees. Nothing changes when the host refuses the close.
async fn end_task<B: SessionBackend, H: Host>(
    backend: &B,
    host: &H,
    on_purpose: &EndedOnPurpose,
    agent: &TerminalInfo,
    mode: WorktreeMode,
) -> Result<(), Refusal> {
    let places = places_of(agent);
    host.check_close(&places, mode).await.map_err(refused)?;
    stop_loop(host, agent).await;
    end_agent(backend, on_purpose, agent).await?;
    if let Some(dir) = agent.labels.get(DIR) {
        shells::close_all(backend, dir).await;
    }
    stop_left(backend, host, agent.id.as_str(), &places).await;
    if let Err(e) = host.close_places(&places, mode).await {
        // The agent is gone; a paused record keeps the Task listed, so the
        // user sees it and can close it again.
        let kept = paused::keep_unclosed(host, agent).await;
        let retry = if kept {
            " The Task stays paused; close it again to retry."
        } else {
            ""
        };
        let message = format!("the agent ended, but its places were not all removed: {e}.{retry}");
        return Err((task_code(&e), message));
    }
    tracing::info!(terminal = %agent.id, places = places.len(), "task closed");
    Ok(())
}

/// Stops what the Task `id` left running in its folders and branch
/// worktrees (ADR 0108). A place that another live terminal or paused Task
/// also uses is left alone, and so is every place when that is unknown.
pub(crate) async fn stop_left<B: SessionBackend, H: Host>(
    backend: &B,
    host: &H,
    id: &str,
    places: &[Place],
) {
    let mut others = match backend.list().await {
        Ok(all) => all
            .iter()
            .filter(|t| t.live && t.id.as_str() != id)
            .flat_map(|t| paths_on(&t.labels))
            .collect::<Vec<String>>(),
        Err(e) => {
            tracing::warn!(terminal = id, error = %e, "terminals not listed; no process stopped");
            return;
        }
    };
    for p in host.paused().await {
        if p.terminal.id != id {
            others.extend(paths_on(&p.terminal.labels));
        }
    }
    let own: Vec<Place> = places
        .iter()
        .filter(|p| matches!(p.kind, PlaceKind::Folder | PlaceKind::Branch))
        .filter(|p| !others.iter().any(|o| overlap(o, &p.path)))
        .cloned()
        .collect();
    if !own.is_empty() {
        host.stop_processes(&own).await;
    }
}

/// The working place and every place on a terminal's labels.
fn paths_on(labels: &BTreeMap<String, String>) -> Vec<String> {
    let places: Vec<Place> = labels
        .get(PLACES)
        .and_then(|raw| serde_json::from_str(raw).ok())
        .unwrap_or_default();
    labels
        .get(DIR)
        .cloned()
        .into_iter()
        .chain(places.into_iter().map(|p| p.path))
        .collect()
}

fn overlap(a: &str, b: &str) -> bool {
    let (a, b) = (Path::new(a), Path::new(b));
    a.starts_with(b) || b.starts_with(a)
}

/// `inbox-request-changes`: the user's reply to any item of a Task (ADR 0122).
/// A live agent gets it typed as the user's input; an ended or paused one
/// starts again with it. Then the item is Done.
pub(crate) async fn request_changes<B: SessionBackend, H: Host>(
    backend: &B,
    host: &H,
    inbox: &Inbox,
    id: &str,
    comment: &str,
) -> Result<(), Refusal> {
    let item = inbox.item(id).map_err(inbox_refused)?;
    // The item of a plan: its Workspace Bot takes the answer (ADR 0125).
    if let (Some(thread), Some(ws)) = (&item.thread, &item.workspace) {
        let to = workspace_bot::To {
            workspace: ws,
            thread: Some(thread),
            project: None,
        };
        workspace_bot::message(backend, host, inbox, &to, comment).await?;
        // The plan may have gone on and resolved it already.
        return match done(inbox, id) {
            Err((ErrorCode::NotFound, _)) => Ok(()),
            r => r,
        };
    }
    let Some(terminal) = item.terminal.as_deref() else {
        return Err((
            ErrorCode::BadRequest,
            format!("{id} was not made by a Task; there is no agent to reply to"),
        ));
    };
    let comment = checked_comment(comment)?;
    reply_to(backend, host, inbox, terminal, &comment, "reply").await?;
    done(inbox, id)
}

/// `task-message`: the user's message from the Task's Chat (ADR 0131). It is
/// a reply without an item, so it answers the Task's open review too.
pub(crate) async fn message<B: SessionBackend, H: Host>(
    backend: &B,
    host: &H,
    inbox: &Inbox,
    terminal: &str,
    text: &str,
) -> Result<TerminalInfo, Refusal> {
    let text = checked_comment(text)?;
    let paused = paused::find(host, terminal).await;
    let known = match &paused {
        Some(p) => paused::info_of(p),
        None => agent_of(backend, terminal).await?,
    };
    // Its messages open a turn, which only `workspace-message` does (ADR 0124).
    if workspace_bot::is_workspace_bot(&known) {
        return Err((
            ErrorCode::BadRequest,
            format!("{terminal} is a Workspace Bot; write to it with workspace-message"),
        ));
    }
    let now_on = reply_to(backend, host, inbox, terminal, &text, "reply").await?;
    review_answered(inbox, &now_on)?;
    agent_of(backend, now_on.as_str()).await
}

/// The Task's open review is answered, as Request changes does.
pub(crate) fn review_answered(inbox: &Inbox, agent: &TerminalId) -> Result<(), Refusal> {
    for i in inbox.view().items {
        if i.kind == ItemKind::Review && i.terminal.as_deref() == Some(agent.as_str()) {
            done(inbox, &i.id)?;
        }
    }
    Ok(())
}

/// Gives `comment` to the Task of `terminal`, and logs it in its Thread as
/// `kind`. The agent's id now: an ended or paused one started again.
pub(crate) async fn reply_to<B: SessionBackend, H: Host>(
    backend: &B,
    host: &H,
    inbox: &Inbox,
    terminal: &str,
    comment: &str,
    kind: &str,
) -> Result<TerminalId, Refusal> {
    let now_on = if paused::find(host, terminal).await.is_some() {
        let (agent, existing) =
            paused::resume(backend, host, inbox, terminal, Some(comment)).await?;
        if existing {
            send_reply(backend, &agent, comment).await?;
        }
        agent.id
    } else {
        let agent = agent_of(backend, terminal).await?;
        if agent.live {
            send_reply(backend, &agent, comment).await?;
            agent.id
        } else {
            restart_agent(backend, host, inbox, &agent, Some(comment)).await?
        }
    };
    if let Some(threads) = host.threads() {
        let id = now_on.as_str();
        kept(id, threads.said(id, kind, Some(comment)));
        kept(id, threads.step_goes_on(id, kind == "reply", comment));
    }
    Ok(now_on)
}

/// Types the reply. An agent at a menu gets none: the text and its Return
/// would pick a choice the user did not see (ADR 0009).
pub(crate) async fn send_reply<B: SessionBackend>(
    backend: &B,
    agent: &TerminalInfo,
    comment: &str,
) -> Result<(), Refusal> {
    let waits = agent
        .status
        .as_ref()
        .is_some_and(|s| matches!(s.state.as_str(), "blocked" | "waiting"));
    if waits {
        return Err((
            ErrorCode::Conflict,
            "the agent waits on a choice; answer it in the Task's Chat first".into(),
        ));
    }
    type_comment(backend, agent, comment)
        .await
        .map_err(|e| (code_of(&e), format!("the reply was not typed: {e}")))?;
    tracing::info!(terminal = %agent.id, bytes = comment.len(), "reply sent");
    Ok(())
}

/// `inbox-retry`: a Routine runs again; a Task's live agent restarts its
/// loop from 0; an ended agent starts again in its working place.
pub(crate) async fn retry<B: SessionBackend, H: Host>(
    backend: &B,
    host: &H,
    inbox: &Inbox,
    id: &str,
) -> Result<(), Refusal> {
    let item = inbox.item(id).map_err(inbox_refused)?;
    if item.kind != ItemKind::Failed {
        return Err((
            ErrorCode::BadRequest,
            format!("{id} is not a Failed item; only those can be retried"),
        ));
    }
    if let Some(r) = &item.routine {
        host.run_routine(backend, &r.workspace, &r.name)
            .await
            .map_err(refused)?;
    } else if item.terminal.is_some() {
        let agent = task_agent(backend, &item).await?;
        if agent.live {
            restart_loop(host, &agent).await?;
        } else {
            restart_agent(backend, host, inbox, &agent, None).await?;
        }
    } else {
        return Err((
            ErrorCode::BadRequest,
            format!("{id} was not made by a Routine or a Task; there is nothing to retry"),
        ));
    }
    done(inbox, id)
}

/// The open item `id` of `kind` that a Task made.
fn linked(inbox: &Inbox, id: &str, kind: ItemKind) -> Result<InboxItem, Refusal> {
    let item = inbox.item(id).map_err(inbox_refused)?;
    if item.kind != kind || item.terminal.is_none() {
        return Err((
            ErrorCode::BadRequest,
            format!("{id} is not a {kind:?} item of a Task; mark it Done instead"),
        ));
    }
    Ok(item)
}

/// The agent terminal of a Task's item, live or ended.
async fn task_agent<B: SessionBackend>(
    backend: &B,
    item: &InboxItem,
) -> Result<TerminalInfo, Refusal> {
    agent_of(backend, item.terminal.as_deref().unwrap_or_default()).await
}

async fn agent_of<B: SessionBackend>(backend: &B, terminal: &str) -> Result<TerminalInfo, Refusal> {
    let t = backend
        .get(&TerminalId::new(terminal))
        .await
        .map_err(|e| match e {
            BackendError::NotFound(_) => (
                ErrorCode::NotFound,
                format!(
                    "the Task's agent terminal {terminal} is gone, so muxa cannot find its places; mark the item Done instead"
                ),
            ),
            e => (code_of(&e), e.to_string()),
        })?;
    if is_agent(&t) {
        Ok(t)
    } else {
        Err((
            ErrorCode::BadRequest,
            format!("{terminal} is not a Task's agent"),
        ))
    }
}

/// The places on the agent's label; none when it has no readable label.
pub(crate) fn places_of(agent: &TerminalInfo) -> Vec<Place> {
    let Some(raw) = agent.labels.get(PLACES) else {
        return Vec::new();
    };
    serde_json::from_str(raw).unwrap_or_else(|e| {
        tracing::warn!(terminal = %agent.id, error = %e, "unreadable places label");
        Vec::new()
    })
}

/// Stops the agent's loop while it still works; a finished one stays as it is.
pub(crate) async fn stop_loop<H: Host>(host: &H, agent: &TerminalInfo) {
    let id = agent.id.as_str();
    let active =
        host.loops().await.into_iter().any(|l| {
            l.terminal == id && matches!(l.state.as_str(), "armed" | "checking" | "paused")
        });
    if active && let Err(e) = host.loop_stop(id).await {
        tracing::info!(terminal = %agent.id, error = %e, "the Task Loop did not stop");
    }
}

/// Kills a live agent and removes its terminal. A kill that fails stops the
/// close; a terminal that stays is only logged.
pub(crate) async fn end_agent<B: SessionBackend>(
    backend: &B,
    on_purpose: &EndedOnPurpose,
    agent: &TerminalInfo,
) -> Result<(), Refusal> {
    if agent.live {
        on_purpose.mark(&agent.id);
        backend.kill(&agent.id).await.map_err(|e| {
            on_purpose.forget(&agent.id);
            let message = format!("the agent did not end, so nothing was removed: {e}");
            (code_of(&e), message)
        })?;
    }
    remove_terminal(backend, &agent.id).await;
    Ok(())
}

pub(crate) async fn remove_terminal<B: SessionBackend>(backend: &B, id: &TerminalId) {
    for _ in 0..REMOVE_TRIES {
        match backend.remove(id).await {
            Ok(()) | Err(BackendError::NotFound(_)) => return,
            Err(_) => tokio::time::sleep(REMOVE_WAIT).await,
        }
    }
    tracing::warn!(terminal = %id, "an ended terminal was not removed");
}

/// The comment as it is typed: newlines as `\n`, no other control character.
pub(crate) fn checked_comment(comment: &str) -> Result<String, Refusal> {
    let text = comment.replace("\r\n", "\n");
    let bad = |m: String| Err((ErrorCode::BadRequest, m));
    if text.trim().is_empty() {
        return bad("the comment is empty; say what to change".into());
    }
    if text.len() > MAX_COMMENT {
        return bad(format!("a comment has at most {MAX_COMMENT} bytes"));
    }
    if text
        .chars()
        .any(|c| c.is_control() && c != '\n' && c != '\t')
    {
        return bad(
            "the comment has a control character; send text, newlines and tabs only".into(),
        );
    }
    Ok(text.trim_end().to_owned())
}

/// Types the comment, then Return on its own (`typing::type_message`).
/// Several lines go as one bracketed paste.
async fn type_comment<B: SessionBackend>(
    backend: &B,
    agent: &TerminalInfo,
    comment: &str,
) -> Result<(), BackendError> {
    // The agent's own size: attaching does not resize it.
    let stream = backend.attach(&agent.id, agent.size, 0).await?;
    crate::typing::type_message(stream, comment).await
}

/// Starts the live agent's loop again with the same check, its count at 0.
async fn restart_loop<H: Host>(host: &H, agent: &TerminalInfo) -> Result<(), Refusal> {
    let id = agent.id.as_str();
    let lp = host
        .loops()
        .await
        .into_iter()
        .find(|l| l.terminal == id)
        .ok_or_else(|| {
            (
                ErrorCode::BadRequest,
                format!(
                    "the agent of {id} still runs and has no Task Loop; there is nothing to retry"
                ),
            )
        })?;
    let spec = LoopSpec {
        check: Some(lp.check),
        max_attempts: Some(lp.max_attempts),
        timeout: Some(lp.timeout),
    };
    host.loop_start(agent, &spec, true)
        .await
        .map(drop)
        .map_err(refused)
}

/// Runs the Workspace's agent again where `ended` worked, then removes the
/// ended terminal.
pub(crate) async fn restart_agent<B: SessionBackend, H: Host>(
    backend: &B,
    host: &H,
    inbox: &Inbox,
    ended: &TerminalInfo,
    reply: Option<&str>,
) -> Result<TerminalId, Refusal> {
    let prepared = host.restart(ended, reply).await.map_err(refused)?;
    let (started, existing) = tasks::start(backend, host, prepared)
        .await
        .map_err(|e| (start_code(&e), e.to_string()))?;
    tracing::info!(ended = %ended.id, terminal = %started.id, existing, "task agent restarted");
    paused::end_pauses(host, inbox, &started).await;
    // The Task's other items follow its new agent.
    inbox
        .change(|b, _| {
            b.retarget(ended.id.as_str(), started.id.as_str());
            Ok(())
        })
        .map_err(inbox_refused)?;
    if let Some(threads) = host.threads() {
        let id = started.id.as_str();
        kept(id, threads.retarget(ended.id.as_str(), id));
    }
    remove_terminal(backend, &ended.id).await;
    Ok(started.id)
}

pub(crate) fn done(inbox: &Inbox, id: &str) -> Result<(), Refusal> {
    inbox.change(|b, _| b.done(id)).map_err(inbox_refused)
}

fn refused(e: tasks::TaskError) -> Refusal {
    (task_code(&e), e.to_string())
}

fn inbox_refused(e: InboxError) -> Refusal {
    let code = match e {
        InboxError::Invalid(_) => ErrorCode::BadRequest,
        InboxError::NotFound(_) => ErrorCode::NotFound,
    };
    (code, e.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_comment_is_text_newlines_and_tabs_only() {
        assert_eq!(
            checked_comment("Rename it.\r\n\tAnd add a test.\n").unwrap(),
            "Rename it.\n\tAnd add a test."
        );
        assert!(checked_comment("  \n").is_err());
        assert!(checked_comment("stop\x1b[201~").is_err());
        assert!(checked_comment("a\rb").is_err());
        assert!(checked_comment(&"x".repeat(MAX_COMMENT + 1)).is_err());
        assert!(checked_comment(&"x".repeat(MAX_COMMENT)).is_ok());
    }
}
