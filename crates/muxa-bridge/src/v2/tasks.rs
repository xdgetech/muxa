//! The host's side of the v2 server: a Task's places (`places.rs`, ADR 0068),
//! the Workspace's agent command and environment (ADR 0016), and the
//! Workspaces for Capture and Start Task, and closing or restarting a Task.

use std::path::{Path, PathBuf};
use std::sync::Arc;

use muxa_inbox::{Inbox, NewItem};
use muxa_protocol::v2::{ItemKind, Place, PlaceKind};
use muxa_server::tasks::{
    AGENT, BOT, BRANCH, CHECKOUT, CHROME, CHROME_ON, DIR, FALLBACK, PLACES, REPO, SUBSCRIPTION,
    TITLE, WORKSPACE,
};
use muxa_server::workspace_bot::{WORKSPACE_BOT, WorkspaceBots};
use muxa_server::{Host, Prepared, RoutineList, TaskError, TaskSpec};

use super::adopt::{self, AgentLookup};
use super::agent_choice;
use super::chat::Chats;
use super::mcp;
use super::message_images;
use super::output_copies::OutputCopies;
use super::paused::PausedStore;
use super::places;
use super::runner::Runner;
use super::task_loop::TaskLoops;
use crate::library::deliver::{self, Delivery};
use crate::records::Workspace;
use crate::records::mcp::McpServer;
use crate::records::subscriptions::{self, Login};
use crate::records::workers::{LaunchCommand, WorkerAgent};
use crate::routines::runs::{StartError, When};
use crate::settings::{SettingsError, SettingsStore};

/// A clone shares every store.
#[derive(Clone)]
pub struct BridgeHost {
    /// `--task-command`: the agent when the Workspace names none.
    command: String,
    records: Arc<crate::config::Config>,
    /// Runs Routines on the session backend, for Run now.
    runner: Option<Arc<Runner>>,
    loops: Option<Arc<TaskLoops>>,
    chats: Option<Arc<Chats>>,
    settings: Option<Arc<SettingsStore>>,
    /// Claude Code's config dirs, for `--continue` in an adopted place.
    /// Empty: never `--continue`.
    claude_dirs: Vec<PathBuf>,
    /// Finds an agent that already works in an adopted place.
    agents_in: Arc<AgentLookup>,
    /// Samples the host for `host` (ADR 0105).
    resources: Arc<super::resources::Resources>,
    paused: Arc<PausedStore>,
    threads: Arc<muxa_server::threads::Threads>,
    output_copies: Arc<OutputCopies>,
    workspace_bots: Arc<WorkspaceBots>,
    filings: Arc<muxa_server::filing::Filings>,
    /// Where Task start says why the build disk was not used.
    inbox: Option<Arc<Inbox>>,
    /// The herdr-core program the host check probes.
    hc: String,
    /// The `PATH` agents start with.
    path: Option<std::ffi::OsString>,
}

impl BridgeHost {
    pub fn new(command: String, records: Arc<crate::config::Config>) -> Self {
        let state = records.state_dir.as_deref();
        let output_copies = Arc::new(OutputCopies::new(state));
        BridgeHost {
            command,
            runner: None,
            loops: None,
            chats: None,
            settings: None,
            claude_dirs: Vec::new(),
            agents_in: adopt::host_lookup(),
            resources: Arc::default(),
            paused: Arc::new(PausedStore::open(records.state_dir.as_deref())),
            workspace_bots: Arc::default(),
            filings: Arc::new(super::filing_store::open(records.state_dir.as_deref())),
            threads: Arc::new(super::thread_store::open(state, &output_copies)),
            output_copies,
            records,
            inbox: None,
            hc: "hc".to_owned(),
            path: std::env::var_os("PATH"),
        }
    }

    #[cfg(test)]
    pub(crate) fn with_path(self, path: &Path) -> Self {
        BridgeHost {
            path: Some(path.as_os_str().to_owned()),
            ..self
        }
    }

    pub fn with_hc(self, hc: String) -> Self {
        BridgeHost { hc, ..self }
    }

    pub fn with_inbox(self, inbox: Arc<Inbox>) -> Self {
        BridgeHost {
            inbox: Some(inbox),
            ..self
        }
    }

    pub fn with_claude_dirs(self, claude_dirs: Vec<PathBuf>) -> Self {
        BridgeHost {
            claude_dirs,
            ..self
        }
    }

    #[cfg(test)]
    pub(crate) fn with_agent_lookup(self, agents_in: Arc<AgentLookup>) -> Self {
        BridgeHost { agents_in, ..self }
    }

    pub fn with_settings(self, settings: Arc<SettingsStore>) -> Self {
        BridgeHost {
            settings: Some(settings),
            ..self
        }
    }

    /// Where a message's images wait (ADR 0134).
    fn images_state(&self) -> Result<PathBuf, TaskError> {
        let none = || TaskError::Invalid("this host has no state dir for images".into());
        self.records.state_dir.clone().ok_or_else(none)
    }

    fn settings_store(&self) -> Result<Arc<SettingsStore>, TaskError> {
        self.settings
            .clone()
            .ok_or_else(|| TaskError::Invalid("this host has no settings".into()))
    }

    fn task_loops(&self) -> Result<&TaskLoops, TaskError> {
        self.loops
            .as_deref()
            .ok_or_else(|| TaskError::Invalid("this host runs no Task Loops".into()))
    }

    pub fn with_chats(self, chats: Arc<Chats>) -> Self {
        BridgeHost {
            chats: Some(chats),
            ..self
        }
    }

    pub fn with_loops(self, loops: Arc<TaskLoops>) -> Self {
        loops.use_threads(Arc::clone(&self.threads), Arc::clone(&self.output_copies));
        BridgeHost {
            loops: Some(loops),
            ..self
        }
    }

    /// The Threads, for the watches that give a Task's report to its plan.
    pub fn all_threads(&self) -> Arc<muxa_server::threads::Threads> {
        Arc::clone(&self.threads)
    }

    /// The paused Tasks; an error when their file could not be read, so
    /// nothing may be removed as unheld.
    pub fn known_paused(&self) -> Result<Vec<muxa_protocol::v2::Paused>, TaskError> {
        self.paused.known()
    }

    pub fn output_copies(&self) -> Arc<OutputCopies> {
        Arc::clone(&self.output_copies)
    }

    pub fn with_runner(self, runner: Arc<Runner>) -> Self {
        BridgeHost {
            runner: Some(runner),
            ..self
        }
    }

    async fn workspace(&self, name: &str) -> Result<Workspace, TaskError> {
        let (records, wanted) = (Arc::clone(&self.records), name.to_owned());
        blocking(move || Ok(records.load_workspaces()?.get(&wanted).cloned()))
            .await?
            .ok_or_else(|| TaskError::Invalid(format!("no Workspace named {name:?}")))
    }

    /// Claude Code kept a conversation for `dir`, so `--continue` resumes it.
    /// With a login, only its folder counts: the agent reads no other.
    fn resumes(&self, ws: &Workspace, line: &str, dir: &Path, login: Option<&Login>) -> bool {
        let dirs = match login {
            Some(l) => vec![l.home.clone()],
            None => adopt::claude_dirs(ws, &self.claude_dirs),
        };
        crate::launch::is_claude_code(&LaunchCommand::Shell(line.to_owned()))
            && crate::agents::claude::has_conversation(&dirs, dir)
    }

    /// `line` with the status line that records `login`'s usage (ADR 0103 §6).
    async fn with_status_line(
        &self,
        line: String,
        dir: &Path,
        login: Option<&Login>,
    ) -> Result<String, TaskError> {
        let hook = login.and_then(|l| {
            crate::status_line::Hook::current(self.records.state_dir.as_deref(), &l.name)
        });
        let Some(hook) = hook else { return Ok(line) };
        let dir = dir.to_owned();
        blocking(move || crate::status_line::add_to_line(line, &dir, &hook)).await
    }

    /// The Library for an agent of `ws` (ADR 0112); None without one.
    /// `project` is the one of its Thread (ADR 0126).
    async fn library(&self, ws: &Workspace, project: Option<String>) -> Option<Delivery> {
        let (records, ws) = (Arc::clone(&self.records), ws.clone());
        tokio::task::spawn_blocking(move || {
            deliver::prepare(&records, Some(&ws), project.as_deref())
        })
        .await
        .ok()
        .flatten()
    }

    /// `line` with the Library; last before plan mode and the prompt, so
    /// it joins the settings file the steps before wrote.
    /// Codex gets the Workspace's MCP servers as `-c` options once its
    /// login is known: the login's own servers are turned off (ADR 0114 §3).
    async fn with_codex_mcp(
        &self,
        line: String,
        ws: &Workspace,
        login: Option<&Login>,
        talk: Option<CodexTools>,
    ) -> Result<String, TaskError> {
        let home = login
            .map(|l| l.home.clone())
            .or_else(|| super::mcp_codex::codex_home(None, self.records.home.as_deref()));
        let ws = ws.clone();
        blocking(move || {
            let own = talk.is_some();
            let command = super::mcp_codex::command(
                LaunchCommand::Shell(line),
                &ws,
                home.as_deref(),
                &talk.unwrap_or_default(),
                own,
            )?;
            match command {
                LaunchCommand::Shell(line) => Ok(line),
                LaunchCommand::Native { .. } => Err("a shell line became a program".into()),
            }
        })
        .await
    }

    /// `talk`: a Codex talk gets its Bot prompt in its instructions.
    async fn with_library(
        &self,
        line: String,
        dir: &Path,
        delivery: Option<&Delivery>,
        talk: bool,
    ) -> Result<String, TaskError> {
        let (dir, delivery) = (dir.to_owned(), delivery.cloned());
        let extra = talk.then_some(super::talk_check::START_PROMPT);
        blocking(move || deliver::line(line, &dir, delivery.as_ref(), extra))
            .await
            .map(|line| crate::launch::keep_return_line(&line))
    }

    /// The login an agent started with `line` runs on (ADR 0103): a talk's
    /// Bot list when it has one, else the Workspace's. `keep` wins while it
    /// exists; an adopted place keeps the login that holds its conversation.
    async fn login(
        &self,
        ws: &Workspace,
        bot: Option<&str>,
        line: &str,
        keep: Option<String>,
        adopted: Option<PathBuf>,
    ) -> Result<Option<Login>, TaskError> {
        let (records, ws, bot, line) = (
            Arc::clone(&self.records),
            ws.clone(),
            bot.map(str::to_owned),
            line.to_owned(),
        );
        blocking(move || {
            let all = records.load_workspaces()?;
            let names =
                super::runner::names_for(&all, &ws, bot.and_then(|b| all.bot(&ws.name, &b)));
            let keep = keep.or_else(|| {
                let dir = adopted?;
                subscriptions::holding(all.subscriptions(), &ws.subscriptions, &dir)
            });
            Ok(subscriptions::login(
                all.subscriptions(),
                &names,
                &LaunchCommand::Shell(line),
                keep.as_deref(),
                &super::runner::limits_of(&records, &all),
            ))
        })
        .await
    }

    /// The fallback command and the primary agent's earliest login reset.
    /// A Bot chat uses its Bot's subscription list.
    async fn fallback(
        &self,
        ws: &Workspace,
        bot: Option<&str>,
    ) -> Result<Option<super::runner::Fallback>, TaskError> {
        let own = LaunchCommand::Shell(self.agent_command(ws));
        let own = if bot.is_some() {
            super::runner::bot_primary(ws, own)
        } else {
            own
        };
        let Some(primary) = subscriptions::agent_of(&own)
            .filter(|kind| super::runner::fallback_target(ws) == Some(kind.other()))
        else {
            return Ok(None);
        };
        let (records, ws, bot) = (
            Arc::clone(&self.records),
            ws.clone(),
            bot.map(str::to_owned),
        );
        blocking(move || {
            let all = records.load_workspaces()?;
            let bot = bot.and_then(|b| all.bot(&ws.name, &b));
            let limits = super::runner::limits_of(&records, &all);
            Ok(super::runner::run_fallback(
                &all, &ws, bot, primary, &limits,
            ))
        })
        .await
    }

    /// The command of the agent the user picked for a Task, when it is not
    /// `own`, the Workspace's (ADR 0137). A pick that cannot start is refused.
    async fn picked_command(
        &self,
        ws: &Workspace,
        own: &LaunchCommand,
        kind: WorkerAgent,
    ) -> Result<Option<String>, TaskError> {
        if subscriptions::agent_of(own) == Some(kind) {
            return Ok(None);
        }
        let (records, ws) = (Arc::clone(&self.records), ws.clone());
        let path = self.path.clone();
        let command = agent_choice::command(&ws, kind);
        let why = blocking(move || {
            let all = records.load_workspaces()?;
            let host = agent_choice::OnHost {
                subscriptions: all.subscriptions(),
                path: path.as_deref(),
                home: records.home.as_deref(),
            };
            Ok(agent_choice::why_not(&ws, kind, &host))
        })
        .await?;
        why.map_or(Ok(Some(command)), |why| Err(TaskError::Invalid(why)))
    }

    fn agent_command(&self, ws: &Workspace) -> String {
        ws.agent
            .as_ref()
            .and_then(|a| a.command.clone())
            .unwrap_or_else(|| self.command.clone())
    }

    /// The Workspace's agent command line for `made`, with Claude Code's
    /// settings for the other places and, in a workspace that lists MCP
    /// servers, its `.muxa/mcp.json` written beside `TASK.md`. `servers`
    /// is `None` on a restart: the file the Task started with is kept.
    /// `chrome` adds Claude in Chrome (ADR 0107); any other agent is refused.
    async fn agent_line(
        &self,
        ws: &Workspace,
        made: places::Made,
        servers: Option<Vec<McpServer>>,
        talk: bool,
        chrome: bool,
        over: Option<String>,
    ) -> Result<(places::Made, String), TaskError> {
        let command = if let Some(command) = over {
            command
        } else if talk {
            // A talk uses the same primary agent as its Bot’s runs.
            match super::runner::bot_primary(ws, LaunchCommand::Shell(self.agent_command(ws))) {
                LaunchCommand::Shell(line) => line,
                LaunchCommand::Native { .. } => super::bot_run::CLAUDE.to_owned(),
            }
        } else {
            self.agent_command(ws)
        };
        let claude = crate::launch::is_claude_code(&LaunchCommand::Shell(command.clone()));
        if chrome && !claude {
            return Err(TaskError::Invalid(CHROME_ONLY_CLAUDE.into()));
        }
        // A talk is its Bot: nothing beyond the Workspace's servers loads
        // unless claude.ai connectors are allowed (ADR 0087).
        let managed = mcp::managed(ws) || (talk && !ws.claude_connectors);
        let known = ws.connections.clone();
        let strict = !ws.claude_connectors;
        let (made, flags) = blocking(move || {
            let mut flags = Vec::new();
            if claude {
                flags.extend(places::claude_settings(&made)?);
                if managed {
                    let existing = made.working().join(".muxa").join("mcp.json");
                    let config = match servers {
                        None if existing.is_file() => existing,
                        servers => {
                            let servers = servers.unwrap_or_default();
                            let names: Vec<&str> =
                                servers.iter().map(|s| s.name.as_str()).collect();
                            tracing::info!(mcp = ?names, "mcp servers given");
                            mcp::write(made.working(), &servers, &known)?
                        }
                    };
                    flags.push(mcp::shell_flags(&config, strict));
                }
                if chrome {
                    flags.push(crate::launch::CHROME_ARG.to_owned());
                }
            }
            Ok((made, flags))
        })
        .await?;
        let line = std::iter::once(command)
            .chain(flags)
            .collect::<Vec<_>>()
            .join(" ");
        Ok((made, line))
    }
}

impl BridgeHost {
    /// The talk part of a talk Task's brief (ADR 0083). The Task is one
    /// folder; the Bot is one of the Workspace's, or a name for a new one.
    async fn talk_brief(
        &self,
        ws: &Workspace,
        bot: &str,
        places: &[muxa_protocol::v2::PlaceSpec],
    ) -> Result<String, TaskError> {
        let built_in = bot == WORKSPACE_BOT;
        if !built_in {
            crate::records::bots::name(bot).map_err(TaskError::Invalid)?;
        }
        if places
            .iter()
            .any(|p| !matches!(p, muxa_protocol::v2::PlaceSpec::Folder))
        {
            return Err(TaskError::Invalid(
                "a talk with a Bot is one folder; send no other places".into(),
            ));
        }
        if built_in {
            let ws = ws.clone();
            return blocking(move || {
                let memory = super::workspace_talk::memory(&ws);
                let repos = super::workspaces::repo_names(&ws);
                Ok(super::workspace_talk::brief(&ws.name, &repos, &memory))
            })
            .await;
        }
        let store = self.settings_store()?;
        let view = settings_call(move || store.view()).await?;
        let found = view
            .workspaces
            .iter()
            .find(|w| w.name == ws.name)
            .ok_or_else(|| TaskError::Invalid(format!("no Workspace named {:?}", ws.name)))?;
        Ok(super::talk_check::brief(found, bot))
    }

    /// The Bot's own `commands` (ADR 0088); none for a Bot not added yet.
    async fn bot_commands(&self, ws: &Workspace, bot: &str) -> Result<Vec<String>, TaskError> {
        if bot == WORKSPACE_BOT {
            return Ok(Vec::new());
        }
        let store = self.settings_store()?;
        let view = settings_call(move || store.view()).await?;
        Ok(view
            .workspaces
            .iter()
            .find(|w| w.name == ws.name)
            .and_then(|w| w.bots.iter().find(|b| b.spec.name == bot))
            .map(|b| b.spec.commands.clone())
            .unwrap_or_default())
    }
}

/// A Task's agent starts working on its own with one of these as its first
/// message (ADR 0098). A talk gets none: it waits for the user.
const START_PROMPT: &str = "Read .muxa/TASK.md and do the Task.";
const CHROME_ONLY_CLAUDE: &str =
    "Claude in Chrome is for Claude Code only; turn it off, or start the Task on Claude Code";
const TALK_AGENT: &str =
    "a talk with a Bot runs on its Workspace's agent; start it without another agent";

const PLAN_PROMPT: &str = "Read .muxa/TASK.md and plan the Task.";
const CONTINUE_PROMPT: &str = "Read .muxa/TASK.md and continue the Task.";
/// Also for a talk: the reply is the user speaking first (ADR 0122).
const REPLY_PROMPT: &str =
    "Read .muxa/TASK.md and do what the user says in the last reply at its end.";
const PLAN_CONTINUE_PROMPT: &str = "Read .muxa/TASK.md and plan how to continue the Task.";

/// Pure. The first message of a new Task's agent, or of one in a place it
/// adopts (`existing`, `checkout`).
fn start_prompt(adopts: bool, plan: bool) -> &'static str {
    match (adopts, plan) {
        (false, false) => START_PROMPT,
        (false, true) => PLAN_PROMPT,
        (true, false) => CONTINUE_PROMPT,
        (true, true) => PLAN_CONTINUE_PROMPT,
    }
}

/// Claude Code may not edit the Workspace's `.muxa/` in a talk: the Bot
/// proposes changes instead (ADR 0083). It is told to read its brief first.
/// The Bot's `commands` are allowed too; the user is in the talk, so anything
/// else still asks (ADR 0088).
async fn talk_line(
    ws: &Workspace,
    dir: &Path,
    line: String,
    commands: Vec<String>,
    memory: Option<PathBuf>,
    bot: Option<&str>,
) -> Result<(String, Option<CodexTools>), TaskError> {
    let prompt = if bot == Some(WORKSPACE_BOT) {
        super::workspace_talk::START_PROMPT
    } else {
        super::talk_check::START_PROMPT
    };
    let launch = LaunchCommand::Shell(line.clone());
    let codex = crate::launch::is_codex(&launch);
    if !codex && !crate::launch::is_claude_code(&launch) {
        return Ok((line, None));
    }
    let (ws, dir) = (ws.clone(), dir.to_owned());
    blocking(move || {
        let muxa = crate::records::routines::routines_dir(&ws)?
            .unwrap_or_else(|| ws.root.join(crate::records::routines::WORKSPACE_DIR));
        let (rules, allow) =
            super::bot_run::bot_rules(&ws, &commands, vec![super::bot_run::deny(&muxa)], &dir, &[]);
        if codex {
            // The user is there to answer: a talk asks (ADR 0114 §2).
            let p =
                crate::records::bot_codex::policy(&allow, &rules, &dir, memory.as_deref(), false);
            return match super::mcp_codex::with(launch, &p.flags, &p.options) {
                LaunchCommand::Shell(line) => Ok((line, Some(p.tools))),
                LaunchCommand::Native { .. } => Ok((line, None)),
            };
        }
        match super::bot_run::with_permissions(launch, &dir, &rules, &allow, &[])? {
            LaunchCommand::Shell(line) => Ok((
                format!(
                    "{line} --append-system-prompt '{}'",
                    prompt.replace('\'', "'\\''")
                ),
                None,
            )),
            LaunchCommand::Native { .. } => Ok((line, None)),
        }
    })
    .await
}

/// A Codex talk's MCP tools, from its Bot rules (ADR 0114 §2).
type CodexTools = std::collections::BTreeMap<String, super::mcp_codex::ToolFilter>;

/// The places of an ended agent from its labels; its working place must
/// still be there.
fn made_of(ended: &muxa_backend::TerminalInfo, dir: &str) -> Result<places::Made, TaskError> {
    if !std::path::Path::new(dir).is_dir() {
        return Err(TaskError::Invalid(format!(
            "the working place {dir} is gone; start the Task again"
        )));
    }
    let places: Vec<Place> = ended
        .labels
        .get(PLACES)
        .and_then(|p| serde_json::from_str(p).ok())
        .unwrap_or_default();
    let branch = ended.labels.get(BRANCH).cloned();
    let places = match places.first() {
        Some(first) if first.path == dir => places,
        Some(_) => {
            return Err(TaskError::Invalid(format!(
                "{} works in {dir}, which its places do not start with",
                ended.id
            )));
        }
        // An agent started before `muxa.places`: its working place only.
        None => vec![Place {
            kind: if branch.is_some() {
                PlaceKind::Branch
            } else {
                PlaceKind::Folder
            },
            path: dir.to_owned(),
            branch: branch.clone(),
        }],
    };
    let repo = ended.labels.get(REPO).map(PathBuf::from);
    Ok(places::Made {
        places,
        in_repo: repo.is_some(),
        repo,
        branch,
    })
}

/// The secrets of every connection of `ws`, from the Keychain (ADR 0075).
/// A missing or locked one fails.
/// The Claude in Chrome choice of a paused Task working in `path`, which is
/// canonical (ADR 0107).
fn paused_chrome(paused: &[muxa_protocol::v2::Paused], path: &Path) -> bool {
    paused.iter().any(|p| {
        let labels = &p.terminal.labels;
        labels.get(CHROME).map(String::as_str) == Some(CHROME_ON)
            && labels.get(DIR).is_some_and(|dir| {
                Path::new(dir) == path || std::fs::canonicalize(dir).is_ok_and(|d| d == path)
            })
    })
}

async fn connection_env(ws: &Workspace) -> Result<Vec<(String, String)>, TaskError> {
    let ws = ws.clone();
    blocking(move || crate::connections::env(&ws)).await
}

/// What every agent of `ws` gets, its secrets read.
async fn given(ws: &Workspace) -> Result<Given, TaskError> {
    let (connections, mcp) = crate::usage::given(ws);
    Ok(Given {
        env: connection_env(ws).await?,
        connections,
        mcp,
    })
}

static CHOICE_IGNORED: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

/// What the agent gets of its Workspace: all its connections and MCP servers.
struct Given {
    connections: Vec<String>,
    mcp: Vec<String>,
    env: Vec<(String, String)>,
}

fn prepared(
    ws: Workspace,
    title: &str,
    made: places::Made,
    line: String,
    given: Given,
    login: Option<Login>,
) -> Prepared {
    if let Some(a) = &ws.agent {
        // Keys only: values may be tokens.
        tracing::info!(keys = ?a.keys(), "agent environment");
    }
    let agent = agent_name(&line);
    Prepared {
        dir: made.working().to_owned(),
        workspace: ws.name.clone(),
        title: title.to_owned(),
        repo: made.repo.clone(),
        branch: made.branch.clone(),
        checkout: None,
        places: made.places,
        connections: given.connections,
        mcp: given.mcp,
        argv: shell_line(line),
        bot: None,
        chrome: false,
        agent,
        fallback: None,
        subscription: login.as_ref().map(|l| l.name.clone()),
        env: {
            let mut env = ws.agent.map(|a| a.env).unwrap_or_default();
            crate::connections::merge(&mut env, given.env);
            // The loader refuses a login variable beside subscriptions.
            env.extend(login.and_then(|l| l.env));
            env.into_iter().collect()
        },
    }
}

/// Pure. `claude-code` or `codex` by the line's program, for the Task's label.
fn agent_name(line: &str) -> Option<String> {
    let agent = subscriptions::agent_of(&LaunchCommand::Shell(line.to_owned()))?;
    Some(agent.id().to_owned())
}

/// The env the Library needs beside the agent's flags.
fn library_env(prepared: &mut Prepared, delivery: Option<&Delivery>) {
    let Some(d) = delivery else { return };
    let line = prepared.argv.last().cloned().unwrap_or_default();
    prepared.env.extend(d.env(&LaunchCommand::Shell(line)));
}

async fn paused_blocking(
    f: impl FnOnce() -> Result<(), TaskError> + Send + 'static,
) -> Result<(), TaskError> {
    tokio::task::spawn_blocking(f)
        .await
        .map_err(|e| TaskError::Failed(format!("the paused Tasks were not kept: {e}")))?
}

/// Links build paths and records the places. A failure is only logged: the
/// places are made. Returns why the build disk was not used. Blocking.
fn note_places(records: &crate::config::Config, workspace: &str, made: &[Place]) -> Option<String> {
    let disk = match records.load_workspaces() {
        Ok(all) => all.get(workspace).and_then(|ws| all.build_disk(ws)),
        Err(_) => None,
    };
    super::place_records::after_make(
        records.state_dir.as_deref(),
        disk.as_ref(),
        workspace,
        made,
        crate::records::now(),
    )
}

/// One open item per message: every Task start that falls back finds it.
fn ask_for_build_access(inbox: &Inbox, workspace: &str, why: &str) {
    let item = NewItem {
        kind: ItemKind::Todo,
        title: "Allow muxa-bridge to write to the build disk".into(),
        note: Some(format!(
            "{why}\n\nUntil then, each Task builds in its own worktree. Tasks started after that use the build disk."
        )),
        workspace: Some(workspace.to_owned()),
        due: None,
        source: "host".into(),
        key: Some(format!("build-access:{why}")),
        once: false,
        terminal: None,
        routine: None,
        place: None,
        extra: Default::default(),
    };
    if let Err(e) = inbox.change(|b, now| b.add(item, now).map(drop)) {
        tracing::warn!(error = %e, "cannot say why the build disk was not used");
    }
}

async fn blocking<T: Send + 'static>(
    f: impl FnOnce() -> Result<T, String> + Send + 'static,
) -> Result<T, TaskError> {
    tokio::task::spawn_blocking(f)
        .await
        .map_err(|e| TaskError::Failed(e.to_string()))?
        .map_err(TaskError::Failed)
}

async fn images_call<T: Send + 'static>(
    f: impl FnOnce() -> Result<T, TaskError> + Send + 'static,
) -> Result<T, TaskError> {
    tokio::task::spawn_blocking(f)
        .await
        .map_err(|e| TaskError::Failed(e.to_string()))?
}

/// Runs a settings call off the async threads.
async fn settings_call<T: Send + 'static>(
    f: impl FnOnce() -> Result<T, SettingsError> + Send + 'static,
) -> Result<T, TaskError> {
    let done = tokio::task::spawn_blocking(f)
        .await
        .map_err(|e| TaskError::Failed(e.to_string()))?;
    done.map_err(|e| match e {
        SettingsError::Invalid(m) => TaskError::Invalid(m),
        SettingsError::Stale => TaskError::Stale(e.to_string()),
        SettingsError::ReadOnly => TaskError::ReadOnly(e.to_string()),
        SettingsError::Failed(m) => {
            tracing::warn!(error = %m, "settings not changed");
            TaskError::Failed(m)
        }
    })
}

impl Host for BridgeHost {
    fn shell(&self) -> Vec<String> {
        login_shell(std::env::var("SHELL").ok().as_deref())
    }

    async fn settings(&self) -> Result<muxa_protocol::v2::Settings, TaskError> {
        let store = self.settings_store()?;
        settings_call(move || store.view()).await
    }

    async fn settings_update(
        &self,
        revision: &str,
        ops: Vec<muxa_protocol::v2::SettingsOp>,
    ) -> Result<muxa_protocol::v2::Settings, TaskError> {
        let (store, revision) = (self.settings_store()?, revision.to_owned());
        let updated = settings_call(move || store.update(&revision, ops)).await?;
        if let Some(chats) = &self.chats {
            chats.reload_agents().await;
        }
        Ok(updated)
    }

    async fn prepare(&self, spec: &TaskSpec) -> Result<Prepared, TaskError> {
        let title = spec.title.trim();
        if title.is_empty() {
            return Err(TaskError::Invalid("a Task needs a title".into()));
        }
        let ws = self.workspace(&spec.workspace).await?;
        let checked = places::check(&ws, &spec.places).await?;
        let adopted_path = places::adopted(&checked).map(|a| a.path.clone());
        if let Some(path) = &adopted_path {
            adopt::refuse_if_busy(Arc::clone(&self.agents_in), path).await?;
        }
        let picked = match spec.agent.as_deref() {
            Some(id) => Some(
                WorkerAgent::of_id(id)
                    .ok_or_else(|| TaskError::Invalid(format!("unknown agent {id:?}")))?,
            ),
            None => None,
        };
        let chrome = match (spec.chrome, &adopted_path) {
            (Some(chosen), _) => chosen,
            (None, Some(path)) => {
                picked != Some(WorkerAgent::Codex) && paused_chrome(&self.paused.list(), path)
            }
            (None, None) => false,
        };
        if !spec.connections.is_empty() || !spec.mcp.is_empty() {
            crate::records::ignored_once(
                &CHOICE_IGNORED,
                "start-task connections and mcp are no longer used: a Task gets all its workspace's connections and MCP servers (ADR 0075)",
            );
        }
        let servers = mcp::chosen(&ws);
        let adopts = spec.existing().is_some() || spec.checkout().is_some();
        // Only a new start falls back; Chrome needs Claude (ADR 0113 §2,
        // §4), and so does a talk whose Bot relies on claude.ai (ADR 0114).
        let bot_stays =
            spec.bot.is_some() && crate::records::bot_codex::stays_on_claude(&ws).is_some();
        let own = LaunchCommand::Shell(self.agent_command(&ws));
        let picked_command = match picked {
            None => None,
            Some(kind) if spec.bot.is_some() => {
                let own = super::runner::bot_primary(&ws, own);
                if subscriptions::agent_of(&own) != Some(kind) {
                    return Err(TaskError::Invalid(TALK_AGENT.into()));
                }
                None
            }
            Some(kind) => self.picked_command(&ws, &own, kind).await?,
        };
        // A pick stays, also when its logins are full (ADR 0137).
        let fallback = if bot_stays || chrome || picked.is_some() || adopts {
            None
        } else {
            self.fallback(&ws, spec.bot.as_deref()).await?
        };
        let over = picked_command.or_else(|| fallback.as_ref().map(|over| over.command.clone()));
        let launch = LaunchCommand::Shell(over.clone().unwrap_or_else(|| self.agent_command(&ws)));
        if spec.bot.is_none() && !crate::launch::is_claude_code(&launch) {
            mcp::supported(crate::launch::program(&launch), &servers)
                .map_err(TaskError::Invalid)?;
            if chrome {
                return Err(TaskError::Invalid(CHROME_ONLY_CLAUDE.into()));
            }
        }
        let talk = match &spec.bot {
            Some(bot) => Some(self.talk_brief(&ws, bot, &spec.places).await?),
            None => None,
        };
        // Before any place is made: a missing secret stops the start.
        let given = given(&ws).await?;
        let made = places::make(&ws, title, checked).await?;
        let (title_owned, goal) = (title.to_owned(), spec.goal.clone());
        let background = spec.background.clone();
        let talk_text = talk.clone();
        let (records, ws_name) = (Arc::clone(&self.records), ws.name.clone());
        let inbox = self.inbox.clone();
        let built_in = spec.bot.as_deref() == Some(WORKSPACE_BOT);
        let made = blocking(move || {
            if let Some(why) = note_places(&records, &ws_name, &made.places)
                && let Some(inbox) = &inbox
            {
                ask_for_build_access(inbox, &ws_name, &why);
            }
            // A talk's own text says how it hands over (ADR 0083).
            let ending = match talk_text {
                Some(_) => "",
                None => super::review_file::INSTRUCTIONS,
            };
            // To the Workspace Bot the goal is the user's first message.
            let (goal, said) = if built_in { (None, goal) } else { (goal, None) };
            let background = background.as_deref();
            places::brief(&made, &title_owned, goal.as_deref(), background, ending)?;
            if let Some(text) = &talk_text {
                super::git::append_file(made.working(), "TASK.md", text)?;
            }
            if let Some(said) = &said {
                places::add_reply(made.working(), said)?;
            }
            Ok(made)
        })
        .await?;
        let (made, mut line) = self
            .agent_line(&ws, made, Some(servers), talk.is_some(), chrome, over)
            .await?;
        let library = self.library(&ws, spec.project.clone()).await;
        let mut tools = None;
        if talk.is_some() {
            let commands = match &spec.bot {
                Some(bot) => self.bot_commands(&ws, bot).await?,
                None => Vec::new(),
            };
            let memory = library.as_ref().and_then(|d| d.view.memory.clone());
            (line, tools) = talk_line(
                &ws,
                made.working(),
                line,
                commands,
                memory,
                spec.bot.as_deref(),
            )
            .await?;
        }
        let adopted = adopts.then(|| made.working().to_owned());
        let (login, until) = match fallback {
            Some(over) => (Some(over.login), Some(over.until)),
            None => (
                self.login(&ws, spec.bot.as_deref(), &line, None, adopted)
                    .await?,
                None,
            ),
        };
        if adopts && self.resumes(&ws, &line, made.working(), login.as_ref()) {
            line.push_str(" --continue");
        }
        let line = self
            .with_status_line(line, made.working(), login.as_ref())
            .await?;
        let line = self
            .with_codex_mcp(line, &ws, login.as_ref(), tools)
            .await?;
        let mut line = self
            .with_library(line, made.working(), library.as_ref(), talk.is_some())
            .await?;
        if spec.plan {
            line = crate::launch::plan_line(&line);
        }
        if talk.is_none() {
            line = crate::launch::prompt_line(&line, start_prompt(adopts, spec.plan));
        } else if built_in {
            line = crate::launch::prompt_line(&line, REPLY_PROMPT);
        }
        tracing::info!(workspace = %ws.name, places = made.places.len(), "task places ready");
        let mut prepared = prepared(ws, title, made, line, given, login);
        library_env(&mut prepared, library.as_ref());
        prepared.fallback = until;
        prepared.checkout = spec.checkout().map(str::to_owned);
        prepared.bot = spec.bot.clone();
        prepared.chrome = chrome;
        Ok(prepared)
    }

    async fn restart(
        &self,
        ended: &muxa_backend::TerminalInfo,
        reply: Option<&str>,
    ) -> Result<Prepared, TaskError> {
        let label = |key: &str| {
            ended.labels.get(key).cloned().ok_or_else(|| {
                TaskError::Invalid(format!(
                    "{} has no {key} label; start the Task again",
                    ended.id
                ))
            })
        };
        let ws = self.workspace(&label(WORKSPACE)?).await?;
        let made = made_of(ended, &label(DIR)?)?;
        adopt::refuse_if_busy(Arc::clone(&self.agents_in), made.working()).await?;
        // The Workspace's connections and servers as they are now.
        let given = given(&ws).await?;
        let is_talk = ended.labels.contains_key(BOT);
        let chrome = ended.labels.get(CHROME).map(String::as_str) == Some(CHROME_ON);
        // A Task keeps the agent it started on (ADR 0113 §3).
        let own = LaunchCommand::Shell(self.agent_command(&ws));
        let own = if is_talk {
            super::runner::bot_primary(&ws, own)
        } else {
            own
        };
        let kept = ended.labels.get(AGENT).and_then(|a| WorkerAgent::of_id(a));
        let over = kept
            .filter(|kind| subscriptions::agent_of(&own) != Some(*kind))
            .map(|kind| agent_choice::command(&ws, kind));
        let (made, mut line) = self
            .agent_line(&ws, made, Some(mcp::chosen(&ws)), is_talk, chrome, over)
            .await?;
        // The Thread may have moved to another Project since.
        let thread = self.threads.of(ended.id.as_str());
        let project = thread.and_then(|id| self.threads.get(&id)?.thread.project);
        let library = self.library(&ws, project).await;
        let mut tools = None;
        if is_talk {
            let commands = match ended.labels.get(BOT) {
                Some(bot) => self.bot_commands(&ws, bot).await?,
                None => Vec::new(),
            };
            let memory = library.as_ref().and_then(|d| d.view.memory.clone());
            (line, tools) = talk_line(
                &ws,
                made.working(),
                line,
                commands,
                memory,
                ended.labels.get(BOT).map(String::as_str),
            )
            .await?;
        }
        // The conversation lives in the ended agent's login (ADR 0103 §5).
        let keep = ended.labels.get(SUBSCRIPTION).cloned();
        let bot = ended.labels.get(BOT).cloned();
        let adopted = Some(made.working().to_owned());
        let login = self
            .login(&ws, bot.as_deref(), &line, keep, adopted)
            .await?;
        // The kept conversation goes on (ADR 0104), as in an adopted place.
        if self.resumes(&ws, &line, made.working(), login.as_ref()) {
            line.push_str(" --continue");
        }
        let line = self
            .with_status_line(line, made.working(), login.as_ref())
            .await?;
        let line = self
            .with_codex_mcp(line, &ws, login.as_ref(), tools)
            .await?;
        let mut line = self
            .with_library(line, made.working(), library.as_ref(), is_talk)
            .await?;
        if let Some(reply) = reply {
            let asked = crate::launch::prompt_line(&line, REPLY_PROMPT);
            if asked == line {
                return Err(TaskError::Invalid(
                    "this agent takes no message when it starts; start it again, then reply".into(),
                ));
            }
            let (dir, reply) = (made.working().to_owned(), reply.to_owned());
            blocking(move || places::add_reply(&dir, &reply)).await?;
            line = asked;
        } else if !is_talk {
            line = crate::launch::prompt_line(&line, CONTINUE_PROMPT);
        }
        let title = ended
            .labels
            .get(TITLE)
            .cloned()
            .or_else(|| ended.name.clone())
            .or_else(|| made.branch.clone())
            .unwrap_or_else(|| "Task".into());
        let mut prepared = prepared(ws, &title, made, line, given, login);
        library_env(&mut prepared, library.as_ref());
        prepared.fallback = ended.labels.get(FALLBACK).and_then(|u| u.parse().ok());
        prepared.checkout = ended.labels.get(CHECKOUT).cloned();
        prepared.bot = ended.labels.get(BOT).cloned();
        prepared.chrome = chrome;
        Ok(prepared)
    }

    async fn suggestion_decided(
        &self,
        item: &muxa_protocol::v2::InboxItem,
        suggestion: &muxa_protocol::v2::ItemSuggestion,
        accepted: bool,
    ) {
        let (records, item, suggestion) =
            (Arc::clone(&self.records), item.clone(), suggestion.clone());
        let noted = tokio::task::spawn_blocking(move || {
            super::assistant::note_decision(&records, &item, &suggestion, accepted)
        })
        .await;
        if let Ok(Err(e)) = noted {
            tracing::warn!(error = %e, "the assistant's decision was not kept");
        }
    }

    async fn v1_tasks(&self) -> Result<Vec<muxa_protocol::v2::V1Task>, TaskError> {
        let records = Arc::clone(&self.records);
        let workspaces = blocking(move || records.load_workspaces()).await?;
        super::v1::tasks(self.records.state_dir.as_deref(), &workspaces).await
    }

    async fn agent_started(&self, prepared: &Prepared) {
        let ws = match self.workspace(&prepared.workspace).await {
            Ok(ws) => ws,
            Err(e) => {
                tracing::warn!(error = %e, "cannot note when connections were used");
                return;
            }
        };
        let (connections, mcp) = crate::usage::given(&ws);
        let state_dir = self.records.state_dir.clone();
        let noted = tokio::task::spawn_blocking(move || {
            crate::usage::note(state_dir.as_deref(), &ws.name, &connections, &mcp);
        })
        .await;
        if let Err(e) = noted {
            tracing::warn!(error = %e, "cannot note when connections were used");
        }
    }

    async fn login_launch(
        &self,
        subscription: &str,
    ) -> Result<muxa_server::LoginLaunch, TaskError> {
        let (records, name) = (Arc::clone(&self.records), subscription.to_owned());
        let shell = self.shell();
        let all = blocking(move || records.load_workspaces()).await?;
        let sub = all
            .subscriptions()
            .iter()
            .find(|s| s.name == name)
            .ok_or_else(|| TaskError::Invalid(format!("no subscription named {name:?}")))?;
        Ok(crate::status_line::login_launch(
            sub,
            shell,
            self.records.home.as_deref(),
        ))
    }

    async fn subscriptions(&self) -> Result<Vec<muxa_protocol::v2::SubscriptionUsage>, TaskError> {
        let records = Arc::clone(&self.records);
        blocking(move || {
            let all = records.load_workspaces()?;
            Ok(all
                .subscriptions()
                .iter()
                .map(|s| {
                    let found = match &records.state_dir {
                        Some(dir) => crate::limits::read(dir, &s.name).unwrap_or_else(|e| {
                            tracing::info!(subscription = %s.name, error = %e, "limits not read");
                            crate::limits::Record::default()
                        }),
                        None => crate::limits::Record::default(),
                    };
                    crate::limits::usage(s, &found)
                })
                .collect())
        })
        .await
    }

    async fn token_usage(
        &self,
        day: Option<String>,
    ) -> Result<muxa_protocol::v2::TokenUsage, TaskError> {
        let zone = jiff::tz::TimeZone::system();
        let date = match day {
            Some(d) => d
                .parse::<jiff::civil::Date>()
                .map_err(|_| TaskError::Invalid("day must be YYYY-MM-DD".into()))?,
            None => jiff::Timestamp::now().to_zoned(zone.clone()).date(),
        };
        let day = crate::tokens::Day::new(date, &zone)
            .ok_or_else(|| TaskError::Invalid(format!("no day {date} on this host")))?;
        let (records, mut claude) = (Arc::clone(&self.records), self.claude_dirs.clone());
        blocking(move || {
            let all = records.load_workspaces().map_err(|e| e.to_string())?;
            let mut dirs =
                crate::agents::data_dirs(&[], records.home.as_deref(), |key| all.agent_dirs(key));
            for d in dirs.remove(crate::agents::claude::ID).unwrap_or_default() {
                if !claude.contains(&d) {
                    claude.push(d);
                }
            }
            let codex = dirs.remove(crate::agents::codex::ID).unwrap_or_default();
            let by = crate::tokens::by_folder(&claude, &codex, &day);
            let roots: Vec<(String, PathBuf)> = all
                .all()
                .iter()
                .map(|w| {
                    let root = w.root.canonicalize().unwrap_or_else(|_| w.root.clone());
                    (w.name.clone(), root)
                })
                .collect();
            Ok(crate::tokens::assign(by, &roots, &day))
        })
        .await
    }

    async fn workspace_list(&self) -> Result<Vec<muxa_protocol::v2::Workspace>, TaskError> {
        let (records, command) = (Arc::clone(&self.records), self.command.clone());
        let path = self.path.clone();
        blocking(move || {
            let all = records.load_workspaces()?;
            let host = agent_choice::OnHost {
                subscriptions: all.subscriptions(),
                path: path.as_deref(),
                home: records.home.as_deref(),
            };
            let usage = match &records.state_dir {
                Some(dir) => crate::usage::read(dir).unwrap_or_else(|e| {
                    tracing::warn!(error = %e, "cannot read when connections were used");
                    crate::usage::Usage::default()
                }),
                None => crate::usage::Usage::default(),
            };
            Ok(all
                .all()
                .iter()
                .map(|w| {
                    let routines: Vec<_> = all
                        .routines()
                        .iter()
                        .filter(|r| r.workspace == w.name)
                        .collect();
                    let own = super::runner::workspace_command(w, &command);
                    muxa_protocol::v2::Workspace {
                        agents: agent_choice::list(w, &own, &host),
                        ..super::workspaces::to_v2(w, &command, &routines, &usage.of(&w.name))
                    }
                })
                .collect())
        })
        .await
    }

    async fn disk(
        &self,
        holds: &muxa_server::holds::Holds,
    ) -> Result<Vec<muxa_protocol::v2::DiskRow>, TaskError> {
        super::disk::report(&self.records, holds).await
    }

    async fn host_report(
        &self,
        owners: &[muxa_server::owners::UsageOwner],
    ) -> Result<muxa_protocol::v2::HostReport, TaskError> {
        self.resources.report(&self.records, owners).await
    }

    async fn host_check(&self) -> Result<muxa_protocol::v2::HostCheck, TaskError> {
        let at_login = tokio::task::spawn_blocking(|| {
            let platform = crate::daemon::install::Platform::current();
            platform.loaded(&crate::daemon::install::System)
        })
        .await
        .unwrap_or(false);
        let input = crate::doctor::Input {
            hc: self.hc.clone(),
            config: (*self.records).clone(),
            // This daemon answers the check, so it runs.
            daemon: crate::doctor::Daemon {
                running: Some(env!("CARGO_PKG_VERSION").to_owned()),
                at_login,
            },
            path: std::env::var_os("PATH"),
            user: std::env::var("USER").ok(),
            bridge: std::env::current_exe().unwrap_or_else(|_| "muxa-bridge".into()),
        };
        Ok(crate::doctor::run(input).await)
    }

    async fn disk_clean(
        &self,
        holds: &muxa_server::holds::Holds,
        clean: muxa_server::DiskClean,
    ) -> Result<muxa_server::DiskCleaned, TaskError> {
        self.known_paused()?;
        super::disk::clean(&self.records, holds, clean).await
    }

    async fn disk_unused(
        &self,
        holds: &muxa_server::holds::Holds,
        ask: muxa_server::UnusedAsk,
        plan: Option<muxa_server::DiskUnused>,
    ) -> Result<muxa_server::DiskUnused, TaskError> {
        self.known_paused()?;
        let state = self.records.state_dir.clone();
        blocking(move || super::thread_store::known(state.as_deref())).await?;
        let simctl = super::simulators::Simctl::default();
        match plan {
            None => super::unused::plan(&self.records, holds, &simctl, ask).await,
            Some(plan) => super::unused::remove(&self.records, holds, &simctl, ask, plan).await,
        }
    }

    async fn check_close(
        &self,
        places: &[muxa_protocol::v2::Place],
        mode: muxa_protocol::v2::WorktreeMode,
    ) -> Result<(), TaskError> {
        super::close::check(places, mode).await
    }

    async fn stop_processes(&self, places: &[muxa_protocol::v2::Place]) {
        super::place_processes::stop_in(places).await;
    }

    async fn close_places(
        &self,
        places: &[muxa_protocol::v2::Place],
        mode: muxa_protocol::v2::WorktreeMode,
    ) -> Result<(), TaskError> {
        let removed = super::close::remove(places, mode, self.records.state_dir.as_deref()).await;
        let (records, places) = (Arc::clone(&self.records), places.to_vec());
        let build = blocking(move || {
            Ok(super::place_records::after_close(
                records.state_dir.as_deref(),
                &places,
            ))
        })
        .await
        .unwrap_or_else(|e| {
            tracing::warn!(error = %e, "cannot update the list of Task places");
            Vec::new()
        });
        // Gigabytes of build output can take minutes to delete, and the
        // client's connection waits on this reply.
        if !build.is_empty() {
            tokio::task::spawn_blocking(move || {
                if let Err(e) = super::build_dirs::remove(&build) {
                    tracing::warn!(error = %e, "cannot remove a closed Task's build folders");
                }
            });
        }
        removed
    }

    async fn routines(&self) -> Result<RoutineList, TaskError> {
        let records = Arc::clone(&self.records);
        let command = self.command.clone();
        let listed = tokio::task::spawn_blocking(move || {
            let listed = crate::routines::list(&records)?;
            let waits = super::runner::waits(&records, &listed.routines, &command);
            Ok::<_, String>((listed, waits))
        })
        .await
        .map_err(|e| TaskError::Failed(e.to_string()))?;
        let (listed, waits) = listed.map_err(TaskError::Failed)?;
        Ok(RoutineList {
            routines: listed
                .routines
                .into_iter()
                .map(|r| {
                    let until = waits.get(&(r.workspace.clone(), r.name.clone())).copied();
                    let mut v2 = super::routines::to_v2(r);
                    v2.waiting_until = until.map(|u| i64::try_from(u).unwrap_or(i64::MAX));
                    v2
                })
                .collect(),
            problems: listed
                .problems
                .into_iter()
                .map(super::routines::problem)
                .collect(),
            off: listed
                .off
                .into_iter()
                .map(|(workspace, count)| muxa_protocol::v2::RoutinesOff { workspace, count })
                .collect(),
        })
    }

    async fn run_routine<B: muxa_backend::SessionBackend>(
        &self,
        backend: &B,
        workspace: &str,
        name: &str,
    ) -> Result<(), TaskError> {
        let runner = self
            .runner
            .as_ref()
            .ok_or_else(|| TaskError::Invalid("this host runs no Routines".into()))?;
        runner
            .start(backend, workspace, name, When::Now(crate::records::now()))
            .await
            .map(drop)
            .map_err(|e| match e {
                StartError::Bad(m) | StartError::Unsupported(m) => TaskError::Invalid(m),
                StartError::Busy(m) => TaskError::Busy(m),
                StartError::Handled | StartError::Waiting(_) => TaskError::Busy(e.to_string()),
                StartError::Failed(m) => TaskError::Failed(m),
            })
    }

    async fn loop_check(
        &self,
        workspace: &str,
        spec: &muxa_protocol::v2::LoopSpec,
    ) -> Result<(), TaskError> {
        self.task_loops()?.resolve(workspace, spec).await.map(drop)
    }

    async fn loop_start(
        &self,
        agent: &muxa_backend::TerminalInfo,
        spec: &muxa_protocol::v2::LoopSpec,
        reset: bool,
    ) -> Result<muxa_protocol::v2::LoopInfo, TaskError> {
        self.task_loops()?.start(agent, spec, reset).await
    }

    async fn loop_stop(&self, terminal: &str) -> Result<muxa_protocol::v2::LoopInfo, TaskError> {
        self.task_loops()?.stop(terminal).await
    }

    async fn loops(&self) -> Vec<muxa_protocol::v2::LoopInfo> {
        match &self.loops {
            Some(l) => l.list().await,
            None => Vec::new(),
        }
    }

    fn loop_changes(&self) -> Option<tokio::sync::watch::Receiver<u64>> {
        self.loops.as_ref().map(|l| l.subscribe())
    }

    fn threads(&self) -> Option<&muxa_server::threads::Threads> {
        Some(&self.threads)
    }

    fn workspace_bots(&self) -> Option<&WorkspaceBots> {
        Some(&self.workspace_bots)
    }

    fn filings(&self) -> Option<&muxa_server::filing::Filings> {
        Some(&self.filings)
    }

    async fn workspace_turn(&self, dir: &Path, turn: &serde_json::Value) -> Result<(), TaskError> {
        let (records, mut turn) = (Arc::clone(&self.records), turn.clone());
        let turn = blocking(move || {
            super::workspace_talk::add_projects(&records, &mut turn);
            Ok(turn)
        })
        .await?;
        super::workspace_talk::write_turn(dir, &turn)
            .await
            .map_err(TaskError::Failed)
    }

    async fn check_new_branch(
        &self,
        workspace: &str,
        repo: &str,
        branch: &str,
    ) -> Result<(), TaskError> {
        let ws = self.workspace(workspace).await?;
        let repo = places::repo_path(&ws, repo)?;
        super::git::check_new(&repo, branch)
            .await
            .map_err(places::invalid)
    }

    async fn paused(&self) -> Vec<muxa_protocol::v2::Paused> {
        self.paused.list()
    }

    async fn pause_keep(&self, paused: muxa_protocol::v2::Paused) -> Result<(), TaskError> {
        let store = Arc::clone(&self.paused);
        paused_blocking(move || store.keep(paused)).await
    }

    async fn pause_drop(&self, id: &str) -> Result<(), TaskError> {
        let (store, id) = (Arc::clone(&self.paused), id.to_owned());
        paused_blocking(move || store.remove(&id)).await
    }

    fn paused_changes(&self) -> Option<tokio::sync::watch::Receiver<u64>> {
        Some(self.paused.changes())
    }

    async fn chat_open(
        &self,
        dir: &std::path::Path,
    ) -> Result<(u64, muxa_protocol::v2::ChatUpdate), TaskError> {
        match &self.chats {
            Some(c) => c.open(dir).await,
            None => Err(TaskError::Invalid("this host has no Chat".into())),
        }
    }

    async fn chat_poll(
        &self,
        handle: u64,
    ) -> Result<Option<muxa_protocol::v2::ChatUpdate>, TaskError> {
        match &self.chats {
            Some(c) => c.poll(handle).await,
            None => Err(TaskError::Invalid("this host has no Chat".into())),
        }
    }

    async fn chat_image(
        &self,
        handle: u64,
        path: &str,
    ) -> Result<muxa_protocol::v2::ReaderContent, TaskError> {
        match &self.chats {
            Some(c) => c.image(handle, path).await,
            None => Err(TaskError::Invalid("this host has no Chat".into())),
        }
    }

    async fn chat_close(&self, handle: u64) {
        if let Some(c) = &self.chats {
            c.close(handle);
        }
    }

    async fn reader_list(
        &self,
        dir: &std::path::Path,
        kind: muxa_protocol::v2::ReaderKind,
        html: bool,
    ) -> Result<muxa_protocol::v2::ReaderList, TaskError> {
        super::reader::list(dir, kind, html).await
    }

    fn takes_images(&self) -> bool {
        self.records.state_dir.is_some()
    }

    async fn keep_image(&self, name: &str, bytes: Vec<u8>) -> Result<String, TaskError> {
        let (state, name) = (self.images_state()?, name.to_owned());
        let filings = self.filings.list().into_iter();
        let in_use: Vec<String> = filings.flat_map(|f| f.images).collect();
        images_call(move || message_images::keep(&state, &name, &bytes, &in_use)).await
    }

    async fn place_images(&self, dir: &Path, images: &[String]) -> Result<(), TaskError> {
        let (state, dir, images) = (self.images_state()?, dir.to_owned(), images.to_vec());
        images_call(move || message_images::place(&state, &dir, &images)).await
    }

    async fn forget_images(&self, images: &[String]) {
        let Ok(state) = self.images_state() else {
            return;
        };
        let images = images.to_vec();
        let _ = tokio::task::spawn_blocking(move || message_images::forget(&state, &images)).await;
    }

    async fn check_images(&self, dir: &Path, images: &[String]) -> Result<(), TaskError> {
        let (dir, images) = (dir.to_owned(), images.to_vec());
        images_call(move || message_images::check(&dir, &images)).await
    }

    async fn copy_images(
        &self,
        from: &Path,
        to: &Path,
        images: &[String],
    ) -> Result<(), TaskError> {
        let (from, to, images) = (from.to_owned(), to.to_owned(), images.to_vec());
        images_call(move || message_images::copy(&from, &to, &images)).await
    }

    async fn upload(
        &self,
        dir: &std::path::Path,
        name: &str,
        bytes: Vec<u8>,
    ) -> Result<String, TaskError> {
        super::uploads::write(dir, name, bytes).await
    }

    async fn reader_read(
        &self,
        dir: &std::path::Path,
        open: &muxa_server::ReaderOpen,
    ) -> Result<muxa_protocol::v2::ReaderContent, TaskError> {
        super::reader::read(dir, open).await
    }

    async fn output_read(
        &self,
        at: &muxa_server::threads::OutputPlace,
        path: &str,
    ) -> Result<muxa_protocol::v2::ReaderContent, TaskError> {
        super::output::read(&self.output_copies, at, path).await
    }

    async fn reader_folder(
        &self,
        dir: &std::path::Path,
        folder: &str,
    ) -> Result<Vec<u8>, TaskError> {
        super::reader_folder::zip(dir, folder).await
    }

    async fn workspaces(&self) -> Vec<String> {
        let records = Arc::clone(&self.records);
        let loaded = tokio::task::spawn_blocking(move || records.load_workspaces()).await;
        match loaded {
            Ok(Ok(w)) => w.all().iter().map(|w| w.name.clone()).collect(),
            Ok(Err(_)) | Err(_) => Vec::new(),
        }
    }
}

/// The agent command is a shell line, as tmux ran it.
fn shell_line(line: String) -> Vec<String> {
    vec!["/bin/sh".into(), "-c".into(), line]
}

#[cfg(test)]
#[path = "agent_journey_tests.rs"]
mod agent_journey_tests;
#[cfg(test)]
#[path = "bot_talks_journey_tests.rs"]
mod bot_talks_journey_tests;
#[cfg(test)]
#[path = "filing_journey_tests.rs"]
mod filing_journey_tests;
#[cfg(test)]
#[path = "image_journey_tests.rs"]
mod image_journey_tests;

#[cfg(test)]
#[path = "project_journey_tests.rs"]
mod project_journey_tests;

#[cfg(test)]
#[path = "journey_tests.rs"]
mod journey_tests;
#[cfg(test)]
#[path = "resume_tests.rs"]
mod resume_tests;
#[cfg(test)]
#[path = "workspace_journey_tests.rs"]
mod workspace_journey_tests;

#[cfg(test)]
#[path = "plan_journey_tests.rs"]
mod plan_journey_tests;

#[cfg(test)]
#[path = "thread_done_journey_tests.rs"]
mod thread_done_journey_tests;

/// A Task's shell: the user's login shell. A daemon that launchd started may
/// have no `SHELL`, so it falls back to the system's default shell.
fn login_shell(env: Option<&str>) -> Vec<String> {
    let fallback = if cfg!(target_os = "macos") {
        "/bin/zsh"
    } else {
        "/bin/sh"
    };
    let shell = env.filter(|s| s.starts_with('/')).unwrap_or(fallback);
    vec![shell.to_owned(), "-l".to_owned()]
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn a_workspace_that_is_not_there_is_invalid() {
        let host = BridgeHost::new(
            "claude".into(),
            Arc::new(crate::config::Config {
                state_dir: None,
                workspaces: None,
                home: None,
            }),
        );
        let spec = TaskSpec {
            workspace: "nowhere".into(),
            title: "Fix".into(),
            goal: None,
            places: Vec::new(),
            connections: Vec::new(),
            mcp: Vec::new(),
            plan: false,
            bot: None,
            chrome: None,
            agent: None,
            project: None,
            background: None,
        };
        assert!(matches!(
            host.prepare(&spec).await,
            Err(TaskError::Invalid(_))
        ));
    }

    /// A host whose one Workspace `w` has `extra` in its table.
    fn host(name: &str, extra: &str) -> (BridgeHost, std::path::PathBuf) {
        let base = std::env::temp_dir().join(format!("muxa-tasks-{}-{name}", std::process::id()));
        let _ = std::fs::remove_dir_all(&base);
        std::fs::create_dir_all(base.join("root")).unwrap();
        let base = base.canonicalize().unwrap();
        std::fs::write(
            base.join("workspaces.toml"),
            format!(
                "[[workspace]]\nname = \"w\"\nroot = \"{}\"\n{extra}\
                 [[workspace.mcp]]\nname = \"docs\"\ncommand = \"docs-mcp\"\n",
                base.join("root").display()
            ),
        )
        .unwrap();
        let config = crate::config::Config {
            state_dir: Some(base.join("state")),
            workspaces: Some(base.join("workspaces.toml")),
            home: None,
        };
        (BridgeHost::new("claude".into(), Arc::new(config)), base)
    }

    fn spec(mcp: &[&str]) -> TaskSpec {
        TaskSpec {
            workspace: "w".into(),
            title: "Fix".into(),
            goal: None,
            places: Vec::new(),
            connections: Vec::new(),
            mcp: mcp.iter().map(|m| (*m).to_owned()).collect(),
            plan: false,
            bot: None,
            chrome: None,
            agent: None,
            project: None,
            background: None,
        }
    }

    #[tokio::test]
    async fn a_talk_tells_claude_code_to_read_its_brief_first() {
        let (host, base) = host("talk", "");
        let host = host.with_settings(Arc::new(crate::settings::SettingsStore::new(
            Some(base.join("workspaces.toml")),
            None,
            false,
            Box::<crate::settings::secrets::Fake>::default(),
        )));
        let talk = TaskSpec {
            bot: Some("scout".into()),
            ..spec(&[])
        };
        let ready = host.prepare(&talk).await.unwrap();
        assert!(
            ready.argv[2].ends_with(&format!(
                " --append-system-prompt '{}'",
                super::super::talk_check::START_PROMPT
            )),
            "{}",
            ready.argv[2]
        );
        assert!(super::super::talk_check::START_PROMPT.contains(".muxa/TASK.md"));
        let brief = std::fs::read_to_string(ready.dir.join(".muxa/TASK.md")).unwrap();
        assert!(brief.contains("`.muxa/bot.json`"));
        assert!(!ready.argv[2].contains(" -- "), "a talk waits for the user");
        let plain = host.prepare(&spec(&[])).await.unwrap();
        assert!(!plain.argv[2].contains("--append-system-prompt"));
        let _ = std::fs::remove_dir_all(base);
    }

    #[tokio::test]
    async fn claude_code_gets_every_mcp_server_strictly_and_a_named_one_is_ignored() {
        let (host, base) = host("mcp", "");
        let ready = host.prepare(&spec(&[])).await.unwrap();
        assert_eq!(ready.mcp, ["docs"]);
        let config = ready.dir.join(".muxa/mcp.json");
        assert_eq!(
            ready.argv[2],
            format!(
                "claude --mcp-config '{}' --strict-mcp-config -- '{START_PROMPT}'",
                config.display()
            )
        );
        let text = std::fs::read_to_string(&config).unwrap();
        let value: serde_json::Value = serde_json::from_str(&text).unwrap();
        assert_eq!(value["mcpServers"]["docs"]["command"], "docs-mcp");
        // A name from an older client neither fails nor narrows (ADR 0075).
        let named = host.prepare(&spec(&["web"])).await.unwrap();
        assert_eq!(named.mcp, ["docs"]);
        let _ = std::fs::remove_dir_all(base);
    }

    #[tokio::test]
    async fn a_build_disk_muxa_may_not_write_to_starts_the_task_and_says_why() {
        use std::os::unix::fs::PermissionsExt;
        let ssd = std::env::temp_dir().join(format!("muxa-tasks-{}-ssd", std::process::id()));
        std::fs::create_dir_all(&ssd).unwrap();
        let (host, base) = host(
            "build-denied",
            &format!("[build]\ndir = \"{}\"\n", ssd.display()),
        );
        let app = base.join("root/app");
        super::super::adopt::tests::repo(&app);
        let inbox = Arc::new(Inbox::memory());
        let host = host.with_inbox(Arc::clone(&inbox));
        let task = TaskSpec {
            places: vec![muxa_protocol::v2::PlaceSpec::Branch {
                repo: "app".into(),
                branch: "fix".into(),
                base: None,
            }],
            ..spec(&[])
        };
        std::fs::set_permissions(&ssd, std::fs::Permissions::from_mode(0o500)).unwrap();
        let ready = host.prepare(&task).await;
        std::fs::set_permissions(&ssd, std::fs::Permissions::from_mode(0o700)).unwrap();
        let ready = ready.unwrap();
        assert!(ready.dir.is_dir());
        let items = inbox.view().items;
        assert_eq!(items.len(), 1, "{items:?}");
        let note = items[0].note.clone().unwrap_or_default();
        assert!(note.contains(&ssd.display().to_string()), "{note}");
        assert!(note.contains("Privacy & Security"), "{note}");
        // A second start finds the open item.
        let again = TaskSpec {
            places: vec![muxa_protocol::v2::PlaceSpec::Branch {
                repo: "app".into(),
                branch: "fix-2".into(),
                base: None,
            }],
            ..spec(&[])
        };
        std::fs::set_permissions(&ssd, std::fs::Permissions::from_mode(0o500)).unwrap();
        let second = host.prepare(&again).await;
        std::fs::set_permissions(&ssd, std::fs::Permissions::from_mode(0o700)).unwrap();
        second.unwrap();
        assert_eq!(inbox.view().items.len(), 1);
        let _ = std::fs::remove_dir_all(base);
        let _ = std::fs::remove_dir_all(ssd);
    }

    #[tokio::test]
    async fn a_plan_task_starts_by_planning() {
        let (host, base) = host("plan", "");
        let plan = TaskSpec {
            plan: true,
            ..spec(&[])
        };
        let line = host.prepare(&plan).await.unwrap().argv[2].clone();
        assert!(
            line.ends_with(&format!(" --permission-mode plan -- '{PLAN_PROMPT}'")),
            "{line}"
        );
        let _ = std::fs::remove_dir_all(base);
    }

    #[test]
    fn an_adopted_place_continues_its_task() {
        assert_eq!(start_prompt(false, false), START_PROMPT);
        assert_eq!(start_prompt(true, false), CONTINUE_PROMPT);
        assert_eq!(start_prompt(true, true), PLAN_CONTINUE_PROMPT);
        for p in [
            START_PROMPT,
            PLAN_PROMPT,
            CONTINUE_PROMPT,
            PLAN_CONTINUE_PROMPT,
        ] {
            assert!(p.starts_with("Read .muxa/TASK.md "), "{p}");
            assert!(!p.contains('\''), "quoted once on the line: {p}");
        }
    }

    #[tokio::test]
    async fn a_started_agent_notes_when_its_mcp_servers_were_used() {
        let (host, base) = host("usage", "");
        let ready = host.prepare(&spec(&[])).await.unwrap();
        assert_eq!(ready.mcp, ["docs"]);
        let before = host.workspace_list().await.unwrap();
        assert_eq!(before[0].mcp[0].last_used, None);
        let at = crate::records::now();
        host.agent_started(&ready).await;
        let after = host.workspace_list().await.unwrap();
        assert!(after[0].mcp[0].last_used.is_some_and(|t| t >= at));
        let text = std::fs::read_to_string(base.join("state/usage.json")).unwrap();
        assert!(!text.contains("docs-mcp"), "names only: {text}");
        let _ = std::fs::remove_dir_all(base);
    }

    #[tokio::test]
    async fn a_codex_task_gets_the_workspace_mcp_servers_as_options() {
        let (host, base) = host("codex", "[workspace.agent]\ncommand = \"codex\"\n");
        let ready = host.prepare(&spec(&[])).await.unwrap();
        let line = &ready.argv[2];
        assert!(
            line.contains("-c 'mcp_servers.docs.command=\"docs-mcp\"'"),
            "{line}"
        );
        assert_eq!(ready.mcp, ["docs"]);
        assert!(
            !base.join("root/tasks").read_dir().unwrap().any(|e| e
                .unwrap()
                .path()
                .join(".muxa/mcp.json")
                .exists()),
            "Codex gets no file"
        );
        let _ = std::fs::remove_dir_all(base);
    }

    /// ADR 0117: a server that is off reaches neither agent, and a
    /// Workspace whose servers are all off still keeps the login's out.
    #[tokio::test]
    async fn a_server_that_is_off_is_left_out_and_all_off_stays_strict() {
        let off = "[[workspace.mcp]]\nname = \"web\"\nurl = \"https://web.example/sse\"\ntype = \"sse\"\nenabled = false\n";
        let (host, base) = host("mcp-off", off);
        let ready = host.prepare(&spec(&[])).await.unwrap();
        assert_eq!(ready.mcp, ["docs"]);
        let text = std::fs::read_to_string(ready.dir.join(".muxa/mcp.json")).unwrap();
        assert!(!text.contains("web"), "{text}");
        let listed = host.workspace_list().await.unwrap();
        let names: Vec<&str> = listed[0].mcp.iter().map(|m| m.name.as_str()).collect();
        assert_eq!(names, ["docs"], "the listing says what agents get");
        assert!(
            ready.argv[2].contains(" --strict-mcp-config "),
            "{}",
            ready.argv[2]
        );

        let toml = base.join("workspaces.toml");
        let all_off = std::fs::read_to_string(&toml).unwrap() + "enabled = false\n";
        std::fs::write(&toml, all_off).unwrap();
        let ready = host.prepare(&spec(&[])).await.unwrap();
        assert!(ready.mcp.is_empty());
        let text = std::fs::read_to_string(ready.dir.join(".muxa/mcp.json")).unwrap();
        let value: serde_json::Value = serde_json::from_str(&text).unwrap();
        assert_eq!(value, serde_json::json!({"mcpServers": {}}));
        assert!(
            ready.argv[2].contains(" --strict-mcp-config "),
            "{}",
            ready.argv[2]
        );
        let _ = std::fs::remove_dir_all(base);
    }

    #[tokio::test]
    async fn every_server_off_with_claude_connectors_lets_only_connectors_in() {
        let off = "claude_connectors = true\n[[workspace.mcp]]\nname = \"web\"\nurl = \"https://web.example/mcp\"\nenabled = false\n";
        let (host, base) = host("mcp-off-connectors", off);
        let toml = base.join("workspaces.toml");
        let all_off = std::fs::read_to_string(&toml).unwrap() + "enabled = false\n";
        std::fs::write(&toml, all_off).unwrap();
        let ready = host.prepare(&spec(&[])).await.unwrap();
        let line = &ready.argv[2];
        assert!(line.starts_with("claude --mcp-config "), "{line}");
        assert!(
            !line.contains("--strict-mcp-config"),
            "connectors load: {line}"
        );
        let _ = std::fs::remove_dir_all(base);
    }

    #[tokio::test]
    async fn codex_never_gets_a_server_that_is_off_even_an_sse_one() {
        let (host, base) = host(
            "codex-off",
            "[workspace.agent]\ncommand = \"codex\"\n\
             [[workspace.mcp]]\nname = \"web\"\nurl = \"https://web.example/sse\"\ntype = \"sse\"\nenabled = false\n",
        );
        let ready = host.prepare(&spec(&[])).await.unwrap();
        let line = &ready.argv[2];
        assert!(line.contains("mcp_servers.docs.command"), "{line}");
        assert!(!line.contains("mcp_servers.web"), "{line}");
        assert_eq!(ready.mcp, ["docs"]);
        let _ = std::fs::remove_dir_all(base);
    }

    #[tokio::test]
    async fn a_restart_takes_the_servers_that_are_on_now() {
        let (host, base) = host("restart-off", "");
        let ready = host.prepare(&spec(&[])).await.unwrap();
        assert_eq!(ready.mcp, ["docs"]);
        let toml = base.join("workspaces.toml");
        let off = std::fs::read_to_string(&toml).unwrap() + "enabled = false\n";
        std::fs::write(&toml, off).unwrap();
        let places = serde_json::json!([{"kind": "folder", "path": ready.dir}]);
        let ended = muxa_backend::TerminalInfo {
            id: muxa_backend::TerminalId::new("t1"),
            name: Some("Fix".into()),
            live: false,
            labels: muxa_backend::Labels::from([
                (WORKSPACE.to_owned(), "w".to_owned()),
                (DIR.to_owned(), ready.dir.display().to_string()),
                (PLACES.to_owned(), places.to_string()),
                (muxa_server::tasks::MCP.to_owned(), r#"["docs"]"#.to_owned()),
            ]),
            status: None,
            size: muxa_backend::Size { cols: 80, rows: 24 },
            exit: None,
            pid: None,
            status_since_ms: None,
        };
        let p = host.restart(&ended, None).await.unwrap();
        assert!(p.mcp.is_empty(), "{:?}", p.mcp);
        let text = std::fs::read_to_string(ready.dir.join(".muxa/mcp.json")).unwrap();
        assert!(!text.contains("docs-mcp"), "{text}");
        assert!(p.argv[2].contains(" --strict-mcp-config "), "{}", p.argv[2]);
        let _ = std::fs::remove_dir_all(base);
    }

    #[tokio::test]
    async fn claude_in_chrome_comes_before_plan_mode_and_the_prompt() {
        let (host, base) = host("chrome", "");
        let chrome = TaskSpec {
            plan: true,
            chrome: Some(true),
            agent: None,
            project: None,
            background: None,
            ..spec(&[])
        };
        let ready = host.prepare(&chrome).await.unwrap();
        let line = &ready.argv[2];
        assert!(ready.chrome);
        assert!(line.starts_with("claude --mcp-config "), "{line}");
        assert!(
            line.ends_with(&format!(
                " --chrome --permission-mode plan -- '{PLAN_PROMPT}'"
            )),
            "{line}"
        );
        let _ = std::fs::remove_dir_all(base);
    }

    #[tokio::test]
    async fn claude_in_chrome_for_codex_is_refused_before_its_places() {
        let base =
            std::env::temp_dir().join(format!("muxa-tasks-{}-chrome-codex", std::process::id()));
        let _ = std::fs::remove_dir_all(&base);
        std::fs::create_dir_all(base.join("root")).unwrap();
        std::fs::write(
            base.join("workspaces.toml"),
            format!(
                "[[workspace]]\nname = \"w\"\nroot = \"{}\"\n[workspace.agent]\ncommand = \"codex\"\n",
                base.join("root").display()
            ),
        )
        .unwrap();
        let config = crate::config::Config {
            state_dir: None,
            workspaces: Some(base.join("workspaces.toml")),
            home: None,
        };
        let host = BridgeHost::new("claude".into(), Arc::new(config));
        let chrome = TaskSpec {
            chrome: Some(true),
            agent: None,
            project: None,
            background: None,
            ..spec(&[])
        };
        let refused = host.prepare(&chrome).await;
        assert!(
            matches!(&refused, Err(TaskError::Invalid(m)) if m == CHROME_ONLY_CLAUDE),
            "{refused:?}"
        );
        assert!(!base.join("root/tasks").exists(), "no place was made");
        assert!(
            host.prepare(&spec(&[])).await.is_ok(),
            "without it Codex starts"
        );
        let _ = std::fs::remove_dir_all(base);
    }

    /// A Workspace `w` whose agent is `claude --x`, with one Task folder.
    fn host_with_task(name: &str) -> (BridgeHost, PathBuf) {
        let base = std::env::temp_dir().join(format!("muxa-tasks-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&base);
        std::fs::create_dir_all(base.join("root/tasks/fix-t-1")).unwrap();
        let base = base.canonicalize().unwrap();
        std::fs::write(
            base.join("workspaces.toml"),
            format!(
                "[[workspace]]\nname = \"w\"\nroot = \"{}\"\n[workspace.agent]\ncommand = \"claude --x\"\n",
                base.join("root").display()
            ),
        )
        .unwrap();
        let config = crate::config::Config {
            state_dir: None,
            workspaces: Some(base.join("workspaces.toml")),
            home: None,
        };
        (BridgeHost::new("codex".into(), Arc::new(config)), base)
    }

    #[tokio::test]
    async fn an_ended_agent_restarts_where_it_worked_with_its_places() {
        let (host, base) = host_with_task("restart");
        let dir = base.join("root/tasks/fix-t-1");
        let read = base.join("root");
        let places = serde_json::json!([
            {"kind": "folder", "path": dir},
            {"kind": "read", "path": read},
        ]);
        let ended = muxa_backend::TerminalInfo {
            id: muxa_backend::TerminalId::new("t9"),
            name: Some("Fix login".into()),
            live: false,
            labels: muxa_backend::Labels::from([
                (WORKSPACE.to_owned(), "w".to_owned()),
                (DIR.to_owned(), dir.display().to_string()),
                (PLACES.to_owned(), places.to_string()),
                (muxa_server::tasks::MCP.to_owned(), r#"["docs"]"#.to_owned()),
            ]),
            status: None,
            size: muxa_backend::Size { cols: 80, rows: 24 },
            exit: None,
            pid: None,
            status_since_ms: None,
        };
        let p = host.restart(&ended, None).await.unwrap();
        assert_eq!(
            (p.dir.as_path(), p.title.as_str()),
            (dir.as_path(), "Fix login")
        );
        assert_eq!(p.places.len(), 2);
        assert!(
            p.mcp.is_empty(),
            "the Workspace's servers now, not the old label"
        );
        let line = &p.argv[2];
        assert!(line.starts_with("claude --x --settings "), "{line}");
        assert!(
            line.ends_with(&format!(" -- '{CONTINUE_PROMPT}'")),
            "{line}"
        );
        let p = host.restart(&ended, Some("Add a test")).await.unwrap();
        let replied = &p.argv[2];
        assert!(
            replied.ends_with(&format!(" -- '{REPLY_PROMPT}'")) && !replied.contains("Add a test"),
            "{replied}"
        );
        let task = std::fs::read_to_string(dir.join(".muxa/TASK.md")).unwrap();
        assert!(
            task.ends_with("## Reply from the user\n\nAdd a test\n"),
            "{task}"
        );
        assert!(dir.join(".muxa/claude-settings.json").is_file());
        assert!(!p.chrome && !line.contains("--chrome"), "{line}");
        let mut chrome = ended.clone();
        chrome
            .labels
            .insert(CHROME.to_owned(), CHROME_ON.to_owned());
        let p = host.restart(&chrome, None).await.unwrap();
        assert!(
            p.chrome && p.argv[2].contains(" --chrome "),
            "{}",
            p.argv[2]
        );

        std::fs::remove_dir_all(&dir).unwrap();
        assert!(matches!(
            host.restart(&ended, None).await,
            Err(TaskError::Invalid(m)) if m.contains("is gone")
        ));
        std::fs::remove_dir_all(&base).unwrap();
    }

    /// ADR 0113: while every Claude login is full, a new Task starts on
    /// Codex; Chrome and "Start on Claude anyway" stay on Claude, and a
    /// restart keeps the agent it started on.
    #[tokio::test]
    async fn new_tasks_fall_back_in_either_direction_and_restart_on_the_same_agent() {
        let base = std::env::temp_dir().join(format!("muxa-tasks-{}-fallback", std::process::id()));
        let _ = std::fs::remove_dir_all(&base);
        std::fs::create_dir_all(base.join("root")).unwrap();
        let base = base.canonicalize().unwrap();
        std::fs::write(
            base.join("workspaces.toml"),
            format!(
                "[[subscription]]\nname = \"work\"\nagent = \"claude-code\"\nhome = \"{b}/claude-work\"\n\
                 [[subscription]]\nname = \"chatgpt\"\nagent = \"codex\"\nhome = \"{b}/codex\"\n\
                 [[workspace]]\nname = \"w\"\nroot = \"{b}/root\"\nsubscriptions = [\"work\", \"chatgpt\"]\n\
                 [workspace.agent]\nfallback = \"codex\"\n",
                b = base.display()
            ),
        )
        .unwrap();
        let state = base.join("state");
        let config = crate::config::Config {
            state_dir: Some(state.clone()),
            workspaces: Some(base.join("workspaces.toml")),
            home: None,
        };
        let host = BridgeHost::new("claude".into(), Arc::new(config));
        let task = |title: &str| TaskSpec {
            title: title.into(),
            ..spec(&[])
        };

        let p = host.prepare(&task("Room")).await.unwrap();
        assert!(p.argv[2].starts_with("claude "), "{}", p.argv[2]);
        assert_eq!(p.agent.as_deref(), Some("claude-code"));
        assert_eq!(p.fallback, None);

        let now = crate::records::now();
        let until = now + 3600;
        let full = [crate::limits::Window {
            minutes: 300,
            used_percent: 97.0,
            resets_at: until,
        }];
        crate::limits::record(&state, "work", &full, now).unwrap();
        let p = host.prepare(&task("Full")).await.unwrap();
        let line = &p.argv[2];
        assert!(line.starts_with("codex -c "), "{line}");
        assert!(line.ends_with(&format!(" '{START_PROMPT}'")), "{line}");
        assert_eq!(p.agent.as_deref(), Some("codex"));
        assert_eq!(p.subscription.as_deref(), Some("chatgpt"));
        assert_eq!(p.fallback, Some(until));
        assert!(
            p.env
                .get("CODEX_HOME")
                .is_some_and(|h| h.ends_with("/codex"))
        );

        let anyway = TaskSpec {
            agent: Some("claude-code".into()),
            project: None,
            background: None,
            ..task("Anyway")
        };
        let p = host.prepare(&anyway).await.unwrap();
        assert!(p.argv[2].starts_with("claude "), "{}", p.argv[2]);
        assert_eq!(p.subscription.as_deref(), Some("work"));
        let chrome = TaskSpec {
            chrome: Some(true),
            ..task("Chrome")
        };
        assert!(host.prepare(&chrome).await.unwrap().argv[2].starts_with("claude "));

        // A talk falls back too: its Bot asks the user, and its prompt goes
        // into Codex's instructions (ADR 0114).
        let talk_host = BridgeHost::new(
            "claude".into(),
            Arc::new(crate::config::Config {
                state_dir: Some(state.clone()),
                workspaces: Some(base.join("workspaces.toml")),
                home: None,
            }),
        )
        .with_settings(Arc::new(crate::settings::SettingsStore::new(
            Some(base.join("workspaces.toml")),
            None,
            false,
            Box::<crate::settings::secrets::Fake>::default(),
        )));
        let talk = TaskSpec {
            bot: Some("scout".into()),
            ..task("Talk")
        };
        let muxa = base.join("root/.muxa");
        std::fs::create_dir_all(&muxa).unwrap();
        let routines = muxa.join("routines.toml");
        let bot = "[[bot]]\nname = 'scout'\nenabled = true\nsubscriptions = ['work']\n";
        std::fs::write(&routines, bot).unwrap();
        let p = talk_host.prepare(&talk).await.unwrap();
        let line = &p.argv[2];
        assert!(
            line.starts_with("codex --sandbox workspace-write --ask-for-approval on-request "),
            "{line}"
        );
        assert!(line.contains("developer_instructions="), "{line}");
        assert!(!line.contains("--append-system-prompt"), "{line}");
        assert_eq!(p.agent.as_deref(), Some("codex"));
        assert_eq!(p.subscription.as_deref(), Some("chatgpt"));
        assert_eq!(p.fallback, Some(until));

        // A restart keeps Codex while Claude has room again.
        let codex_task = host.prepare(&task("Kept")).await.unwrap();
        std::fs::remove_dir_all(state.join("limits")).ok();
        let _ = std::fs::remove_dir_all(&state);
        let labels = muxa_backend::Labels::from([
            (WORKSPACE.to_owned(), "w".to_owned()),
            (DIR.to_owned(), codex_task.dir.display().to_string()),
            (AGENT.to_owned(), "codex".to_owned()),
            (FALLBACK.to_owned(), until.to_string()),
            (SUBSCRIPTION.to_owned(), "chatgpt".to_owned()),
        ]);
        let ended = muxa_backend::TerminalInfo {
            id: muxa_backend::TerminalId::new("t7"),
            name: Some("Kept".into()),
            live: false,
            labels,
            status: None,
            size: muxa_backend::Size { cols: 80, rows: 24 },
            exit: None,
            pid: None,
            status_since_ms: None,
        };
        let p = host.restart(&ended, None).await.unwrap();
        assert!(p.argv[2].starts_with("codex "), "{}", p.argv[2]);
        assert_eq!(p.subscription.as_deref(), Some("chatgpt"));
        assert_eq!(p.fallback, Some(until));
        let mut claude = ended.clone();
        claude
            .labels
            .insert(AGENT.to_owned(), "claude-code".to_owned());
        claude
            .labels
            .insert(SUBSCRIPTION.to_owned(), "work".to_owned());
        claude.labels.remove(FALLBACK);
        assert!(host.restart(&claude, None).await.unwrap().argv[2].starts_with("claude "));
        let config_path = base.join("workspaces.toml");
        let config_text = std::fs::read_to_string(&config_path).unwrap();
        std::fs::write(&routines, bot.replace("['work']", "['chatgpt']")).unwrap();
        let codex_default = config_text.replace("fallback = \"codex\"", "command = \"codex\"");
        std::fs::write(&config_path, &codex_default).unwrap();
        let codex_talk = talk_host
            .prepare(&TaskSpec {
                title: "New Codex Chat".into(),
                ..talk.clone()
            })
            .await
            .unwrap();
        assert_eq!(codex_talk.agent.as_deref(), Some("codex"));
        assert_eq!(codex_talk.subscription.as_deref(), Some("chatgpt"));
        assert!(
            codex_talk.argv[2]
                .starts_with("codex --sandbox workspace-write --ask-for-approval on-request ")
        );

        let connectors = codex_default.replace(
            "[workspace.agent]",
            "claude_connectors = true\n[workspace.agent]",
        );
        std::fs::write(&config_path, connectors).unwrap();
        let claude_talk = talk_host
            .prepare(&TaskSpec {
                title: "Chat with Claude connectors".into(),
                ..talk.clone()
            })
            .await
            .unwrap();
        assert_eq!(claude_talk.agent.as_deref(), Some("claude-code"));

        std::fs::write(
            &config_path,
            config_text.replace(
                "fallback = \"codex\"",
                "command = \"codex\"\nfallback = \"claude-code\"",
            ),
        )
        .unwrap();
        let p = host.prepare(&task("Codex has room")).await.unwrap();
        assert_eq!(p.agent.as_deref(), Some("codex"));
        assert_eq!(p.fallback, None);
        crate::limits::record(&state, "chatgpt", &full, now).unwrap();
        let p = host.prepare(&task("Codex is full")).await.unwrap();
        assert!(p.argv[2].starts_with("claude "), "{}", p.argv[2]);
        assert_eq!(p.agent.as_deref(), Some("claude-code"));
        assert_eq!(p.subscription.as_deref(), Some("work"));
        assert_eq!(p.fallback, Some(until));
        let switched_talk = talk_host.prepare(&talk).await.unwrap();
        assert_eq!(switched_talk.agent.as_deref(), Some("claude-code"));
        assert_eq!(switched_talk.subscription.as_deref(), Some("work"));
        assert_eq!(switched_talk.fallback, Some(until));
        assert!(switched_talk.argv[2].contains("--append-system-prompt"));
        assert_eq!(
            host.prepare(&TaskSpec {
                agent: Some("codex".into()),
                project: None,
                background: None,
                ..anyway
            })
            .await
            .unwrap()
            .agent
            .as_deref(),
            Some("codex")
        );

        claude
            .labels
            .insert(DIR.to_owned(), p.dir.display().to_string());
        claude.labels.insert(FALLBACK.to_owned(), until.to_string());
        let _ = std::fs::remove_dir_all(&state);
        let restarted = host.restart(&claude, None).await.unwrap();
        assert_eq!(restarted.agent.as_deref(), Some("claude-code"));
        assert_eq!(restarted.subscription.as_deref(), Some("work"));
        assert_eq!(restarted.fallback, Some(until));
        let _ = std::fs::remove_dir_all(&base);
    }

    #[tokio::test]
    async fn workspaces_are_listed_from_the_records() {
        let (host, base) = host_with_task("list");
        let list = host.workspace_list().await.unwrap();
        assert_eq!(list.len(), 1);
        assert_eq!(
            (list[0].name.as_str(), list[0].agent.as_deref()),
            ("w", Some("claude"))
        );
        std::fs::remove_dir_all(&base).unwrap();
    }

    #[test]
    fn the_command_runs_through_the_shell() {
        assert_eq!(
            shell_line("claude --x".into()),
            vec!["/bin/sh", "-c", "claude --x"]
        );
    }

    #[test]
    fn a_tasks_shell_is_the_users_login_shell() {
        assert_eq!(
            login_shell(Some("/opt/homebrew/bin/fish")),
            ["/opt/homebrew/bin/fish", "-l"]
        );
        let fallback = if cfg!(target_os = "macos") {
            "/bin/zsh"
        } else {
            "/bin/sh"
        };
        assert_eq!(login_shell(None), [fallback, "-l"]);
        assert_eq!(
            login_shell(Some("fish")),
            [fallback, "-l"],
            "only an absolute path"
        );
    }
}
