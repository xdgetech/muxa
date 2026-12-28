//! The Workspace Bot (ADR 0124): one lasting talk per Workspace. The user's
//! message starts its turn, and the Bot's actions of that turn start Tasks
//! or reply to them, each in a Thread. Without a message since its last
//! actions, it starts nothing outside an approved plan (ADR 0125). Message
//! text never reaches a log.

use std::collections::{BTreeMap, BTreeSet};
use std::path::Path;
use std::sync::{Mutex, MutexGuard};
use std::time::{SystemTime, UNIX_EPOCH};

use muxa_backend::{SessionBackend, TerminalId, TerminalInfo};
use muxa_inbox::Inbox;
use muxa_protocol::v2::{
    BotAction, ErrorCode, PlaceSpec, Plan, PlanStep, StepState, Workspace, WorkspaceBot,
};
use serde_json::{Value, json};
use tokio::sync::watch;
use tokio::time::Instant;

use crate::bot_talks::{Place, Talks};
use crate::message_images::{self, FromBot, with_images};
use crate::paused;
use crate::plan_runner;
use crate::plans::{MAX_CHANGES, NewStep, NewThread, Verdict};
use crate::projects;
use crate::session::{code_of, start_code, task_code};
use crate::task_actions::{self, Refusal};
use crate::task_items::{is_agent, turn_ended};
use crate::tasks::{self, AGENT, BOT, DIR, Host, TaskSpec, WORKSPACE};
use crate::threads::{Started, Threads, kept};
use crate::uploads;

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
        /// The Project of a new Thread (ADR 0126).
        project: Option<String>,
        /// Paths in the Bot's place (ADR 0134).
        images: Vec<String>,
        /// ADR 0137; none: the Thread's, else the Workspace's.
        agent: Option<String>,
    },
    Reply {
        /// The agent's terminal id, as the turn named it.
        task: String,
        text: String,
        images: Vec<String>,
    },
    /// ADR 0125: steps the user approves together. No thread: a new one.
    Plan {
        title: String,
        summary: Option<String>,
        thread: Option<String>,
        project: Option<String>,
        /// Of the steps that name none, and of a new Thread.
        agent: Option<String>,
        steps: Vec<NewStep>,
    },
    Accept {
        thread: String,
        step: String,
        text: String,
    },
    Change {
        thread: String,
        step: String,
        text: String,
    },
    /// Stops the plan until the user answers.
    Ask { thread: String, text: String },
    /// What the user should know about the finished plan.
    Report { thread: String, text: String },
}

impl Action {
    /// Whether it needs a message of the user. A plan only waits for
    /// approval, and the rest stays inside an approved one.
    fn needs_message(&self) -> bool {
        matches!(self, Action::StartTask { .. } | Action::Reply { .. })
    }
}

/// What an action did.
struct Ran {
    thread: Option<String>,
    terminal: Option<String>,
}

/// What the Bot reads when a step of a plan needs it. The turn file says
/// the rest.
const WAKE: &str = "muxa: a step of your plan needs you. Read .muxa/turn.json, then act.";

/// In every turn file: a Bot whose talk began before ADR 0137 has a brief
/// that does not say it.
const AGENT_RULE: &str = "start-task, plan and each step of a plan take \"agent\": \
     \"claude-code\" or \"codex\". Give it only when the user names an agent. Without it a Task \
     starts on its Thread's agent, else on the Workspace's.";

/// What the user said that the Bot has not acted on.
#[derive(Debug, Clone)]
struct Turn {
    text: String,
    /// The Thread the user picked with the last message.
    thread: Option<String>,
    /// The Project the user wrote in (ADR 0128).
    project: Option<String>,
}

/// Where the user's message goes.
pub(crate) struct To<'a> {
    pub workspace: &'a str,
    /// The Thread the user picked.
    pub thread: Option<&'a str>,
    /// The Project the user wrote in (ADR 0128). A Thread wins.
    pub project: Option<&'a str>,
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
    /// The Workspaces whose Bot works because the host woke it: a message
    /// that comes meanwhile is not what it acts on.
    woken: Mutex<BTreeSet<String>>,
    actions: Mutex<BTreeMap<String, Vec<BotAction>>>,
    /// Where the user's messages stand (ADR 0141).
    talks: Mutex<BTreeMap<String, Talks>>,
    changes: watch::Sender<u64>,
}

impl WorkspaceBots {
    pub fn changes(&self) -> watch::Receiver<u64> {
        self.changes.subscribe()
    }

    /// The last actions of each Workspace's Bot, the oldest first, and where
    /// the user's messages to it stand.
    pub fn list(&self) -> Vec<WorkspaceBot> {
        let actions = locked(&self.actions).clone();
        let talks = locked(&self.talks);
        let names: BTreeSet<&String> = actions.keys().chain(talks.keys()).collect();
        names
            .into_iter()
            .map(|workspace| WorkspaceBot {
                workspace: workspace.clone(),
                actions: actions.get(workspace).cloned().unwrap_or_default(),
                talks: talks.get(workspace).map(Talks::list).unwrap_or_default(),
            })
            .filter(|b| !b.actions.is_empty() || !b.talks.is_empty())
            .collect()
    }

    /// Changes the talks of `workspace` and tells the clients when they show
    /// something else.
    pub(crate) fn change_talks<T>(&self, workspace: &str, f: impl FnOnce(&mut Talks) -> T) -> T {
        let mut all = locked(&self.talks);
        let talks = all.entry(workspace.to_owned()).or_default();
        let before = talks.list();
        let result = f(talks);
        let changed = talks.list() != before;
        drop(all);
        if changed {
            self.changes.send_modify(|r| *r += 1);
        }
        result
    }

    pub(crate) fn each_talks(&self, f: impl Fn(&mut Talks)) {
        for workspace in self.talking() {
            self.change_talks(&workspace, &f);
        }
    }

    /// The Workspaces with talks.
    pub(crate) fn talking(&self) -> Vec<String> {
        locked(&self.talks).keys().cloned().collect()
    }

    /// Held while a message goes to a Bot, which may start its agent.
    pub(crate) async fn delivery(&self) -> tokio::sync::MutexGuard<'_, ()> {
        self.delivery.lock().await
    }

    pub(crate) fn has_agent(&self, all: &[TerminalInfo], workspace: &str) -> bool {
        all.iter().any(|t| t.live && is_bot_of(t, workspace))
    }

    /// Adds the message to the turn the Bot has not acted on, or, when the
    /// Bot is `busy`, as the next turn.
    fn said(&self, to: &To<'_>, text: &str, busy: bool) {
        let (thread, project) = (to.thread, to.project.map(str::to_owned));
        let mut all = locked(&self.turns);
        let turns = all.entry(to.workspace.to_owned()).or_default();
        match turns.last_mut().filter(|_| !busy) {
            Some(turn) => {
                turn.text.push_str("\n\n");
                turn.text.push_str(text);
                turn.thread = thread.map(str::to_owned);
                // Messages about two Projects leave the Bot free.
                if turn.project != project {
                    turn.project = None;
                }
            }
            None => turns.push(Turn {
                text: text.to_owned(),
                thread: thread.map(str::to_owned),
                project,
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

fn bad(message: impl Into<String>) -> Refusal {
    (ErrorCode::BadRequest, message.into())
}

/// `workspace-message`: gives the user's message to the Workspace's Bot,
/// which starts or runs again first when it does not run.
pub(crate) async fn message<B: SessionBackend, H: Host>(
    backend: &B,
    host: &H,
    inbox: &Inbox,
    to: &To<'_>,
    text: &str,
    images: &[String],
) -> Result<TerminalInfo, Refusal> {
    let to = &To {
        project: to.project.filter(|_| to.thread.is_none()),
        ..*to
    };
    let (workspace, thread) = (to.workspace, to.thread);
    let (Some(bots), Some(threads)) = (host.workspace_bots(), host.threads()) else {
        return Err(bad("this host has no Workspace Bot"));
    };
    if !host.workspaces().await.iter().any(|w| w == workspace) {
        return Err(bad(format!("no Workspace named {workspace:?}")));
    }
    // The paths are known before the Bot has a place: the names stay.
    let text = with_images(&message_images::checked(text, images)?, images);
    if let Some(id) = thread {
        in_workspace(threads, id, workspace)?;
    }
    if to.project.is_some() {
        projects::of_new_thread(host, workspace, to.project, &[]).await?;
    }
    let _one = bots.delivery.lock().await;
    let live = backend
        .list()
        .await
        .map_err(|e| (code_of(&e), e.to_string()))?;
    let busy = live
        .iter()
        .any(|t| t.live && is_bot_of(t, workspace) && !turn_ended(t));
    if !busy {
        locked(&bots.woken).remove(workspace);
    }
    let before = bots.turns(workspace);
    // Before it is sent: a quick Bot may act before the send returns.
    bots.said(to, &text, busy);
    let place = Place::new(to.project, thread);
    let runs = bots.has_agent(&live, workspace);
    let talk = bots.change_talks(workspace, |talks| {
        if !runs {
            talks.gone();
        }
        talks.said(place, busy, Instant::now())
    });
    let brings = Brings {
        told: turn_notes(&live, threads, to, &listed(host, workspace).await),
        images,
    };
    match deliver(backend, host, inbox, workspace, &text, &brings).await {
        Ok(agent) => {
            if !images.is_empty() {
                host.forget_images(images).await;
            }
            if let Some(id) = thread {
                kept(id, threads.note(id, "message", &text));
                kept(id, threads.user_spoke(id));
            }
            tracing::info!(workspace, terminal = %agent.id, bytes = text.len(), "message sent");
            Ok(agent)
        }
        Err(e) => {
            bots.put_back(workspace, before);
            bots.change_talks(workspace, |talks| talks.not_sent(talk));
            Err(e)
        }
    }
}

/// `workspace-read`: the user saw the answer to what they wrote there.
pub(crate) fn read<H: Host>(host: &H, to: &To<'_>) {
    if let Some(bots) = host.workspace_bots() {
        let place = Place::new(to.project, to.thread);
        bots.change_talks(to.workspace, |talks| talks.read(&place));
    }
}

/// Tells the Bot that a plan needs it. False while the Bot works, or waits
/// at a menu.
pub(crate) async fn wake<B: SessionBackend, H: Host>(
    backend: &B,
    host: &H,
    inbox: &Inbox,
    workspace: &str,
) -> Result<bool, Refusal> {
    let (Some(bots), Some(threads)) = (host.workspace_bots(), host.threads()) else {
        return Ok(false);
    };
    let _one = bots.delivery.lock().await;
    let live = backend
        .list()
        .await
        .map_err(|e| (code_of(&e), e.to_string()))?;
    let works = |t: &TerminalInfo| t.live && is_bot_of(t, workspace) && !turn_ended(t);
    if live.iter().any(works) {
        return Ok(false);
    }
    let nothing = To {
        workspace,
        thread: None,
        project: None,
    };
    let brings = Brings {
        told: turn_notes(&live, threads, &nothing, &listed(host, workspace).await),
        images: &[],
    };
    locked(&bots.woken).insert(workspace.to_owned());
    if let Err(e) = deliver(backend, host, inbox, workspace, WAKE, &brings).await {
        locked(&bots.woken).remove(workspace);
        return Err(e);
    }
    Ok(true)
}

/// Starts a step of an approved plan.
pub(crate) async fn start_step<B: SessionBackend, H: Host>(
    backend: &B,
    host: &H,
    inbox: &Inbox,
    workspace: &str,
    thread: &str,
    step: &PlanStep,
) -> Result<TerminalId, Refusal> {
    let Some(threads) = host.threads() else {
        return Err(bad("this host keeps no Threads"));
    };
    check_running(backend, threads, workspace).await?;
    check_place(host, workspace, &step.place).await?;
    let images = bots_images(backend, host, workspace, &step.images).await?;
    let goal = with_images(&step.goal, FromBot::names(images.as_ref()));
    let spec = TaskSpec {
        agent: step.agent.clone(),
        ..spec(workspace, &step.title, &goal, vec![step.place.clone()])
    };
    let spec = projects::placed(host, spec, Some(thread)).await?;
    let by = By {
        thread: Some(thread),
        by_bot: true,
        step: Some(&step.id),
        images,
    };
    let (agent, _) = start_new(backend, host, inbox, &spec, &by).await?;
    Ok(agent.id)
}

/// What the Bot's folder gets before the text goes.
struct Brings<'a> {
    told: Value,
    images: &'a [String],
}

impl Brings<'_> {
    async fn put<H: Host>(&self, host: &H, dir: &Path) -> Result<(), Refusal> {
        let refused = |e: tasks::TaskError| (task_code(&e), e.to_string());
        if !self.images.is_empty() {
            host.place_images(dir, self.images).await.map_err(refused)?;
        }
        host.workspace_turn(dir, &self.told).await.map_err(refused)
    }
}

async fn deliver<B: SessionBackend, H: Host>(
    backend: &B,
    host: &H,
    inbox: &Inbox,
    workspace: &str,
    text: &str,
    brings: &Brings<'_>,
) -> Result<TerminalInfo, Refusal> {
    let put = async |t: &TerminalInfo| match t.labels.get(DIR) {
        Some(dir) => brings.put(host, Path::new(dir)).await,
        None => Ok(()),
    };
    let own = |t: &TerminalInfo| is_bot_of(t, workspace);
    let all = backend
        .list()
        .await
        .map_err(|e| (code_of(&e), e.to_string()))?;
    if let Some(agent) = all.iter().find(|t| t.live && own(t)) {
        put(agent).await?;
        task_actions::send_reply(backend, agent, text).await?;
        return Ok(agent.clone());
    }
    let paused = host.paused().await;
    if let Some(p) = paused.iter().map(paused::info_of).find(|t| own(t)) {
        put(&p).await?;
        let id = p.id.as_str();
        let (agent, _) = paused::resume(backend, host, inbox, id, Some(text)).await?;
        return Ok(agent);
    }
    if let Some(agent) = all.iter().find(|t| own(t)) {
        put(agent).await?;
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
    brings.put(host, &prepared.dir).await?;
    let (agent, _) = tasks::start(backend, host, prepared)
        .await
        .map_err(|e| (start_code(&e), e.to_string()))?;
    Ok(agent)
}

/// The images an action names, checked. Only files of this Workspace's Bot.
async fn bots_images<B: SessionBackend, H: Host>(
    backend: &B,
    host: &H,
    workspace: &str,
    paths: &[String],
) -> Result<Option<FromBot>, Refusal> {
    FromBot::new(backend, host, |t| is_bot_of(t, workspace), paths).await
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
        agent: None,
        project: None,
        background: None,
    }
}

/// What the Bot reads before it answers: the Workspace's open Threads with
/// their open Tasks, and the Thread the user picked.
fn turn_notes(
    live: &[TerminalInfo],
    threads: &Threads,
    to: &To<'_>,
    listed: &Option<Workspace>,
) -> Value {
    let (workspace, picked) = (to.workspace, to.thread);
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
                    let agent = live
                        .iter()
                        .find(|l| l.id.as_str() == t.terminal)
                        .and_then(|l| l.labels.get(AGENT));
                    json!({"task": t.terminal, "title": t.title, "state": state, "agent": agent})
                })
                .collect();
            let mut told = json!({
                "thread": t.id, "project": t.project, "agent": t.agent, "title": t.title, "goal": goal,
                "tasks": tasks,
            });
            if let Some(plan) = &t.plan {
                told["plan"] = plan_notes(live, plan);
            }
            told
        })
        .collect();
    json!({
        "workspace": workspace, "picked_thread": picked, "picked_project": to.project,
        "agents": listed.as_ref().map(|w| &w.agents), "agent_rule": AGENT_RULE,
        "threads": open,
    })
}

/// The Workspace as the clients see it; none when the host cannot list it.
async fn listed<H: Host>(host: &H, workspace: &str) -> Option<Workspace> {
    let all = host.workspace_list().await.ok()?;
    all.into_iter().find(|w| w.name == workspace)
}

/// The plan as the Bot needs it. `work` is where a step's changes are; the
/// host replaces it with a diff.
fn plan_notes(live: &[TerminalInfo], plan: &Plan) -> Value {
    let steps: Vec<Value> = plan
        .steps
        .iter()
        .map(|s| {
            let left = MAX_CHANGES.saturating_sub(s.changes);
            let mut told = json!({
                "step": s.id, "title": s.title, "state": s.state, "after": s.after,
                "task": s.terminal, "agent": s.agent, "changes_left": left,
            });
            if matches!(
                s.state,
                StepState::Review | StepState::Failed | StepState::User
            ) {
                told["goal"] = json!(s.goal);
                told["report"] = json!(s.report.as_ref().map(|r| &r.note));
                let dir = live
                    .iter()
                    .find(|t| Some(t.id.as_str()) == s.terminal.as_deref())
                    .and_then(|t| t.labels.get(DIR));
                if let (Some(dir), PlaceSpec::Branch { base, .. }) = (dir, &s.place) {
                    told["work"] = json!({"dir": dir, "base": base});
                }
            }
            if let Some(reply) = &s.reply {
                told["user_replied"] = json!(reply);
            }
            told
        })
        .collect();
    json!({"state": plan.state, "why": plan.why, "steps": steps})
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
    let woken = locked(&bots.woken).remove(workspace);
    // Whether what it does answers the user: then its own limits do not count.
    let asked = !turns.is_empty() && !woken;
    let mut answers = false;
    let mut results = Vec::new();
    let mut logged: Vec<String> = turns.iter().filter_map(|t| t.thread.clone()).collect();
    for action in actions {
        let (kind, title) = match &action {
            Action::StartTask { title, .. } => ("start-task", title.clone()),
            Action::Reply { task, .. } => ("reply", task_title(threads, task)),
            Action::Plan { title, .. } => ("plan", title.clone()),
            Action::Accept { thread, step, .. } => ("accept", step_title(threads, thread, step)),
            Action::Change { thread, step, .. } => ("change", step_title(threads, thread, step)),
            Action::Ask { thread, .. } => ("ask", thread_title(threads, thread)),
            Action::Report { thread, .. } => ("report", thread_title(threads, thread)),
        };
        let mut result = BotAction {
            at: now(),
            kind: kind.to_owned(),
            title,
            thread: None,
            project: None,
            terminal: None,
            error: None,
        };
        let ran = if turns.is_empty() && action.needs_message() {
            Err(bad(
                "the user sent no message since your last actions; wait for one",
            ))
        } else {
            run(
                backend, host, inbox, threads, workspace, &turns, asked, &action,
            )
            .await
        };
        match ran {
            Ok(Ran { thread, terminal }) => {
                answers |=
                    !woken || action.needs_message() || matches!(action, Action::Plan { .. });
                // The log says why the Task started or changed.
                if let (Some(id), Some(turn)) = (&thread, turns.first())
                    && !logged.contains(id)
                {
                    kept(id, threads.note(id, "message", &turn.text));
                    logged.push(id.clone());
                }
                tracing::info!(workspace, ?terminal, kind, "Workspace Bot action");
                result.thread = thread;
                result.terminal = terminal;
            }
            Err((_, why)) => {
                tracing::info!(workspace, kind, "Workspace Bot action refused");
                result.error = Some(why);
                let turn = turns.first();
                result.thread = named_thread(threads, workspace, &action)
                    .or_else(|| turn.and_then(|t| t.thread.clone()));
                if result.thread.is_none() {
                    result.project = turn.and_then(|t| t.project.clone());
                }
            }
        }
        bots.acted(workspace, result.clone());
        results.push(result);
    }
    if answers {
        bots.answered(workspace);
    }
    results
}

/// The Thread of the Workspace the action is about, by its own words.
fn named_thread(threads: &Threads, workspace: &str, action: &Action) -> Option<String> {
    let named = match action {
        Action::StartTask { thread, .. } | Action::Plan { thread, .. } => thread.clone(),
        Action::Reply { task, .. } => threads.of(task),
        Action::Accept { thread, .. }
        | Action::Change { thread, .. }
        | Action::Ask { thread, .. }
        | Action::Report { thread, .. } => Some(thread.clone()),
    };
    named.filter(|id| in_workspace(threads, id, workspace).is_ok())
}

#[allow(clippy::too_many_arguments)]
async fn run<B: SessionBackend, H: Host>(
    backend: &B,
    host: &H,
    inbox: &Inbox,
    threads: &Threads,
    workspace: &str,
    turns: &[Turn],
    asked: bool,
    action: &Action,
) -> Result<Ran, Refusal> {
    let task = |id: &TerminalId| Ran {
        thread: threads.of(id.as_str()),
        terminal: Some(id.as_str().to_owned()),
    };
    // A plan's own rules say no without breaking anything.
    let not_now = |why: String| (ErrorCode::Conflict, why);
    let picked = |thread: Option<&str>| {
        let open = |t: &Turn| t.thread.is_none() || t.thread.as_deref() == thread;
        match turns.first().and_then(|t| t.thread.as_ref()) {
            Some(p) if !turns.iter().any(open) => {
                Err(bad(format!("the user picked Thread {p}; use it")))
            }
            _ => Ok(()),
        }
    };
    // A new Thread goes into the Project the user wrote in (ADR 0128).
    let wrote_in = |thread: Option<&str>, named: Option<&String>| {
        let turn = turns.first().and_then(|t| t.project.as_ref());
        let fits = |t: &Turn| t.project.is_none() || t.project.as_ref() == named;
        match (thread, turn, named) {
            (None, Some(p), None) => Ok(Some(p.clone())),
            (None, Some(p), Some(_)) if !turns.iter().any(fits) => Err(bad(format!(
                "the user wrote in Project {p:?}; a new Thread goes there"
            ))),
            _ => Ok(named.cloned()),
        }
    };
    match action {
        Action::StartTask {
            title,
            goal,
            place,
            thread,
            project,
            images,
            agent,
        } => {
            tasks::known_agent(agent.as_deref()).map_err(bad)?;
            picked(thread.as_deref())?;
            let project = wrote_in(thread.as_deref(), project.as_ref())?;
            if let Some(id) = thread {
                in_workspace(threads, id, workspace)?;
            }
            let title = checked_title(title)?;
            let images = bots_images(backend, host, workspace, images).await?;
            let goal = with_images(
                &task_actions::checked_comment(goal)?,
                FromBot::names(images.as_ref()),
            );
            check_place(host, workspace, place).await?;
            check_running(backend, threads, workspace).await?;
            let spec = TaskSpec {
                project,
                agent: agent.clone(),
                ..spec(workspace, title, &goal, vec![place.clone()])
            };
            let spec = projects::placed(host, spec, thread.as_deref()).await?;
            let by = By {
                thread: thread.as_deref(),
                by_bot: true,
                step: None,
                images,
            };
            let (agent, _) = start_new(backend, host, inbox, &spec, &by).await?;
            Ok(task(&agent.id))
        }
        Action::Reply {
            task: to,
            text,
            images,
        } => {
            let known = threads.list().into_iter().find(|t| {
                t.workspace.as_deref() == Some(workspace)
                    && t.tasks.iter().any(|t| t.terminal == *to && !t.closed)
            });
            let Some(thread) = known else {
                let message = format!("no open Task {to} in this Workspace");
                return Err((ErrorCode::NotFound, message));
            };
            picked(Some(&thread.id))?;
            let mut text = task_actions::checked_comment(text)?;
            if let Some(images) = bots_images(backend, host, workspace, images).await? {
                let place = uploads::task_dir(backend, host, to).await?;
                images.copy_to(host, &place).await?;
                text = with_images(&text, FromBot::names(Some(&images)));
            }
            let now_on =
                task_actions::reply_to(backend, host, inbox, to, &text, "bot-reply").await?;
            task_actions::review_answered(inbox, &now_on)?;
            Ok(task(&now_on))
        }
        Action::Plan {
            title,
            summary,
            thread,
            project,
            agent,
            steps,
        } => {
            picked(thread.as_deref())?;
            let project = wrote_in(thread.as_deref(), project.as_ref())?;
            if let Some(id) = thread {
                in_workspace(threads, id, workspace)?;
            }
            let title = checked_title(title)?;
            let summary = match summary {
                Some(s) => Some(task_actions::checked_comment(s)?),
                None => None,
            };
            let of_thread = thread
                .as_deref()
                .and_then(|id| threads.get(id)?.thread.agent);
            let ws = listed(host, workspace).await;
            let mut checked = Vec::new();
            for s in steps {
                let step_agent = s.agent.as_ref().or(agent.as_ref());
                let about = |(code, why): Refusal| (code, format!("step {}: {why}", s.id));
                check_place(host, workspace, &s.place)
                    .await
                    .map_err(about)?;
                check_agent(ws.as_ref(), step_agent.or(of_thread.as_ref())).map_err(about)?;
                bots_images(backend, host, workspace, &s.images)
                    .await
                    .map_err(about)?;
                checked.push(NewStep {
                    title: checked_title(&s.title).map_err(about)?.to_owned(),
                    goal: task_actions::checked_comment(&s.goal).map_err(about)?,
                    agent: step_agent.cloned(),
                    ..s.clone()
                });
            }
            let first = checked.first().map(|s| s.place.clone());
            let places: Vec<PlaceSpec> = first.into_iter().collect();
            let project =
                projects::of_new_thread(host, workspace, project.as_deref(), &places).await?;
            let new = NewThread {
                workspace,
                project: project.as_deref(),
                agent: agent.as_deref(),
                title,
            };
            let id = threads
                .propose(thread.as_deref(), &new, summary, checked)
                .map_err(bad)?;
            Ok(Ran {
                thread: Some(id),
                terminal: None,
            })
        }
        Action::Accept { thread, step, text } | Action::Change { thread, step, text } => {
            in_workspace(threads, thread, workspace)?;
            let text = task_actions::checked_comment(text)?;
            let verdict = match action {
                Action::Accept { .. } => Verdict::Accept,
                _ => Verdict::Change,
            };
            let s = threads
                .judge(thread, step, &verdict, &text, asked)
                .map_err(not_now)?;
            let mut terminal = s.terminal.clone();
            match (&verdict, &terminal) {
                (Verdict::Accept, Some(id)) => {
                    task_actions::review_answered(inbox, &TerminalId::new(id))?
                }
                (Verdict::Change, Some(_)) if s.state == StepState::User && !asked => {
                    plan_runner::step_to_user(threads, inbox, &s, Some(&text));
                }
                (Verdict::Change, Some(id)) => {
                    let now_on =
                        task_actions::reply_to(backend, host, inbox, id, &text, "bot-reply")
                            .await?;
                    task_actions::review_answered(inbox, &now_on)?;
                    terminal = Some(now_on.as_str().to_owned());
                }
                (_, None) => {}
            }
            Ok(Ran {
                thread: Some(thread.clone()),
                terminal,
            })
        }
        Action::Ask { thread, text } | Action::Report { thread, text } => {
            in_workspace(threads, thread, workspace)?;
            let text = task_actions::checked_comment(text)?;
            match action {
                Action::Ask { .. } => threads.ask_user(thread, &text),
                _ => threads.report_plan(thread, &text),
            }
            .map_err(not_now)?;
            Ok(Ran {
                thread: Some(thread.clone()),
                terminal: None,
            })
        }
    }
}

fn checked_title(title: &str) -> Result<&str, Refusal> {
    let title = title.trim();
    if title.is_empty() || title.chars().count() > MAX_TITLE {
        return Err(bad(format!("title is 1 to {MAX_TITLE} characters")));
    }
    Ok(title)
}

/// A plan is refused before the user approves a step that could not start.
/// `start-task` needs no such check: the host refuses it before any place.
fn check_agent(ws: Option<&Workspace>, agent: Option<&String>) -> Result<(), Refusal> {
    tasks::known_agent(agent.map(String::as_str)).map_err(bad)?;
    let known = ws.into_iter().flat_map(|w| &w.agents);
    let why = known
        .filter(|a| Some(&a.agent) == agent)
        .find_map(|a| a.why.clone());
    why.map_or(Ok(()), |why| Err(bad(why)))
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

/// Where a started Task belongs.
#[derive(Default)]
pub(crate) struct By<'a> {
    /// None makes a new Thread.
    pub thread: Option<&'a str>,
    pub by_bot: bool,
    pub step: Option<&'a str>,
    /// What the Bot gives the Task's agent to look at.
    pub images: Option<FromBot>,
}

/// Makes the places, starts the agent and puts the Task into its Thread.
pub(crate) async fn start_new<B: SessionBackend, H: Host>(
    backend: &B,
    host: &H,
    inbox: &Inbox,
    spec: &TaskSpec,
    by: &By<'_>,
) -> Result<(TerminalInfo, bool), Refusal> {
    // `thread-done` waits for this start, and this start for `thread-done`.
    let _held = match (host.threads(), by.thread) {
        (Some(threads), Some(thread)) => {
            let held = threads.hold(thread).await;
            if by.step.is_some_and(|s| !threads.step_waits(thread, s)) {
                let message = "the plan ended before this step started";
                return Err((ErrorCode::Conflict, message.into()));
            }
            Some(held)
        }
        _ => None,
    };
    let prepared = host
        .prepare(spec)
        .await
        .map_err(|e| (task_code(&e), e.to_string()))?;
    if let Some(images) = &by.images {
        images.copy_to(host, &prepared.dir).await?;
    }
    let (agent, existing) = tasks::start(backend, host, prepared)
        .await
        .map_err(|e| (start_code(&e), e.to_string()))?;
    tracing::info!(terminal = %agent.id, existing, "task agent");
    // A paused Task in this place keeps its Thread.
    paused::end_pauses(host, inbox, &agent).await;
    join(host, spec, &agent, by);
    Ok((agent, existing))
}

/// The started Task joins its Thread. A talk with a Bot has none.
pub(crate) fn join<H: Host>(host: &H, spec: &TaskSpec, terminal: &TerminalInfo, by: &By<'_>) {
    let Some(threads) = host.threads().filter(|_| spec.bot.is_none()) else {
        return;
    };
    let started = Started {
        terminal,
        thread: by.thread,
        title: &spec.title,
        goal: spec.goal.as_deref(),
        by_bot: by.by_bot,
        step: by.step,
        project: spec.project.as_deref(),
        agent: spec.agent.as_deref(),
        opened: Some(false),
    };
    kept(terminal.id.as_str(), threads.started(&started));
}

fn thread_title(threads: &Threads, id: &str) -> String {
    threads
        .get(id)
        .map_or_else(|| id.to_owned(), |r| r.thread.title)
}

fn step_title(threads: &Threads, thread: &str, step: &str) -> String {
    threads
        .get(thread)
        .and_then(|r| r.thread.plan)
        .and_then(|p| p.steps.into_iter().find(|s| s.id == step))
        .map_or_else(|| step.to_owned(), |s| s.title)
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
