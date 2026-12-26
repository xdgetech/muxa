//! The Workspace Bot (ADR 0124): one lasting talk per Workspace. The user's
//! message starts its turn, and the Bot's actions of that turn start Tasks
//! or reply to them, each in a Thread. Without a message since its last
//! actions, nothing it asks for runs. Message text never reaches a log.

use std::collections::BTreeMap;
use std::path::Path;
use std::sync::{Mutex, MutexGuard};
use std::time::{SystemTime, UNIX_EPOCH};

use muxa_backend::{SessionBackend, TerminalId, TerminalInfo};
use muxa_inbox::Inbox;
use muxa_protocol::v2::{BotAction, ErrorCode, ItemKind, PlaceSpec, WorkspaceBot};
use serde_json::{Value, json};
use tokio::sync::watch;

use crate::paused;
use crate::session::{code_of, start_code, task_code};
use crate::task_actions::{self, Refusal};
use crate::task_items::is_agent;
use crate::tasks::{self, BOT, DIR, Host, TaskSpec, WORKSPACE};
use crate::threads::{Started, Threads, kept};

/// Its `muxa.bot` label. No Bot of the user can have it: `@` is not allowed
/// in their names.
pub const WORKSPACE_BOT: &str = "@workspace";
const TALK_TITLE: &str = "Workspace Bot";
/// Tasks the Bot started that work at once, per Workspace.
const MAX_RUNNING: usize = 3;
/// Actions kept per Workspace for the apps.
const MAX_ACTIONS: usize = 20;
/// Open Threads the Bot is told about, the newest first.
const MAX_THREADS: usize = 50;
/// Characters of a Thread's goal the Bot is told.
const MAX_GOAL: usize = 500;
const MAX_TITLE: usize = 200;

/// What the Bot asks for.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Action {
    StartTask {
        title: String,
        goal: String,
        place: PlaceSpec,
        thread: Option<String>,
    },
    Reply {
        /// The agent's terminal id, as the turn named it.
        task: String,
        text: String,
    },
}

/// What the user said that the Bot has not acted on.
#[derive(Debug, Clone)]
struct Turn {
    text: String,
    /// The Thread the user picked with the last message.
    thread: Option<String>,
}

/// The Workspace Bots' turns, by Workspace. In memory: after a restart the
/// Bot waits for the next message.
#[derive(Default)]
pub struct WorkspaceBots {
    /// Two messages at once must not start two Bots.
    delivery: tokio::sync::Mutex<()>,
    /// The oldest first. A message sent while the Bot works is a turn of its
    /// own: the Bot reads it after the one it works on.
    turns: Mutex<BTreeMap<String, Vec<Turn>>>,
    actions: Mutex<BTreeMap<String, Vec<BotAction>>>,
    changes: watch::Sender<u64>,
}

impl WorkspaceBots {
    pub fn changes(&self) -> watch::Receiver<u64> {
        self.changes.subscribe()
    }

    /// The last actions of each Workspace's Bot, the oldest first.
    pub fn list(&self) -> Vec<WorkspaceBot> {
        locked(&self.actions)
            .iter()
            .map(|(workspace, actions)| WorkspaceBot {
                workspace: workspace.clone(),
                actions: actions.clone(),
            })
            .collect()
    }

    /// Adds the message to the turn the Bot has not acted on, or, when the
    /// Bot is `busy`, as the next turn.
    fn said(&self, workspace: &str, text: &str, thread: Option<&str>, busy: bool) {
        let mut all = locked(&self.turns);
        let turns = all.entry(workspace.to_owned()).or_default();
        match turns.last_mut().filter(|_| !busy) {
            Some(turn) => {
                turn.text.push_str("\n\n");
                turn.text.push_str(text);
                turn.thread = thread.map(str::to_owned);
            }
            None => turns.push(Turn {
                text: text.to_owned(),
                thread: thread.map(str::to_owned),
            }),
        }
    }

    fn turns(&self, workspace: &str) -> Vec<Turn> {
        let all = locked(&self.turns);
        all.get(workspace).cloned().unwrap_or_default()
    }

    fn put_back(&self, workspace: &str, turns: Vec<Turn>) {
        locked(&self.turns).insert(workspace.to_owned(), turns);
    }

    /// The Bot acted on its oldest turn.
    fn answered(&self, workspace: &str) {
        if let Some(turns) = locked(&self.turns).get_mut(workspace)
            && !turns.is_empty()
        {
            turns.remove(0);
        }
    }

    fn acted(&self, workspace: &str, action: BotAction) {
        let mut all = locked(&self.actions);
        let list = all.entry(workspace.to_owned()).or_default();
        list.push(action);
        let over = list.len().saturating_sub(MAX_ACTIONS);
        list.drain(..over);
        drop(all);
        self.changes.send_modify(|r| *r += 1);
    }
}

fn locked<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    // Every change is one step, so a panic leaves usable data.
    m.lock().unwrap_or_else(|e| e.into_inner())
}

pub fn is_workspace_bot(t: &TerminalInfo) -> bool {
    is_agent(t) && t.labels.get(BOT).is_some_and(|b| b == WORKSPACE_BOT)
}

fn is_bot_of(t: &TerminalInfo, workspace: &str) -> bool {
    is_workspace_bot(t) && t.labels.get(WORKSPACE).is_some_and(|w| w == workspace)
}

/// The agent reported that its turn is over.
fn turn_ended(t: &TerminalInfo) -> bool {
    t.status
        .as_ref()
        .is_some_and(|s| matches!(s.state.as_str(), "done" | "idle"))
}

fn bad(message: impl Into<String>) -> Refusal {
    (ErrorCode::BadRequest, message.into())
}

/// `workspace-message`: gives the user's message to the Workspace's Bot,
/// which starts or runs again first when it does not run.
pub(crate) async fn message<B: SessionBackend, H: Host>(
    backend: &B,
    host: &H,
    inbox: &Inbox,
    workspace: &str,
    text: &str,
    thread: Option<&str>,
) -> Result<TerminalInfo, Refusal> {
    let (Some(bots), Some(threads)) = (host.workspace_bots(), host.threads()) else {
        return Err(bad("this host has no Workspace Bot"));
    };
    if !host.workspaces().await.iter().any(|w| w == workspace) {
        return Err(bad(format!("no Workspace named {workspace:?}")));
    }
    let text = task_actions::checked_comment(text)?;
    if let Some(id) = thread {
        in_workspace(threads, id, workspace)?;
    }
    let _one = bots.delivery.lock().await;
    let live = backend
        .list()
        .await
        .map_err(|e| (code_of(&e), e.to_string()))?;
    let busy = live
        .iter()
        .any(|t| t.live && is_bot_of(t, workspace) && !turn_ended(t));
    let before = bots.turns(workspace);
    // Before it is sent: a quick Bot may act before the send returns.
    bots.said(workspace, &text, thread, busy);
    let told = turn_notes(&live, threads, workspace, thread);
    match deliver(backend, host, inbox, workspace, &text, &told).await {
        Ok(agent) => {
            if let Some(id) = thread {
                kept(id, threads.note(id, "message", &text));
            }
            tracing::info!(workspace, terminal = %agent.id, bytes = text.len(), "message sent");
            Ok(agent)
        }
        Err(e) => {
            bots.put_back(workspace, before);
            Err(e)
        }
    }
}

async fn deliver<B: SessionBackend, H: Host>(
    backend: &B,
    host: &H,
    inbox: &Inbox,
    workspace: &str,
    text: &str,
    told: &Value,
) -> Result<TerminalInfo, Refusal> {
    let note = async |t: &TerminalInfo| match t.labels.get(DIR) {
        Some(dir) => host
            .workspace_turn(Path::new(dir), told)
            .await
            .map_err(|e| (task_code(&e), e.to_string())),
        None => Ok(()),
    };
    let own = |t: &TerminalInfo| is_bot_of(t, workspace);
    let all = backend
        .list()
        .await
        .map_err(|e| (code_of(&e), e.to_string()))?;
    if let Some(agent) = all.iter().find(|t| t.live && own(t)) {
        note(agent).await?;
        task_actions::send_reply(backend, agent, text).await?;
        return Ok(agent.clone());
    }
    let paused = host.paused().await;
    if let Some(p) = paused.iter().map(paused::info_of).find(|t| own(t)) {
        note(&p).await?;
        let id = p.id.as_str();
        let (agent, _) = paused::resume(backend, host, inbox, id, Some(text)).await?;
        return Ok(agent);
    }
    if let Some(agent) = all.iter().find(|t| own(t)) {
        note(agent).await?;
        let id = task_actions::restart_agent(backend, host, inbox, agent, Some(text)).await?;
        return found(backend, &id).await;
    }
    let spec = TaskSpec {
        bot: Some(WORKSPACE_BOT.to_owned()),
        ..spec(workspace, TALK_TITLE, text, Vec::new())
    };
    let prepared = host
        .prepare(&spec)
        .await
        .map_err(|e| (task_code(&e), e.to_string()))?;
    host.workspace_turn(&prepared.dir, told)
        .await
        .map_err(|e| (task_code(&e), e.to_string()))?;
    let (agent, _) = tasks::start(backend, host, prepared)
        .await
        .map_err(|e| (start_code(&e), e.to_string()))?;
    Ok(agent)
}

async fn found<B: SessionBackend>(backend: &B, id: &TerminalId) -> Result<TerminalInfo, Refusal> {
    backend
        .get(id)
        .await
        .map_err(|e| (code_of(&e), e.to_string()))
}

fn spec(workspace: &str, title: &str, goal: &str, places: Vec<PlaceSpec>) -> TaskSpec {
    TaskSpec {
        workspace: workspace.to_owned(),
        title: title.to_owned(),
        goal: Some(goal.to_owned()),
        places,
        connections: Vec::new(),
        mcp: Vec::new(),
        plan: false,
        bot: None,
        chrome: None,
        agent_override: None,
    }
}

/// What the Bot reads before it answers: the Workspace's open Threads with
/// their open Tasks, and the Thread the user picked.
fn turn_notes(
    live: &[TerminalInfo],
    threads: &Threads,
    workspace: &str,
    picked: Option<&str>,
) -> Value {
    let state = |id: &str| {
        let t = live.iter().find(|t| t.id.as_str() == id)?;
        let reported = t.status.as_ref().map(|s| s.state.clone());
        Some(reported.unwrap_or_else(|| if t.live { "running" } else { "ended" }.to_owned()))
    };
    let open: Vec<Value> = threads
        .list()
        .iter()
        .filter(|t| t.workspace.as_deref() == Some(workspace))
        .filter(|t| !t.done || Some(t.id.as_str()) == picked)
        .take(MAX_THREADS)
        .map(|t| {
            let goal = threads.get(&t.id).and_then(|r| {
                let first = r.log.into_iter().find(|e| e.kind == "task")?;
                Some(first.text?.chars().take(MAX_GOAL).collect::<String>())
            });
            let tasks: Vec<Value> = t
                .tasks
                .iter()
                .filter(|t| !t.closed)
                .map(|t| {
                    let state = state(&t.terminal).unwrap_or_else(|| "paused".to_owned());
                    json!({"task": t.terminal, "title": t.title, "state": state})
                })
                .collect();
            json!({"thread": t.id, "title": t.title, "goal": goal, "tasks": tasks})
        })
        .collect();
    json!({"picked_thread": picked, "threads": open})
}

fn in_workspace(threads: &Threads, id: &str, workspace: &str) -> Result<(), Refusal> {
    let found = threads.get(id).map(|r| r.thread.workspace);
    if found.is_some_and(|w| w.as_deref() == Some(workspace)) {
        return Ok(());
    }
    let message = format!("no Thread {id} in Workspace {workspace:?}");
    Err((ErrorCode::NotFound, message))
}

/// Runs the actions of the Bot's turn, one after the other. The result of
/// each goes to the apps and back to the Bot. A turn whose actions all
/// failed stays open, so the Bot can correct them after the next message.
pub async fn run_actions<B: SessionBackend, H: Host>(
    backend: &B,
    host: &H,
    inbox: &Inbox,
    workspace: &str,
    actions: Vec<Action>,
) -> Vec<BotAction> {
    let (Some(bots), Some(threads)) = (host.workspace_bots(), host.threads()) else {
        return Vec::new();
    };
    let turns = bots.turns(workspace);
    let mut results = Vec::new();
    let mut logged: Vec<String> = turns.iter().filter_map(|t| t.thread.clone()).collect();
    for action in actions {
        let (kind, title) = match &action {
            Action::StartTask { title, .. } => ("start-task", title.clone()),
            Action::Reply { task, .. } => ("reply", task_title(threads, task)),
        };
        let mut result = BotAction {
            at: now(),
            kind: kind.to_owned(),
            title,
            thread: None,
            terminal: None,
            error: None,
        };
        let ran = if turns.is_empty() {
            Err(bad(
                "the user sent no message since your last actions; wait for one",
            ))
        } else {
            run(backend, host, inbox, threads, workspace, &turns, &action).await
        };
        match ran {
            Ok(terminal) => {
                let thread = threads.of(&terminal);
                // The log says why the Task started or changed.
                if let (Some(id), Some(turn)) = (&thread, turns.first())
                    && !logged.contains(id)
                {
                    kept(id, threads.note(id, "message", &turn.text));
                    logged.push(id.clone());
                }
                tracing::info!(workspace, terminal, kind, "Workspace Bot action");
                result.thread = thread;
                result.terminal = Some(terminal);
            }
            Err((_, why)) => {
                tracing::info!(workspace, kind, "Workspace Bot action refused");
                result.error = Some(why);
            }
        }
        bots.acted(workspace, result.clone());
        results.push(result);
    }
    if results.iter().any(|r| r.error.is_none()) {
        bots.answered(workspace);
    }
    results
}

/// The agent terminal the action started or spoke to.
async fn run<B: SessionBackend, H: Host>(
    backend: &B,
    host: &H,
    inbox: &Inbox,
    threads: &Threads,
    workspace: &str,
    turns: &[Turn],
    action: &Action,
) -> Result<String, Refusal> {
    let picked = |thread: Option<&str>| {
        let open = |t: &Turn| t.thread.is_none() || t.thread.as_deref() == thread;
        match turns.first().and_then(|t| t.thread.as_ref()) {
            Some(p) if !turns.iter().any(open) => {
                Err(bad(format!("the user picked Thread {p}; use it")))
            }
            _ => Ok(()),
        }
    };
    match action {
        Action::StartTask {
            title,
            goal,
            place,
            thread,
        } => {
            picked(thread.as_deref())?;
            if let Some(id) = thread {
                in_workspace(threads, id, workspace)?;
            }
            let title = title.trim();
            if title.is_empty() || title.chars().count() > MAX_TITLE {
                return Err(bad(format!("title is 1 to {MAX_TITLE} characters")));
            }
            let goal = task_actions::checked_comment(goal)?;
            check_place(host, workspace, place).await?;
            check_running(backend, threads, workspace).await?;
            let spec = spec(workspace, title, &goal, vec![place.clone()]);
            let (agent, _) =
                start_new(backend, host, inbox, &spec, thread.as_deref(), true).await?;
            Ok(agent.id.as_str().to_owned())
        }
        Action::Reply { task, text } => {
            let known = threads.list().into_iter().find(|t| {
                t.workspace.as_deref() == Some(workspace)
                    && t.tasks.iter().any(|t| t.terminal == *task && !t.closed)
            });
            let Some(thread) = known else {
                let message = format!("no open Task {task} in this Workspace");
                return Err((ErrorCode::NotFound, message));
            };
            picked(Some(&thread.id))?;
            let text = task_actions::checked_comment(text)?;
            let now_on =
                task_actions::reply_to(backend, host, inbox, task, &text, "bot-reply").await?;
            // As Request changes does: the review is answered.
            for i in inbox.view().items {
                if i.kind == ItemKind::Review && i.terminal.as_deref() == Some(now_on.as_str()) {
                    task_actions::done(inbox, &i.id)?;
                }
            }
            Ok(now_on.as_str().to_owned())
        }
    }
}

/// The Bot works on a new branch of a repo of the Workspace, or reads.
async fn check_place<H: Host>(host: &H, ws: &str, place: &PlaceSpec) -> Result<(), Refusal> {
    let (repo, branch) = match place {
        PlaceSpec::AllRead => return Ok(()),
        PlaceSpec::Read { repo } => (repo, None),
        PlaceSpec::Branch { repo, branch, .. } => (repo, Some(branch)),
        _ => return Err(bad("this place is not allowed for the Workspace Bot")),
    };
    let refused = |e: tasks::TaskError| (task_code(&e), e.to_string());
    let all = host.workspace_list().await.map_err(refused)?;
    let repos = all
        .into_iter()
        .find(|w| w.name == ws)
        .map(|w| w.repos)
        .unwrap_or_default();
    if !repos.contains(repo) {
        let known = repos.join(", ");
        return Err(bad(format!(
            "{repo:?} is not a repo of this Workspace; its repos: {known}"
        )));
    }
    match branch {
        Some(b) => host.check_new_branch(ws, repo, b).await.map_err(refused),
        None => Ok(()),
    }
}

async fn check_running<B: SessionBackend>(
    backend: &B,
    threads: &Threads,
    workspace: &str,
) -> Result<(), Refusal> {
    let all = backend
        .list()
        .await
        .map_err(|e| (code_of(&e), e.to_string()))?;
    let works = |id: &str| {
        all.iter()
            .any(|t| t.live && t.id.as_str() == id && !turn_ended(t))
    };
    let running = threads
        .list()
        .iter()
        .filter(|t| t.workspace.as_deref() == Some(workspace))
        .flat_map(|t| &t.tasks)
        .filter(|t| t.by_bot && !t.closed && works(&t.terminal))
        .count();
    if running < MAX_RUNNING {
        return Ok(());
    }
    let message = format!("{running} Tasks you started still work; wait until one is done");
    Err((ErrorCode::Conflict, message))
}

/// Makes the places, starts the agent and puts the Task into its Thread.
pub(crate) async fn start_new<B: SessionBackend, H: Host>(
    backend: &B,
    host: &H,
    inbox: &Inbox,
    spec: &TaskSpec,
    thread: Option<&str>,
    by_bot: bool,
) -> Result<(TerminalInfo, bool), Refusal> {
    let prepared = host
        .prepare(spec)
        .await
        .map_err(|e| (task_code(&e), e.to_string()))?;
    let (agent, existing) = tasks::start(backend, host, prepared)
        .await
        .map_err(|e| (start_code(&e), e.to_string()))?;
    tracing::info!(terminal = %agent.id, existing, "task agent");
    // A paused Task in this place keeps its Thread.
    paused::end_pauses(host, inbox, &agent).await;
    join(host, spec, &agent, thread, by_bot);
    Ok((agent, existing))
}

/// The started Task joins its Thread. A talk with a Bot has none.
pub(crate) fn join<H: Host>(
    host: &H,
    spec: &TaskSpec,
    terminal: &TerminalInfo,
    thread: Option<&str>,
    by_bot: bool,
) {
    let Some(threads) = host.threads().filter(|_| spec.bot.is_none()) else {
        return;
    };
    let started = Started {
        terminal,
        thread,
        title: &spec.title,
        goal: spec.goal.as_deref(),
        by_bot,
    };
    kept(terminal.id.as_str(), threads.started(&started));
}

fn task_title(threads: &Threads, terminal: &str) -> String {
    threads
        .list()
        .into_iter()
        .flat_map(|t| t.tasks)
        .find(|t| t.terminal == terminal)
        .map_or_else(|| terminal.to_owned(), |t| t.title)
}

fn now() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| d.as_secs())
}
