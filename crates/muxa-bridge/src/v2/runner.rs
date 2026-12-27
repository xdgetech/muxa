//! Routine runs on the session backend (plan F1, ADR 0026, 0067): each run's
//! agent is a terminal labelled `muxa.kind = routine`, started in the run's
//! folder with its prompt as an argument. When the agent reports `done`
//! (OSC 7501), the output check runs; a pass publishes and ends the terminal,
//! a failure types the fixed prompt, up to [`MAX_ATTEMPTS`]. The schedule,
//! the Routine's state file and the publish are the v1 engine's.

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::sync::Arc;

use jiff::civil::DateTime;
use muxa_backend::{
    Change, ChangeStream, Labels, Launch, SessionBackend, Size, TerminalId, TerminalInfo,
};
use muxa_protocol::RoutineFailure;

use super::git as brief;
use super::{bot_run, mcp};
use crate::library::deliver::Delivery;
use crate::loops::CheckEnd;
use crate::records::routines::Routine;
use crate::records::subscriptions;
use crate::records::workers::{LaunchCommand, WorkerAgent, WorkerChoice};
use crate::records::{Workspaces, is_valid_id, now};
use crate::routines::check::{self, RunAt};
use crate::routines::record::{MAX_ATTEMPTS, fail_prompt};
use crate::routines::runs::{self, StartError, When};
use crate::routines::store::{RoutineState, RoutineStore, StateError};
use crate::thresholds::Snapshot;

pub const KIND: &str = "routine";
const RUN: &str = "muxa.run";
const ROUTINE: &str = "muxa.routine";
const OCCURRENCE: &str = "muxa.occurrence";
const BOT: &str = "muxa.bot";
use muxa_server::tasks::{AGENT, FALLBACK, SUBSCRIPTION};
pub(crate) const START_PROMPT: &str = "Read .muxa/TASK.md and start.";
/// A run that has not published by then fails and its agent ends.
const RUN_LIMIT: u64 = 2 * 60 * 60;
/// The size a run's terminal starts at; nobody views it unless asked.
const SIZE: Size = Size {
    cols: 120,
    rows: 40,
};

/// More for one run than its Routine says: a review it was started for
/// (ADR 0084), or its team's results (ADR 0085).
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct RunExtra {
    /// Markdown added to `.muxa/TASK.md`.
    pub text: String,
    /// Folders the agent may read, never edit.
    pub read_dirs: Vec<PathBuf>,
    /// A team lead's step in this occurrence, from 1.
    pub step: u32,
}

/// `.muxa/team-step` in a run's folder: the lead's step (ADR 0085).
pub const STEP_FILE: &str = "team-step";

pub struct Runner {
    config: Arc<crate::config::Config>,
    /// `--task-command`: the agent when the Workspace names none.
    fallback: String,
}

/// What a run needs to start, made before the agent runs.
struct Ready {
    routine: Routine,
    occurrence: String,
    run: String,
    dir: PathBuf,
    argv: Vec<String>,
    env: BTreeMap<String, String>,
    /// The names of the connections and MCP servers the agent gets.
    connections: Vec<String>,
    mcp: Vec<String>,
    /// The subscription the agent runs on (ADR 0103).
    subscription: Option<String>,
    /// `claude-code` or `codex`; None for another agent.
    agent: Option<&'static str>,
    /// Claude was full until then, so the run started on Codex (ADR 0114 §5).
    fallback: Option<u64>,
}

impl Runner {
    pub fn new(config: Arc<crate::config::Config>, fallback: String) -> Self {
        Runner { config, fallback }
    }

    pub(crate) fn config(&self) -> Arc<crate::config::Config> {
        Arc::clone(&self.config)
    }

    pub(crate) fn fallback(&self) -> String {
        self.fallback.clone()
    }

    /// Starts one run: claims it, makes its folder and runs its agent.
    pub async fn start<B: SessionBackend>(
        &self,
        backend: &B,
        workspace: &str,
        name: &str,
        when: When,
    ) -> Result<RoutineState, StartError> {
        self.start_with(backend, workspace, name, when, None).await
    }

    /// [`Runner::start`] with more for this run.
    pub async fn start_with<B: SessionBackend>(
        &self,
        backend: &B,
        workspace: &str,
        name: &str,
        when: When,
        extra: Option<RunExtra>,
    ) -> Result<RoutineState, StartError> {
        let (config, fallback) = (Arc::clone(&self.config), self.fallback.clone());
        let (ws, nm) = (workspace.to_owned(), name.to_owned());
        let ready =
            tokio::task::spawn_blocking(move || ready(&config, &ws, &nm, when, &fallback, extra))
                .await
                .map_err(|_| StartError::Failed("the routine start stopped".into()))??;
        let launch = Launch {
            argv: ready.argv.clone(),
            cwd: Some(ready.dir.clone()),
            name: Some(format!("{} {}", ready.routine.name, ready.occurrence)),
            labels: labels(&ready),
            env: ready.env.clone(),
        };
        let started = backend.run(&launch).await;
        let error = started.as_ref().err().map(ToString::to_string);
        let config = Arc::clone(&self.config);
        let run = started.is_ok().then(|| ready.run.clone());
        let state = tokio::task::spawn_blocking(move || {
            if run.is_some() {
                crate::usage::note(
                    config.state_dir.as_deref(),
                    &ready.routine.workspace,
                    &ready.connections,
                    &ready.mcp,
                );
            }
            runs::finish_start(&config, &ready.routine, &ready.occurrence, run, error)
        })
        .await
        .map_err(|_| StartError::Failed("the routine start stopped".into()))??;
        Ok(state)
    }

    /// The agent ended a turn: check the output, and publish, prompt or fail.
    pub async fn turn_ended<B: SessionBackend>(&self, backend: &B, t: &TerminalInfo) {
        let Some(run) = run_of(t) else { return };
        if !self.is_open(&run).await {
            return;
        }
        let attempt = attempts(&run.dir) + 1;
        let (config, at) = (Arc::clone(&self.config), run.clone());
        let end = tokio::task::spawn_blocking(move || {
            let before = last_published(&config, &at);
            let end = check::run_at(&config, &at, attempt);
            if matches!(end, CheckEnd::Exited { code: 0, .. }) {
                if let Some(old) = before.filter(|old| *old != at.id) {
                    remove_run_dir(&config, &at, &old);
                }
            }
            end
        })
        .await
        .unwrap_or(CheckEnd::Exited {
            code: 1,
            seconds: 0,
        });
        let passed = matches!(end, CheckEnd::Exited { code: 0, .. });
        if passed {
            end_terminal(backend, &t.id).await;
            super::team::after_lead(self, backend, &run).await;
        } else if attempt >= MAX_ATTEMPTS {
            let why = format!("The output check failed {attempt} times.");
            self.fail(&run, &why).await;
            end_terminal(backend, &t.id).await;
        } else if let Err(e) = type_line(backend, &t.id, &fail_prompt(attempt)).await {
            self.fail(&run, &format!("The fix prompt was not typed: {e}"))
                .await;
            end_terminal(backend, &t.id).await;
        }
    }

    /// The agent ended: a run that did not publish fails.
    pub async fn agent_ended(&self, t: &TerminalInfo) {
        if let Some(run) = run_of(t) {
            if self.is_open(&run).await {
                self.fail(&run, "The agent ended without a publish.").await;
            }
        }
    }

    /// The daemon's tick: starts due runs, and fails open runs whose agent
    /// is gone or that ran past [`RUN_LIMIT`].
    pub async fn tick<B: SessionBackend>(&self, backend: &B) {
        let all: Vec<TerminalInfo> = match backend.list().await {
            Ok(list) => list.into_iter().filter(|t| t.live).collect(),
            Err(e) => {
                tracing::info!(error = %e, "cannot list run terminals");
                return;
            }
        };
        super::team::tick(self, backend, &all).await;
        let live: Vec<TerminalInfo> = all
            .into_iter()
            .filter(|t| t.labels.get("muxa.kind").map(String::as_str) == Some(KIND))
            .collect();
        let config = Arc::clone(&self.config);
        let at = now();
        let running: Vec<String> = live
            .iter()
            .filter_map(|t| t.labels.get(RUN).cloned())
            .collect();
        let (due, overdue) = tokio::task::spawn_blocking(move || {
            let mut overdue = Vec::new();
            let due = runs::scan_with(&config, at, |store, _, routine, state| {
                if let Some(id) = close_if_gone(store, routine, state, &running, at) {
                    overdue.push(id);
                }
            });
            (due, overdue)
        })
        .await
        .unwrap_or_default();
        for id in overdue {
            if let Some(t) = live.iter().find(|t| t.labels.get(RUN) == Some(&id)) {
                end_terminal(backend, &t.id).await;
            }
        }
        for (workspace, name, slot) in due {
            self.start_scheduled(backend, &workspace, &name, slot).await;
        }
    }

    async fn start_scheduled<B: SessionBackend>(
        &self,
        backend: &B,
        ws: &str,
        name: &str,
        slot: DateTime,
    ) {
        match self.start(backend, ws, name, When::Scheduled(slot)).await {
            Ok(_) | Err(StartError::Handled | StartError::Busy(_)) => {}
            Err(StartError::Waiting(until)) => {
                tracing::debug!(routine = %name, until, "scheduled run waits for a limit reset")
            }
            Err(e) => tracing::info!(routine = %name, error = %e, "scheduled run not started"),
        }
    }

    /// Follows the run terminals until the subscription ends.
    pub async fn watch<B: SessionBackend>(&self, backend: &B) -> Result<(), String> {
        let filter = Labels::from([("muxa.kind".to_owned(), KIND.to_owned())]);
        let (initial, mut changes) = backend
            .subscribe(&filter)
            .await
            .map_err(|e| e.to_string())?;
        let mut known: BTreeMap<TerminalId, TerminalInfo> =
            initial.into_iter().map(|t| (t.id.clone(), t)).collect();
        while let Some(change) = changes.next().await {
            match change.map_err(|e| e.to_string())? {
                Change::Created(t) => {
                    known.insert(t.id.clone(), t);
                }
                Change::Status { id, status } => {
                    let Some(t) = known.get_mut(&id) else {
                        continue;
                    };
                    let done = status.as_ref().is_some_and(|s| s.state == "done");
                    t.status = status;
                    if done {
                        let t = t.clone();
                        self.turn_ended(backend, &t).await;
                    }
                }
                Change::Ended { id, .. } => {
                    if let Some(t) = known.get(&id) {
                        self.agent_ended(t).await;
                    }
                }
                Change::Removed { id } => {
                    known.remove(&id);
                }
                _ => {}
            }
        }
        Ok(())
    }

    async fn is_open(&self, run: &RunAt) -> bool {
        let (config, run) = (Arc::clone(&self.config), run.clone());
        tokio::task::spawn_blocking(move || {
            let store = RoutineStore::open(&runs::dir(&config).ok()?).ok()?;
            let state = store.get(&run.workspace, &run.name).ok()?;
            state.running?.task.filter(|t| *t == run.id)
        })
        .await
        .ok()
        .flatten()
        .is_some()
    }

    async fn fail(&self, run: &RunAt, why: &str) {
        let (config, run, why) = (Arc::clone(&self.config), run.clone(), why.to_owned());
        let saved = tokio::task::spawn_blocking(move || {
            let store = RoutineStore::open(&runs::dir(&config).map_err(|e| e.to_string())?)
                .map_err(|e| e.to_string())?;
            store
                .update::<_, StateError>(&run.workspace, &run.name, |s| {
                    close(s, &run.occurrence, &run.id, &why, now());
                    Ok(())
                })
                .map_err(|e| e.to_string())?;
            tracing::info!(routine = %run.name, run = %run.id, "routine run failed");
            Ok::<_, String>(())
        })
        .await;
        if let Ok(Err(e)) | Err(e) = saved.map_err(|e| e.to_string()) {
            tracing::warn!(error = %e, "cannot keep a routine failure");
        }
    }
}

/// Blocking. The run id of the Routine's last publish.
fn last_published(config: &crate::config::Config, run: &RunAt) -> Option<String> {
    let store = RoutineStore::open(&runs::dir(config).ok()?).ok()?;
    let state = store.get(&run.workspace, &run.name).ok()?;
    state.last_success.map(|s| s.task)
}

/// Blocking. A publish replaces the previous one, whose folder goes; a failed
/// run's folder stays to be read (ADR 0037 §2).
fn remove_run_dir(config: &crate::config::Config, run: &RunAt, old: &str) {
    let Ok(workspaces) = runs::load(config) else {
        return;
    };
    let Some(dir) = workspaces
        .get(&run.workspace)
        .and_then(|w| w.routine_dir(&run.name, old).ok())
        .filter(|d| d.is_dir())
    else {
        return;
    };
    match std::fs::remove_dir_all(&dir) {
        Ok(()) => {
            tracing::info!(dir = %dir.display(), "removed the previous published run's folder")
        }
        Err(e) => {
            tracing::warn!(dir = %dir.display(), error = %e, "cannot remove a published run's folder")
        }
    }
}

/// Blocking. Claims the run, makes its folder and works out the agent.
fn ready(
    config: &crate::config::Config,
    workspace: &str,
    name: &str,
    when: When,
    fallback: &str,
    extra: Option<RunExtra>,
) -> Result<Ready, StartError> {
    let workspaces = runs::load(config)?;
    let routine = workspaces.routine(workspace, name).cloned().ok_or_else(|| {
        StartError::Bad(format!(
            "no routine {name:?} in workspace {workspace:?}; list-routines shows the host's Routines"
        ))
    })?;
    if !routine.enabled {
        return Err(StartError::Bad(format!(
            "routine {name:?} is not enabled; set enabled = true in its routines.toml"
        )));
    }
    let occurrence = runs::occurrence(&routine, when);
    let store = RoutineStore::open(&runs::dir(config)?)?;
    let fail = |e: StartError| runs::fail_claimless(&store, &routine, &occurrence, when, e);
    let instructions = routine
        .read_instructions()
        .map_err(|e| fail(StartError::Failed(e.to_string())))?;
    let bot = match routine.bot.as_deref() {
        None => None,
        Some(b) => {
            let found = workspaces.bot(&routine.workspace, b).ok_or_else(|| {
                fail(StartError::Failed(format!(
                    "the Routine's bot {b:?} is gone"
                )))
            })?;
            let team: Vec<_> = found
                .members
                .iter()
                .filter_map(|m| workspaces.bot(&routine.workspace, m))
                .collect();
            let ws = workspaces.get(&routine.workspace).ok_or_else(|| {
                fail(StartError::Failed("the Routine's Workspace is gone".into()))
            })?;
            Some(bot_run::brief(found, &team, ws).map_err(|e| fail(StartError::Failed(e)))?)
        }
    };
    // Before the claim: a waiting occurrence stays due for a later tick.
    if unattended(when, extra.as_ref())
        && let Some(until) = run_wait(
            &workspaces,
            &routine,
            &limits_of(config, &workspaces),
            fallback,
        )
    {
        return Err(StartError::Waiting(until));
    }
    let goal = crate::routines::brief::goal(&routine, &instructions, bot.as_ref());
    runs::claim(&store, &routine, &occurrence, when)?;
    // After the claim: a failure ends the claimed run with its reason.
    made(
        config,
        &workspaces,
        routine.clone(),
        occurrence.clone(),
        &goal,
        fallback,
        extra.unwrap_or_default(),
    )
    .map_err(|why| {
        let _ = runs::finish_start(config, &routine, &occurrence, None, Some(why.clone()));
        StartError::Failed(why)
    })
}

fn made(
    config: &crate::config::Config,
    workspaces: &Workspaces,
    routine: Routine,
    occurrence: String,
    goal: &str,
    fallback: &str,
    extra: RunExtra,
) -> Result<Ready, String> {
    let ws = workspaces
        .get(&routine.workspace)
        .ok_or("the Routine's workspace is gone")?;
    let run = new_id().ok_or("cannot make a run id")?;
    let dir = ws
        .routine_dir(&routine.name, &run)
        .map_err(|e| e.to_string())?;
    std::fs::create_dir_all(&dir).map_err(|e| format!("cannot create {}: {e}", dir.display()))?;
    let choice = match routine.worker.as_deref() {
        None => WorkerChoice::WorkspaceDefault,
        Some(name) => WorkerChoice::Named(name),
    };
    let mut resolved = workspaces
        .resolve_worker(&routine.workspace, choice, None, fallback)
        .map_err(|e| e.to_string())?;
    let mut text = format!("# {} {occurrence}\n\n{goal}\n", routine.name);
    if let Some(instructions) = &resolved.instructions {
        text.push_str(&format!("\n## Your role\n\n{}\n", instructions.trim_end()));
    }
    if !extra.text.is_empty() {
        text.push_str(&format!("\n{}\n", extra.text.trim_end()));
    }
    brief::write_file(&dir, "TASK.md", &text)?;
    brief::write_file(&dir, STEP_FILE, &extra.step.max(1).to_string())?;
    crate::routines::prepare_at(config, &routine.workspace, &routine.name, &dir)?;
    let library = crate::library::deliver::prepare(config, Some(ws), None);
    let mut rules = bot_run::deny_rules(ws, &routine, &dir);
    rules.extend(extra.read_dirs.iter().map(|d| bot_run::deny(d)));
    // A Bot gets its Workspace’s Bot rules on either agent.
    let bot = routine
        .bot
        .as_deref()
        .and_then(|n| workspaces.bot(&routine.workspace, n));
    let own = std::mem::replace(&mut resolved.command, LaunchCommand::Shell(String::new()));
    let own = if bot.is_some() {
        bot_primary(ws, own)
    } else {
        own
    };
    let over = subscriptions::agent_of(&own).and_then(|primary| {
        run_fallback(workspaces, ws, bot, primary, &limits_of(config, workspaces))
    });
    let (command, login, until) = match over {
        Some(over) => (
            LaunchCommand::Shell(over.command),
            Some(over.login),
            Some(over.until),
        ),
        None => {
            let login = login_for(config, workspaces, ws, bot, &own);
            (own, login, None)
        }
    };
    let hook = hook_for(config, login.as_ref());
    let kind = subscriptions::agent_of(&command);
    let codex_home = codex_home_for(config, login.as_ref());
    let extras = Extras {
        hook: hook.as_ref(),
        library: library.as_ref(),
        codex_home: codex_home.as_deref(),
    };
    let agent = if let Some(name) = routine.bot.as_deref() {
        let commands = bot.map(|b| b.commands.clone()).unwrap_or_default();
        let (rules, allow) = bot_run::bot_rules(ws, &commands, rules, &dir, &extra.read_dirs);
        tracing::debug!(bot = name, "bot run prepared");
        bot_agent_in(
            ws,
            bot_run::dont_ask(command),
            &dir,
            &rules,
            &allow,
            &extra.read_dirs,
            extras,
        )?
    } else {
        agent_in(ws, command, &dir, &rules, &[], &extra.read_dirs, extras)?
    };
    crate::connections::merge(&mut resolved.environment.env, agent.env);
    // The loader refuses a login variable beside subscriptions (ADR 0103).
    resolved
        .environment
        .env
        .extend(login.as_ref().and_then(|l| l.env.clone()));
    let (connections, mcp) = crate::usage::given(ws);
    Ok(Ready {
        argv: agent.argv,
        env: resolved.environment.env.into_iter().collect(),
        connections,
        mcp,
        routine,
        occurrence,
        run,
        dir,
        subscription: login.map(|l| l.name),
        agent: kind.map(WorkerAgent::id),
        fallback: until,
    })
}

/// The status line that records `login`'s usage (ADR 0103 §6); None without
/// a login or a state dir.
pub(crate) fn hook_for(
    config: &crate::config::Config,
    login: Option<&subscriptions::Login>,
) -> Option<crate::status_line::Hook> {
    crate::status_line::Hook::current(config.state_dir.as_deref(), &login?.name)
}

/// Pure. A scheduled run, or a team lead's next step: nobody waits on it
/// now. A run the user starts, or a review run, starts anyway.
pub(crate) fn unattended(when: When, extra: Option<&RunExtra>) -> bool {
    matches!(when, When::Scheduled(_)) || extra.is_some_and(|e| e.step > 1)
}

/// Pure. When `routine` may start again, while every subscription of its
/// agent it may use is full (ADR 0103 §9), unless it can fall back.
pub(crate) fn run_wait(
    workspaces: &Workspaces,
    routine: &Routine,
    limits: &Snapshot,
    default_command: &str,
) -> Option<u64> {
    let ws = workspaces.get(&routine.workspace)?;
    let bot = routine
        .bot
        .as_deref()
        .and_then(|b| workspaces.bot(&routine.workspace, b));
    let command = match &routine.worker {
        Some(name) => LaunchCommand::Shell(workspaces.worker(name)?.agent.program().to_owned()),
        None => workspace_command(ws, default_command),
    };
    let command = if bot.is_some() {
        bot_primary(ws, command)
    } else {
        command
    };
    let kind = subscriptions::agent_of(&command)?;
    if run_fallback(workspaces, ws, bot, kind, limits).is_some() {
        return None;
    }
    subscriptions::wait_until(
        workspaces.subscriptions(),
        &names_for(workspaces, ws, bot),
        kind,
        limits,
    )
}

pub(crate) fn workspace_command(ws: &crate::records::Workspace, default: &str) -> LaunchCommand {
    LaunchCommand::Shell(
        ws.agent
            .as_ref()
            .and_then(|a| a.command.clone())
            .unwrap_or_else(|| default.to_owned()),
    )
}

pub(crate) fn bot_primary(ws: &crate::records::Workspace, command: LaunchCommand) -> LaunchCommand {
    if crate::launch::is_codex(&command) && crate::records::bot_codex::stays_on_claude(ws).is_none()
    {
        command
    } else {
        bot_run::as_bot(command)
    }
}

pub(crate) fn fallback_target(ws: &crate::records::Workspace) -> Option<WorkerAgent> {
    subscriptions::agent_of(&LaunchCommand::Shell(ws.fallback.clone()?))
}

pub(crate) struct Fallback {
    pub command: String,
    pub login: subscriptions::Login,
    pub until: u64,
}

/// A fallback selects its login with the same usage snapshot as its agent.
pub(crate) fn run_fallback(
    workspaces: &Workspaces,
    ws: &crate::records::Workspace,
    bot: Option<&crate::records::bots::Bot>,
    primary: WorkerAgent,
    limits: &Snapshot,
) -> Option<Fallback> {
    let target = fallback_target(ws)?;
    if target != primary.other()
        || (bot.is_some() && crate::records::bot_codex::stays_on_claude(ws).is_some())
    {
        return None;
    }
    let all = workspaces.subscriptions();
    let mut names = names_for(workspaces, ws, bot);
    let target_login = |name: &String| all.iter().any(|s| s.name == *name && s.agent == target);
    // A Bot can pin its primary login and inherit the other agent's logins.
    if !names.iter().any(target_login) {
        names.extend(
            names_for(workspaces, ws, None)
                .into_iter()
                .filter(target_login),
        );
    }
    let until = subscriptions::fallback_until(all, &names, primary, limits)?;
    let command = ws.fallback.clone()?;
    let login = subscriptions::login(
        all,
        &names,
        &LaunchCommand::Shell(command.clone()),
        None,
        limits,
    )?;
    Some(Fallback {
        command,
        login,
        until,
    })
}

/// Blocking. The due Routines in `listed` that wait for a limit reset, by
/// Workspace and name, with when they may start.
pub(crate) fn waits(
    config: &crate::config::Config,
    listed: &[muxa_protocol::RoutineInfo],
    default_command: &str,
) -> std::collections::HashMap<(String, String), u64> {
    let at = now();
    let due: Vec<_> = listed
        .iter()
        .filter(|r| r.enabled && r.running.is_none() && r.next_due.is_some_and(|d| d <= at))
        .collect();
    if due.is_empty() {
        return Default::default();
    }
    let Ok(workspaces) = runs::load(config) else {
        return Default::default();
    };
    let limits = limits_of(config, &workspaces);
    due.into_iter()
        .filter_map(|r| {
            let routine = workspaces.routine(&r.workspace, &r.name)?;
            let until = run_wait(&workspaces, routine, &limits, default_command)?;
            Some(((r.workspace.clone(), r.name.clone()), until))
        })
        .collect()
}

/// An agent's list: its Bot's when it has one, else the Workspace's, as
/// the Workspace's switching allows (ADR 0103 §4).
pub(crate) fn names_for(
    workspaces: &Workspaces,
    ws: &crate::records::Workspace,
    bot: Option<&crate::records::bots::Bot>,
) -> Vec<String> {
    let names = bot
        .map(|b| &b.subscriptions)
        .filter(|n| !n.is_empty())
        .unwrap_or(&ws.subscriptions);
    subscriptions::order(workspaces.subscriptions(), names, ws.switch_subscriptions)
}

/// The login a background agent of `ws` runs on, from [`names_for`].
pub(crate) fn login_for(
    config: &crate::config::Config,
    workspaces: &Workspaces,
    ws: &crate::records::Workspace,
    bot: Option<&crate::records::bots::Bot>,
    command: &LaunchCommand,
) -> Option<subscriptions::Login> {
    let names = names_for(workspaces, ws, bot);
    let limits = limits_of(config, workspaces);
    subscriptions::login(workspaces.subscriptions(), &names, command, None, &limits)
}

/// Blocking. The subscriptions' last reports, for picking a login now.
pub(crate) fn limits_of(config: &crate::config::Config, workspaces: &Workspaces) -> Snapshot {
    Snapshot::read(
        config.state_dir.as_deref(),
        workspaces.subscriptions(),
        crate::records::now(),
    )
}

/// How a background agent of `ws` starts in `dir`.
pub(crate) struct Agent {
    pub argv: Vec<String>,
    /// The Workspace's connections.
    pub env: Vec<(String, String)>,
}

/// Blocking. `command` in `dir` with the Workspace's MCP servers and
/// connections (ADR 0075), and for Claude Code the deny `rules` and the
/// folders it may read.
pub(crate) fn agent_in(
    ws: &crate::records::Workspace,
    command: LaunchCommand,
    dir: &Path,
    rules: &[String],
    allow: &[String],
    read_dirs: &[PathBuf],
    extras: Extras<'_>,
) -> Result<Agent, String> {
    let start = Start { bot: false, extras };
    agent_with(ws, command, dir, rules, allow, read_dirs, start)
}

/// As [`agent_in`] for a Bot (ADR 0087): its MCP config is the Workspace's
/// even when it lists no server, so nothing else loads unless the
/// Workspace lets claude.ai connectors in.
pub(crate) fn bot_agent_in(
    ws: &crate::records::Workspace,
    command: LaunchCommand,
    dir: &Path,
    rules: &[String],
    allow: &[String],
    read_dirs: &[PathBuf],
    extras: Extras<'_>,
) -> Result<Agent, String> {
    let start = Start { bot: true, extras };
    agent_with(ws, command, dir, rules, allow, read_dirs, start)
}

/// What a background agent gets beside its access: the status line that
/// records its login's usage (ADR 0103), and the Library (ADR 0112).
#[derive(Clone, Copy, Default)]
pub(crate) struct Extras<'a> {
    pub hook: Option<&'a crate::status_line::Hook>,
    pub library: Option<&'a Delivery>,
    /// The Codex login's folder, whose own MCP servers are turned off.
    pub codex_home: Option<&'a Path>,
}

/// The Codex login folder of a background agent on `login`.
pub(crate) fn codex_home_for(
    config: &crate::config::Config,
    login: Option<&subscriptions::Login>,
) -> Option<PathBuf> {
    login
        .map(|l| l.home.clone())
        .or_else(|| super::mcp_codex::codex_home(None, config.home.as_deref()))
}

/// How a background agent starts beyond its command and access: as a Bot
/// or not, and its [`Extras`].
struct Start<'a> {
    bot: bool,
    extras: Extras<'a>,
}

/// A Codex run that is not a Bot: it writes in its folder and asks before
/// anything else, unless the Workspace's command sets its own policy.
const CODEX_RUN_FLAGS: [&str; 4] = [
    "--sandbox",
    "workspace-write",
    "--ask-for-approval",
    "on-request",
];

/// Pure. Whether a Codex command already sets its sandbox or approvals.
fn sets_policy(command: &LaunchCommand) -> bool {
    let words: Vec<&str> = match command {
        LaunchCommand::Shell(line) => line.split_whitespace().collect(),
        LaunchCommand::Native { args, .. } => args.iter().map(String::as_str).collect(),
    };
    words.iter().any(|w| {
        matches!(
            *w,
            "-s" | "-a" | "--full-auto" | "--dangerously-bypass-approvals-and-sandbox"
        ) || w.starts_with("--sandbox")
            || w.starts_with("--ask-for-approval")
    })
}

/// Blocking. A Codex agent with the Workspace's MCP servers and, for a Bot,
/// its rules as a Codex policy (ADR 0114 §2, §3).
fn codex_with(
    ws: &crate::records::Workspace,
    command: LaunchCommand,
    dir: &Path,
    deny: &[String],
    allow: &[String],
    start: &Start<'_>,
) -> Result<LaunchCommand, String> {
    let memory = start.extras.library.and_then(|d| d.view.memory.as_deref());
    let policy = start
        .bot
        .then(|| crate::records::bot_codex::policy(allow, deny, dir, memory, true));
    let filters = policy.as_ref().map(|p| p.tools.clone()).unwrap_or_default();
    let command =
        super::mcp_codex::command(command, ws, start.extras.codex_home, &filters, start.bot)?;
    Ok(match policy {
        Some(p) => super::mcp_codex::with(command, &p.flags, &p.options),
        None if sets_policy(&command) => command,
        None => {
            let flags: Vec<String> = CODEX_RUN_FLAGS.iter().map(|f| (*f).to_owned()).collect();
            super::mcp_codex::with(command, &flags, &[])
        }
    })
}

fn agent_with(
    ws: &crate::records::Workspace,
    command: LaunchCommand,
    dir: &Path,
    rules: &[String],
    allow: &[String],
    read_dirs: &[PathBuf],
    start: Start<'_>,
) -> Result<Agent, String> {
    let (bot, hook, library) = (start.bot, start.extras.hook, start.extras.library);
    let servers = mcp::chosen(ws);
    let command = if crate::launch::is_codex(&command) {
        codex_with(ws, command, dir, rules, allow, &start)?
    } else if !mcp::managed(ws) && !(bot && !ws.claude_connectors) {
        command
    } else if crate::launch::is_claude_code(&command) {
        let config = mcp::write(dir, &servers, &ws.connections)?;
        mcp::with_flags(command, &config, !ws.claude_connectors)
    } else {
        mcp::supported(crate::launch::program(&command), &servers)?;
        command
    };
    let command = if crate::launch::is_claude_code(&command) {
        let mut allow = allow.to_vec();
        if bot && let Some(d) = library {
            allow.extend(d.bot_allow());
        }
        bot_run::with_permissions(command, dir, rules, &allow, read_dirs)?
    } else {
        command
    };
    // Last, so they join the settings file the steps above wrote.
    let command = match hook {
        Some(h) => crate::status_line::add(command, dir, h)?,
        None => command,
    };
    let command = crate::library::deliver::command(command, dir, library, None)?;
    let command = crate::launch::keep_return(command);
    let mut env = crate::connections::env(ws)?;
    env.extend(library.map(|d| d.env(&command)).unwrap_or_default());
    Ok(Agent {
        argv: argv(&command, START_PROMPT),
        env,
    })
}

/// Pure. The agent with its first prompt as the last argument. Claude Code
/// gets `--` before it: a list flag such as `--add-dir` would take the
/// prompt as one more item (docs/findings/claude-code-input.md).
pub(crate) fn argv(command: &LaunchCommand, prompt: &str) -> Vec<String> {
    let end = crate::launch::is_claude_code(command).then_some("--");
    match command {
        LaunchCommand::Shell(line) => vec![
            "/bin/sh".into(),
            "-c".into(),
            format!(
                "{line}{} '{}'",
                end.map_or(String::new(), |e| format!(" {e}")),
                prompt.replace('\'', "'\\''")
            ),
        ],
        LaunchCommand::Native { program, args } => std::iter::once((*program).to_owned())
            .chain(args.iter().cloned())
            .chain(end.map(str::to_owned))
            .chain(std::iter::once(prompt.to_owned()))
            .collect(),
    }
}

fn labels(r: &Ready) -> Labels {
    let mut labels = Labels::from([
        ("muxa.kind".to_owned(), KIND.to_owned()),
        ("muxa.role".to_owned(), "agent".to_owned()),
        ("muxa.dir".to_owned(), r.dir.to_string_lossy().into_owned()),
        ("muxa.workspace".to_owned(), r.routine.workspace.clone()),
        (ROUTINE.to_owned(), r.routine.name.clone()),
        (OCCURRENCE.to_owned(), r.occurrence.clone()),
        (RUN.to_owned(), r.run.clone()),
    ]);
    // Clients find a Bot's runs by this label, as they find its talks (ADR 0086).
    if let Some(bot) = &r.routine.bot {
        labels.insert(BOT.to_owned(), bot.clone());
    }
    if let Some(name) = &r.subscription {
        labels.insert(SUBSCRIPTION.to_owned(), name.clone());
    }
    if let Some(agent) = r.agent {
        labels.insert(AGENT.to_owned(), agent.to_owned());
    }
    if let Some(until) = r.fallback {
        labels.insert(FALLBACK.to_owned(), until.to_string());
    }
    labels
}

/// Pure. The run a terminal's labels describe.
fn run_of(t: &TerminalInfo) -> Option<RunAt> {
    let l = &t.labels;
    if l.get("muxa.kind").map(String::as_str) != Some(KIND) {
        return None;
    }
    Some(RunAt {
        workspace: l.get("muxa.workspace")?.clone(),
        name: l.get(ROUTINE)?.clone(),
        occurrence: l.get(OCCURRENCE)?.clone(),
        id: l.get(RUN)?.clone(),
        dir: PathBuf::from(l.get("muxa.dir")?),
    })
}

/// Checks already run: `.muxa/checks/<n>.log`, one per attempt.
fn attempts(dir: &Path) -> u32 {
    std::fs::read_dir(dir.join(".muxa/checks"))
        .map(|d| {
            d.filter_map(Result::ok)
                .filter(|e| e.path().extension().is_some_and(|x| x == "log"))
                .count()
        })
        .map_or(0, |n| u32::try_from(n).unwrap_or(u32::MAX))
}

/// Blocking, under the state file's lock. Closes an open run whose agent is
/// gone, or that ran past the limit; returns the run id of an overdue one,
/// whose agent the caller ends.
fn close_if_gone(
    store: &RoutineStore,
    routine: &Routine,
    state: &RoutineState,
    live: &[String],
    at: u64,
) -> Option<String> {
    let open = state.running.as_ref()?;
    let (why, overdue) = match &open.task {
        Some(id) if !live.contains(id) => ("The run's agent is gone.", false),
        Some(_) if at.saturating_sub(open.started_at) > RUN_LIMIT => {
            ("The run did not publish within 2 hours.", true)
        }
        None if at.saturating_sub(open.started_at) > START_LIMIT => {
            ("The run did not start.", false)
        }
        _ => return None,
    };
    let (occurrence, id) = (
        open.occurrence.clone(),
        open.task.clone().unwrap_or_default(),
    );
    let saved = store.update::<_, StateError>(&routine.workspace, &routine.name, |s| {
        close(s, &occurrence, &id, why, at);
        Ok(())
    });
    if let Err(e) = saved {
        tracing::warn!(routine = %routine.name, error = %e, "cannot close a routine run");
    }
    overdue.then_some(id)
}

/// How long a claim may wait for its agent to start.
const START_LIMIT: u64 = 300;

/// Pure. Ends the open run `id` of `occurrence` as the last failure; a run
/// that is no longer the open one changes nothing.
fn close(s: &mut RoutineState, occurrence: &str, id: &str, why: &str, at: u64) {
    let task = s.running.as_ref().and_then(|r| r.task.clone());
    let same = s
        .running
        .as_ref()
        .is_some_and(|r| r.occurrence == occurrence)
        && task.as_deref().unwrap_or_default() == id;
    if !same {
        return;
    }
    s.running = None;
    s.last_failure = Some(RoutineFailure {
        at,
        occurrence: occurrence.to_owned(),
        task,
        reason: why.to_owned(),
    });
}

/// Types `line` into the terminal, then Return as a write of its own
/// (`muxa_server::typing`).
pub(crate) async fn type_line<B: SessionBackend>(
    backend: &B,
    id: &TerminalId,
    line: &str,
) -> Result<(), String> {
    let agent = backend.get(id).await.map_err(|e| e.to_string())?;
    let stream = backend
        .attach(id, SIZE, 0)
        .await
        .map_err(|e| e.to_string())?;
    muxa_server::typing::type_message(stream, agent.status.as_ref(), line)
        .await
        .map_err(|e| e.to_string())
}

pub(crate) async fn end_terminal<B: SessionBackend>(backend: &B, id: &TerminalId) {
    if let Err(e) = backend.kill(id).await {
        tracing::info!(terminal = %id, error = %e, "cannot end a run's agent");
    }
}

pub(crate) fn new_id() -> Option<String> {
    let id = format!("t-{:06x}", getrandom::u32().ok()? & 0x00ff_ffff);
    is_valid_id(&id).then_some(id)
}

#[cfg(test)]
#[path = "runner_tests.rs"]
mod tests;
