//! The editable view of the settings files, as written in them (ADR 0074).
//! It reads the files leniently, so a file the loader refuses still shows,
//! with the reason. Env values and secrets never enter the view.

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};

use muxa_protocol::settings::{
    BotRules, BotSpec, ConnectionSpec, EnvKey, FoundLogin, McpSpec, MemoryVersion, ProjectSpec,
    RoutineSpec, SettingsAgent, SettingsAssistant, SettingsBot, SettingsBuild, SettingsConnection,
    SettingsLoop, SettingsRoutine, SettingsWorkspace, SubscriptionSpec, WorkerSpec,
};
use muxa_protocol::v2::LoopChecks;
use serde::Deserialize;

use super::files::{self, Revision};
use super::secrets::Secrets;
use crate::records::bots::{BOTS_DIR, KEEP_MEMORIES, MAX_MEMORY, MAX_SOUL, MEMORY_FILE, SOUL_FILE};
use crate::records::routines::{MAX_INSTRUCTIONS, ROUTINES_FILE, WORKSPACE_DIR};
use crate::records::workspaces::expand;

#[derive(Deserialize, Default)]
pub struct FileConfig {
    #[serde(default)]
    pub workspace: Vec<FileWorkspace>,
    #[serde(default)]
    pub worker: Vec<WorkerSpec>,
    pub assistant: Option<toml::Value>,
    #[serde(default)]
    pub subscription: Vec<SubscriptionSpec>,
    pub build: Option<FileBuild>,
    pub library: Option<super::library::FileLibrary>,
}

/// `[build]` as written (ADR 0102).
#[derive(Deserialize, Default)]
pub struct FileBuild {
    dir: Option<String>,
    drop_after: Option<String>,
    #[serde(default)]
    extra_paths: Vec<String>,
}

#[derive(Deserialize)]
pub struct FileWorkspace {
    pub name: String,
    pub root: String,
    #[serde(default)]
    repos: Vec<String>,
    #[serde(default)]
    hidden_repos: Vec<String>,
    park_after: Option<String>,
    agent: Option<FileAgent>,
    #[serde(rename = "loop")]
    task_loop: Option<FileLoop>,
    routines: Option<FileGate>,
    #[serde(default)]
    connection: Vec<ConnectionSpec>,
    #[serde(default)]
    mcp: Vec<McpSpec>,
    #[serde(default)]
    project: Vec<ProjectSpec>,
    #[serde(default)]
    claude_connectors: bool,
    #[serde(default)]
    bots: FileBotRules,
    #[serde(default)]
    subscriptions: Vec<String>,
    switch_subscriptions: Option<bool>,
    library: Option<String>,
    /// A boolean; a table is the removed assistant's (ADR 0066).
    memory: Option<toml::Value>,
}

impl FileWorkspace {
    /// The agents whose login this Workspace's env names, by its variable
    /// (ADR 0016); none once it lists subscriptions. The values stay here.
    pub fn env_logins(&self) -> Vec<&'static str> {
        if !self.subscriptions.is_empty() {
            return Vec::new();
        }
        let env = self.agent.as_ref().map(|a| &a.env);
        [
            (crate::agents::claude::DIR_ENV, "claude-code"),
            (crate::agents::codex::DIR_ENV, "codex"),
        ]
        .into_iter()
        .filter(|(key, _)| env.is_some_and(|e| e.contains_key(*key)))
        .map(|(_, agent)| agent)
        .collect()
    }
}

/// Logins on the host that are no subscription yet (ADR 0103 §7): the
/// default folders that exist, and each Workspace's env login. Blocking.
pub fn found_logins(config: &FileConfig, home: Option<&Path>) -> Vec<FoundLogin> {
    let taken = |raw: &str| {
        config
            .subscription
            .iter()
            .any(|s| s.home == raw || (expand(&s.home, home).ok() == expand(raw, home).ok()))
    };
    let mut found: Vec<FoundLogin> = [("claude-code", "~/.claude"), ("codex", "~/.codex")]
        .into_iter()
        .filter(|(_, raw)| !taken(raw))
        .filter(|(_, raw)| expand(raw, home).is_ok_and(|p| p.is_dir()))
        .map(|(agent, raw)| FoundLogin {
            agent: agent.to_owned(),
            home: Some(raw.to_owned()),
            workspace: None,
        })
        .collect();
    for w in &config.workspace {
        found.extend(w.env_logins().into_iter().map(|agent| FoundLogin {
            agent: agent.to_owned(),
            home: None,
            workspace: Some(w.name.clone()),
        }));
    }
    found
}

/// `[workspace.bots]`; with no `allow` the Bots get the defaults (ADR 0090),
/// which Settings shows so the user can change them.
#[derive(Deserialize, Default)]
struct FileBotRules {
    allow: Option<Vec<String>>,
    #[serde(default)]
    deny: Vec<String>,
}

#[derive(Deserialize)]
struct FileAgent {
    command: Option<String>,
    fallback: Option<String>,
    fallback_command: Option<String>,
    /// Values are read only to be dropped.
    #[serde(default)]
    env: BTreeMap<String, toml::Value>,
}

#[derive(Deserialize)]
struct FileLoop {
    checks: LoopChecks,
}

#[derive(Deserialize)]
struct FileGate {
    #[serde(default)]
    enabled: bool,
    #[serde(default)]
    direct_writes: bool,
}

#[derive(Deserialize, Default)]
struct FileRoutines {
    #[serde(default)]
    routine: Vec<FileRoutine>,
    #[serde(default)]
    bot: Vec<BotSpec>,
}

#[derive(Deserialize)]
struct FileRoutine {
    name: String,
    at: Option<String>,
    schedule: Option<String>,
    timezone: Option<String>,
    worker: Option<String>,
    instructions: String,
    project: Option<String>,
    #[serde(default)]
    enabled: bool,
    output: Option<FileOutput>,
    bot: Option<String>,
    #[serde(default)]
    read_only: bool,
    on: Option<String>,
}

#[derive(Deserialize)]
struct FileOutput {
    items: Option<u32>,
    #[serde(default)]
    direct_writes: bool,
    category: Option<String>,
}

impl FileWorkspace {
    /// `<root>/.muxa`, `~/` expanded, not resolved.
    pub fn muxa_dir(&self, home: Option<&Path>) -> Option<PathBuf> {
        expand(&self.root, home).ok().map(|r| r.join(WORKSPACE_DIR))
    }
}

/// `workspaces.toml` as written; an empty config when it cannot be read.
pub fn parse_config(text: &str) -> Result<FileConfig, String> {
    toml::from_str(text).map_err(|e| format!("workspaces.toml: {}", e.message()))
}

/// The routines file of a Workspace, read for the view and the revision.
pub struct RoutinesFile {
    pub path: PathBuf,
    pub bytes: Option<Vec<u8>>,
}

pub fn read_routines(dir: &Path) -> Result<RoutinesFile, files::FileError> {
    let path = dir.join(ROUTINES_FILE);
    let bytes = files::read(&path)?;
    Ok(RoutinesFile { path, bytes })
}

/// The instruction file's text, when it stays inside `dir` and fits.
fn instructions_text(dir: &Path, rel: &str) -> Option<String> {
    text_in(dir, rel, MAX_INSTRUCTIONS)
}

/// A file's text under `dir`, when it stays inside and fits.
fn text_in(dir: &Path, rel: &str, max: usize) -> Option<String> {
    let real_dir = dir.canonicalize().ok()?;
    let real = dir.join(rel).canonicalize().ok()?;
    if !real.starts_with(&real_dir) || !real.is_file() {
        return None;
    }
    let bytes = files::read(&real).ok()??;
    if bytes.len() > max || bytes.contains(&0) {
        return None;
    }
    String::from_utf8(bytes).ok()
}

/// A Bot file's text: empty when it does not exist yet.
fn bot_text(dir: &Path, rel: &str, max: usize) -> Option<String> {
    if dir.join(rel).symlink_metadata().is_err() {
        return Some(String::new());
    }
    text_in(dir, rel, max)
}

/// `[assistant]` as written, and its Soul and Memory beside the file. The
/// Soul counts in the revision; the Memory does not.
pub fn assistant(
    raw: Option<&toml::Value>,
    config: &Path,
    revision: &mut Revision,
) -> SettingsAssistant {
    let table = raw.and_then(toml::Value::as_table);
    let get = |k: &str| table.and_then(|t| t.get(k));
    let files = crate::records::assistant::files(config);
    let text = |file: &str, max: usize| files.as_ref().and_then(|f| f.read(file, max).ok());
    if let Some(f) = &files {
        let soul = f.folder.join(SOUL_FILE);
        revision.add(&soul, files::read(&soul).ok().flatten().as_deref());
    }
    SettingsAssistant {
        enabled: get("enabled")
            .and_then(toml::Value::as_bool)
            .unwrap_or(false),
        worker: get("worker")
            .and_then(toml::Value::as_str)
            .map(str::to_owned),
        soul_text: text(SOUL_FILE, MAX_SOUL),
        memory_text: text(MEMORY_FILE, MAX_MEMORY),
        subscriptions: get("subscriptions")
            .and_then(toml::Value::as_array)
            .map(|a| {
                a.iter()
                    .filter_map(toml::Value::as_str)
                    .map(str::to_owned)
                    .collect()
            })
            .unwrap_or_default(),
    }
}

/// The Bots of a routines file. The Soul counts in the revision; the
/// Memory does not, because runs write it.
fn bots(raw: Vec<BotSpec>, dir: &Path, revision: &mut Revision) -> Vec<SettingsBot> {
    raw.into_iter()
        .map(|spec| {
            let folder = format!("{BOTS_DIR}/{}", spec.name);
            let soul = format!("{folder}/{SOUL_FILE}");
            let path = dir.join(&soul);
            revision.add(&path, files::read(&path).ok().flatten().as_deref());
            let memory_history: Vec<MemoryVersion> = (1..=KEEP_MEMORIES)
                .map_while(|n| {
                    let path = dir.join(format!("{folder}/history/memory-{n}.md"));
                    let at = std::fs::metadata(&path)
                        .ok()
                        .filter(|m| m.is_file())?
                        .modified()
                        .ok()?;
                    let at = at.duration_since(std::time::UNIX_EPOCH).ok()?.as_secs();
                    Some(MemoryVersion {
                        version: u32::try_from(n).ok()?,
                        at: i64::try_from(at).ok()?,
                    })
                })
                .collect();
            let memory_versions = memory_history.len();
            SettingsBot {
                soul_text: bot_text(dir, &soul, MAX_SOUL),
                memory_text: bot_text(dir, &format!("{folder}/{MEMORY_FILE}"), MAX_MEMORY),
                memory_versions: u32::try_from(memory_versions).unwrap_or(0),
                memory_history,
                spec,
            }
        })
        .collect()
}

/// The Routines in a routines file's text, and why they cannot be shown.
fn routines(
    file: &RoutinesFile,
    dir: &Path,
    revision: &mut Revision,
) -> (Vec<SettingsRoutine>, Vec<SettingsBot>, Option<String>) {
    let Some(bytes) = &file.bytes else {
        return (Vec::new(), Vec::new(), None);
    };
    let parsed = std::str::from_utf8(bytes)
        .map_err(|_| "is not UTF-8".to_owned())
        .and_then(|t| toml::from_str::<FileRoutines>(t).map_err(|e| e.message().to_owned()));
    let raw = match parsed {
        Ok(raw) => raw,
        Err(why) => {
            return (
                Vec::new(),
                Vec::new(),
                Some(format!(".muxa/routines.toml: {why}")),
            );
        }
    };
    let bot_list = bots(raw.bot, dir, revision);
    let list = raw
        .routine
        .into_iter()
        .map(|r| {
            let path = dir.join(&r.instructions);
            revision.add(&path, files::read(&path).ok().flatten().as_deref());
            let text = instructions_text(dir, &r.instructions);
            let output = r.output.unwrap_or(FileOutput {
                items: None,
                direct_writes: false,
                category: None,
            });
            SettingsRoutine {
                spec: RoutineSpec {
                    name: r.name,
                    at: r.at,
                    schedule: r.schedule,
                    timezone: r.timezone,
                    worker: r.worker,
                    instructions: r.instructions,
                    project: r.project,
                    enabled: r.enabled,
                    items: output.items,
                    direct_writes: output.direct_writes,
                    category: output.category,
                    bot: r.bot,
                    read_only: r.read_only,
                    on: r.on,
                },
                instructions_text: text,
            }
        })
        .collect();
    (list, bot_list, None)
}

/// One Workspace of the view. `routines_problem` comes from the loader.
pub fn workspace(
    w: FileWorkspace,
    home: Option<&Path>,
    secrets: &dyn Secrets,
    revision: &mut Revision,
) -> SettingsWorkspace {
    let mut problem = None;
    let mut list = Vec::new();
    let mut bot_list = Vec::new();
    if let Some(dir) = w.muxa_dir(home) {
        match read_routines(&dir) {
            Ok(file) => {
                revision.add(&file.path, file.bytes.as_deref());
                (list, bot_list, problem) = routines(&file, &dir, revision);
            }
            Err(e) => problem = Some(e.to_string()),
        }
    }
    let agent = w
        .agent
        .map_or_else(SettingsAgent::default, |a| SettingsAgent {
            command: a.command,
            fallback: a.fallback,
            fallback_command: a.fallback_command,
            env: a
                .env
                .into_keys()
                .map(|key| EnvKey { key, set: true })
                .collect(),
        });
    let connections = w
        .connection
        .into_iter()
        .map(|spec| SettingsConnection {
            secret: secrets.state(&crate::connections::account(&w.name, &spec.name)),
            spec,
        })
        .collect();
    let gate = w.routines.unwrap_or(FileGate {
        enabled: false,
        direct_writes: false,
    });
    let found_repos = found_repos(&w.root, home);
    let bot_rules = BotRules {
        allow: w
            .bots
            .allow
            .unwrap_or_else(crate::records::bots::default_allow),
        deny: w.bots.deny,
    };
    let bots_on_codex = Some(crate::records::bot_codex::view(
        agent.fallback.as_deref() == Some("codex")
            || agent.command.as_ref().is_some_and(|command| {
                crate::launch::is_codex(&crate::records::workers::LaunchCommand::Shell(
                    command.clone(),
                ))
            }),
        w.claude_connectors,
        &bot_rules.allow,
        &bot_rules.deny,
    ));
    SettingsWorkspace {
        found_repos,
        name: w.name,
        root: w.root,
        hidden_repos: w.hidden_repos,
        repos: w.repos,
        park_after: w.park_after,
        agent,
        task_loop: w.task_loop.map(|l| SettingsLoop { checks: l.checks }),
        routines_enabled: gate.enabled,
        direct_writes: gate.direct_writes,
        claude_connectors: w.claude_connectors,
        bot_rules,
        subscriptions: w.subscriptions,
        switch_subscriptions: w.switch_subscriptions.unwrap_or(true),
        connections,
        mcp: w
            .mcp
            .into_iter()
            .map(|m| McpSpec {
                enabled: (!m.is_on()).then_some(false),
                ..m
            })
            .collect(),
        routines: list,
        bots: bot_list,
        routines_problem: problem,
        library: w.library,
        shared_memory: !matches!(w.memory, Some(toml::Value::Boolean(false))),
        bots_on_codex,
        projects: w.project,
    }
}

/// `[build]` as written, and whether its folder is there now. Blocking.
pub fn build(raw: Option<FileBuild>, home: Option<&Path>) -> SettingsBuild {
    let raw = raw.unwrap_or_default();
    let dir_found = raw
        .dir
        .as_deref()
        .and_then(|d| expand(d, home).ok())
        .is_some_and(|d| d.is_dir());
    SettingsBuild {
        dir: raw.dir,
        drop_after: raw.drop_after,
        dir_found,
        extra_paths: raw.extra_paths,
    }
}

/// The repos the scan finds under `root`, as named under it. Blocking.
fn found_repos(root: &str, home: Option<&Path>) -> Vec<String> {
    let Ok(root) = expand(root, home) else {
        return Vec::new();
    };
    let root = root.canonicalize().unwrap_or(root);
    crate::records::repos::discover(&root)
        .iter()
        .filter_map(|r| r.strip_prefix(&root).ok())
        .map(|r| r.to_string_lossy().into_owned())
        .collect()
}
