//! The v2 server on the fake backend at a Unix socket, for client tests in
//! other languages (`make test-apple-v2`). One terminal, `demo`, shows
//! `hello ` and echoes input as `echo:<bytes>`. Its folder's Reader has one
//! document, one changed file and one image, all fixed. A Task Loop with the
//! check `make test` starts and stops, and runs nothing. A Task agent's Chat
//! has one fixed exchange and waits on a permission. `workspaces` lists one
//! fixed Workspace, `Personal`, whose `github` connection the Routine
//! `digest` uses and the live Tasks get by default. Approve closes a Task
//! with no worktree check. Pause keeps paused Tasks in memory, and Resume
//! runs `agent` again in the paused folder. `settings` starts as the fixed view of
//! [`start_settings`], revision `1`, and `settings-update` applies ops in
//! memory (`muxa_server::memory_settings`). A Task gets the agent it asks for
//! as its `muxa.agent` label, and none by default. `host` is a fixed sample with
//! memory pressure past its limit, the live Tasks first and a simulator.
//! `message-image` keeps the names of images and drops their bytes.
//! `welcome` names the host `fake`, with a fixed id (ADR 0109).
//! `host-check` is a fixed report: Claude Code is not logged in, Codex is
//! not installed, and `~/Projects` holds 12 repos.
//!
//! Usage: `fake_server SOCKET [--no-backend]`. It runs until killed. With
//! `--no-backend` it is a host without herdr-core (ADR 0111): `welcome` has
//! no backend and terminal requests fail with `backend`.

use std::path::Path;
use std::sync::Arc;

use muxa_backend::TerminalInfo;
use muxa_backend::absent::Absent;
use muxa_backend::fake::FakeBackend;
use muxa_backend::{Launch, SessionBackend};
use muxa_protocol::ChangeStatus;
use muxa_protocol::settings::{
    Access, ConnectionSpec, EnvKey, McpSpec, ProjectSpec, RoutineSpec, SecretState, Settings,
    SettingsAgent, SettingsBuild, SettingsConnection, SettingsLoop, SettingsOp, SettingsRoutine,
    SettingsWorkspace, SubscriptionSpec, WorkerSpec,
};
use muxa_protocol::v2::{
    ChatUpdate, DiffScope, HostCpu, HostDisk, HostInfo, HostMemory, HostReport, HostSwap,
    LoopChecks, LoopInfo, LoopSpec, Paused, Pressure, ReaderContent, ReaderEntry, ReaderKind,
    ReaderList, UsageGroup, UsageKind, UsedBy, Workspace, WorkspaceAgent, WorkspaceConnection,
    WorkspaceLoop, WorkspaceMcp,
};
use muxa_protocol::v2::{Check, CheckState, Fix, HostCheck, SuggestedRoot};
use muxa_server::memory_settings::MemorySettings;
use muxa_server::threads::{OutputPlace, Threads};
use muxa_server::workspace_bot::WorkspaceBots;
use muxa_server::{
    Config, Host, Inbox, MemoryPaused, PARK, Prepared, ReaderOpen, RoutineList, Services, Sessions,
    TaskError, TaskSpec, serve,
};
use tokio::net::UnixListener;

struct FakeHost {
    settings: MemorySettings,
    paused: MemoryPaused,
    threads: Threads,
    workspace_bots: WorkspaceBots,
    filings: muxa_server::filing::Filings,
    images: std::sync::Mutex<Vec<String>>,
}

impl Host for FakeHost {
    async fn settings(&self) -> Result<Settings, TaskError> {
        Ok(self.settings.view())
    }

    async fn settings_update(
        &self,
        revision: &str,
        ops: Vec<SettingsOp>,
    ) -> Result<Settings, TaskError> {
        self.settings.update(revision, ops)
    }

    async fn prepare(&self, spec: &TaskSpec) -> Result<Prepared, TaskError> {
        let (repo, branch) = spec.branch().unwrap_or(("", &spec.title));
        // An adopted place is the working place as it is.
        let dir = spec
            .existing()
            .map_or_else(|| format!("/work/{branch}"), str::to_owned);
        Ok(Prepared {
            dir: dir.into(),
            workspace: spec.workspace.clone(),
            title: spec.title.clone(),
            repo: Some(repo.into()),
            branch: Some(branch.to_owned()),
            checkout: spec.checkout().map(str::to_owned),
            argv: vec!["agent".into()],
            env: Default::default(),
            places: Vec::new(),
            connections: spec.connections.clone(),
            mcp: spec.mcp.clone(),
            bot: spec.bot.clone(),
            subscription: None,
            chrome: spec.chrome.unwrap_or(false),
            agent: spec.agent.clone(),
            fallback: None,
        })
    }

    /// Runs `agent` again in the ended agent's folder, under its title.
    async fn restart(
        &self,
        ended: &TerminalInfo,
        _reply: Option<&str>,
    ) -> Result<Prepared, TaskError> {
        let label = |k: &str| ended.labels.get(k).cloned();
        Ok(Prepared {
            dir: label("muxa.dir").unwrap_or_default().into(),
            workspace: label("muxa.workspace").unwrap_or_default(),
            title: label("muxa.title").unwrap_or_default(),
            branch: label("muxa.branch"),
            repo: label("muxa.repo").map(Into::into),
            argv: vec!["agent".into()],
            chrome: label("muxa.chrome").is_some(),
            ..Prepared::default()
        })
    }

    fn threads(&self) -> Option<&Threads> {
        Some(&self.threads)
    }

    fn workspace_bots(&self) -> Option<&WorkspaceBots> {
        Some(&self.workspace_bots)
    }

    fn filings(&self) -> Option<&muxa_server::filing::Filings> {
        Some(&self.filings)
    }

    fn takes_images(&self) -> bool {
        true
    }

    /// Keeps the names only.
    async fn keep_image(&self, name: &str, _bytes: Vec<u8>) -> Result<String, TaskError> {
        let mut all = self.images.lock().unwrap();
        let kept = format!("{}-{name}", all.len() + 1);
        all.push(kept.clone());
        Ok(kept)
    }

    async fn place_images(&self, _dir: &Path, images: &[String]) -> Result<(), TaskError> {
        let all = self.images.lock().unwrap();
        match images.iter().find(|i| !all.contains(i)) {
            Some(gone) => Err(TaskError::Invalid(format!(
                "{gone} is no longer on the host"
            ))),
            None => Ok(()),
        }
    }

    async fn paused(&self) -> Vec<Paused> {
        self.paused.list()
    }

    async fn pause_keep(&self, paused: Paused) -> Result<(), TaskError> {
        self.paused.keep(paused, |_| Ok(()))
    }

    async fn pause_drop(&self, id: &str) -> Result<(), TaskError> {
        self.paused.remove(id, |_| Ok(()))
    }

    fn paused_changes(&self) -> Option<tokio::sync::watch::Receiver<u64>> {
        Some(self.paused.changes())
    }

    async fn workspaces(&self) -> Vec<String> {
        vec!["Personal".into()]
    }

    async fn host_check(&self) -> Result<HostCheck, TaskError> {
        let row = |id: &str, state, title: &str, fix: Option<(&str, Option<&str>)>| Check {
            id: id.into(),
            state,
            title: title.into(),
            detail: String::new(),
            fix: fix.map(|(text, command)| Fix {
                text: text.into(),
                command: command.map(Into::into),
            }),
        };
        Ok(HostCheck {
            checks: vec![
                row("daemon", CheckState::Ok, "muxa fake is running", None),
                row("hc", CheckState::Ok, "Terminal engine 0.1.21", None),
                row("git", CheckState::Ok, "git 2.47", None),
                row(
                    "claude",
                    CheckState::Warn,
                    "Claude Code is not logged in",
                    Some(("Run `claude` on this host and log in.", None)),
                ),
                row(
                    "codex",
                    CheckState::Warn,
                    "Codex is not installed",
                    Some(("Install Codex.", Some("npm install -g @openai/codex"))),
                ),
            ],
            suggested_roots: vec![SuggestedRoot {
                path: "~/Projects".into(),
                repos: 12,
            }],
        })
    }

    async fn host_report(
        &self,
        owners: &[muxa_server::owners::UsageOwner],
    ) -> Result<HostReport, TaskError> {
        const GIB: u64 = 1 << 30;
        let mut groups: Vec<UsageGroup> = owners
            .iter()
            .map(|o| UsageGroup {
                kind: o.kind,
                name: o.name.clone(),
                terminal: Some(o.terminal.clone()),
                workspace: o.workspace.clone(),
                cpu: 1.5,
                memory: GIB / 2,
                processes: o.pids.len() as u32,
                idle_since_ms: o.idle_since_ms,
            })
            .collect();
        groups.push(UsageGroup {
            kind: UsageKind::Simulator,
            name: "Simulator".into(),
            terminal: None,
            workspace: None,
            cpu: 1.0,
            memory: 3 * GIB,
            processes: 240,
            idle_since_ms: None,
        });
        Ok(HostReport {
            sampled_ms: 1_795_700_000_000,
            cpu: HostCpu {
                percent: 12.0,
                cores: 10,
            },
            load: [2.1, 2.4, 2.6],
            memory: HostMemory {
                total: 24 * GIB,
                used: 23 * GIB,
                compressed: Some(7 * GIB),
                pressure: Pressure::Warn,
            },
            swap: HostSwap {
                used: 4 * GIB,
                total: 5 * GIB,
            },
            disks: vec![HostDisk {
                name: "system".into(),
                path: "/".into(),
                free: 41 * GIB,
                total: 460 * GIB,
            }],
            groups,
            alerts: vec!["memory".into()],
        })
    }

    async fn login_launch(
        &self,
        subscription: &str,
    ) -> Result<muxa_server::LoginLaunch, TaskError> {
        if subscription != "claude-work" {
            return Err(TaskError::Invalid(format!(
                "no subscription named {subscription:?}"
            )));
        }
        Ok(muxa_server::LoginLaunch {
            argv: vec![
                "/bin/sh".into(),
                "-c".into(),
                "echo log in; sleep 600".into(),
            ],
            ..Default::default()
        })
    }

    async fn subscriptions(&self) -> Result<Vec<muxa_protocol::v2::SubscriptionUsage>, TaskError> {
        Ok(vec![muxa_protocol::v2::SubscriptionUsage {
            name: "claude-work".into(),
            agent: "claude-code".into(),
            plan: Some("Max 20x".into()),
            windows: vec![
                muxa_protocol::v2::UsageWindow {
                    minutes: 300,
                    used_percent: 82,
                    resets_at: 1_764_014_400,
                },
                muxa_protocol::v2::UsageWindow {
                    minutes: 10_080,
                    used_percent: 31,
                    resets_at: 1_764_320_400,
                },
            ],
            as_of: Some(1_764_000_120),
        }])
    }

    async fn token_usage(
        &self,
        day: Option<String>,
    ) -> Result<muxa_protocol::v2::TokenUsage, TaskError> {
        use muxa_protocol::v2::{TaskTokens, TokenUsage, Tokens, WorkspaceTokens};
        let tokens = |input, cached, output| Tokens {
            input,
            cached,
            output,
        };
        Ok(TokenUsage {
            day: day.unwrap_or_else(|| "2026-11-25".into()),
            workspaces: vec![WorkspaceTokens {
                workspace: "Personal".into(),
                tokens: tokens(1_200_000, 9_000_000, 84_000),
            }],
            tasks: vec![TaskTokens {
                workspace: "Personal".into(),
                dir: "/work/demo".into(),
                title: "demo".into(),
                tokens: tokens(800_000, 6_000_000, 60_000),
            }],
        })
    }

    async fn workspace_list(&self) -> Result<Vec<Workspace>, TaskError> {
        Ok(vec![Workspace {
            name: "Personal".into(),
            root: "/work".into(),
            repos: vec!["app".into(), "docs".into()],
            agent: Some("claude".into()),
            task_loop: Some(WorkspaceLoop {
                checks: LoopChecks::List(vec!["make test".into()]),
            }),
            connections: vec![WorkspaceConnection {
                name: "github".into(),
                default: true,
                used_by: UsedBy {
                    routines: vec!["digest".into()],
                    tasks: Vec::new(),
                },
                last_used: Some(1_700_000_000),
            }],
            mcp: vec![WorkspaceMcp {
                name: "docs".into(),
                default: true,
                used_by: UsedBy::default(),
                last_used: None,
            }],
            branches: [("app".into(), "main".into())].into(),
            agents: ["claude-code", "codex"]
                .map(|agent| WorkspaceAgent {
                    agent: agent.into(),
                    why: None,
                })
                .into(),
            projects: vec![ProjectSpec {
                name: "Shop".into(),
                description: Some("The web shop".into()),
                repos: vec!["app".into()],
            }],
        }])
    }

    async fn routines(&self) -> Result<RoutineList, TaskError> {
        let routine = |name: &str, at: Option<&str>| muxa_protocol::v2::Routine {
            workspace: "Personal".into(),
            name: name.into(),
            enabled: true,
            at: at.map(str::to_owned),
            timezone: at.map(|_| "Europe/Berlin".to_owned()),
            schedule: None,
            next_due: None,
            running_since: None,
            last: None,
            bot: None,
            on: None,
            waiting_until: None,
        };
        Ok(RoutineList {
            routines: vec![
                // Its logins are full: the due run waits for the reset (ADR 0103 §9).
                muxa_protocol::v2::Routine {
                    waiting_until: Some(1_700_003_600),
                    ..routine("digest", Some("09:00"))
                },
                routine("audit", None),
            ],
            problems: vec![],
            off: vec![muxa_protocol::v2::RoutinesOff {
                workspace: "lab".into(),
                count: 2,
            }],
        })
    }

    async fn run_routine<B: muxa_backend::SessionBackend>(
        &self,
        _backend: &B,
        _workspace: &str,
        name: &str,
    ) -> Result<(), TaskError> {
        match name {
            "digest" => Err(TaskError::Busy("digest already runs".into())),
            _ => Ok(()),
        }
    }

    async fn loop_check(&self, _workspace: &str, spec: &LoopSpec) -> Result<(), TaskError> {
        match spec.check.as_deref() {
            Some("make test") | None => Ok(()),
            Some(_) => Err(TaskError::Invalid(
                "the workspace allows only make test".into(),
            )),
        }
    }

    async fn loop_start(
        &self,
        agent: &TerminalInfo,
        spec: &LoopSpec,
        _reset: bool,
    ) -> Result<LoopInfo, TaskError> {
        self.loop_check("", spec).await?;
        Ok(fake_loop(agent.id.as_str(), "armed", None))
    }

    async fn loop_stop(&self, terminal: &str) -> Result<LoopInfo, TaskError> {
        Ok(fake_loop(terminal, "stopped", Some("user")))
    }

    async fn chat_image(&self, _handle: u64, path: &str) -> Result<ReaderContent, TaskError> {
        match path {
            "shot.png" => Ok(ReaderContent {
                path: path.to_owned(),
                data: Some("iVBORw==".into()),
                ..ReaderContent::default()
            }),
            _ => Err(TaskError::Invalid("The image is not on the host.".into())),
        }
    }

    async fn chat_open(&self, _dir: &Path) -> Result<(u64, ChatUpdate), TaskError> {
        let entry = |id: &str, kind, text: &str| muxa_protocol::ChatEntry {
            id: id.into(),
            kind,
            text: text.into(),
            tool: None,
        };
        let update = ChatUpdate {
            reset: true,
            entries: vec![
                entry(
                    "u1",
                    muxa_protocol::ChatKind::User,
                    "Clean the build folder",
                ),
                entry("a1", muxa_protocol::ChatKind::Assistant, "Removing it."),
            ],
            truncated: false,
            prompt: Some(muxa_protocol::v2::ChatPrompt {
                entry: "a1".into(),
                kind: muxa_protocol::PromptKind::Permission,
                question: None,
                options: vec![
                    muxa_protocol::v2::ChatOption {
                        label: "Allow".into(),
                        input: "1".into(),
                        cancel: false,
                    },
                    muxa_protocol::v2::ChatOption {
                        label: "Deny".into(),
                        input: "\u{1b}".into(),
                        cancel: true,
                    },
                ],
            }),
        };
        Ok((1, update))
    }

    async fn chat_poll(&self, _handle: u64) -> Result<Option<ChatUpdate>, TaskError> {
        Ok(None)
    }

    async fn reader_list(
        &self,
        _dir: &Path,
        kind: ReaderKind,
        _html: bool,
    ) -> Result<ReaderList, TaskError> {
        let entry = match kind {
            ReaderKind::Docs => ReaderEntry {
                path: "PLAN.md".into(),
                ..ReaderEntry::default()
            },
            ReaderKind::Changes => ReaderEntry {
                path: "a.txt".into(),
                status: Some(ChangeStatus::Modified),
                added: Some(1),
                removed: Some(1),
                ..ReaderEntry::default()
            },
            ReaderKind::Images => ReaderEntry {
                path: "shot.png".into(),
                size: Some(4),
                ..ReaderEntry::default()
            },
        };
        Ok(ReaderList {
            root: Some("demo".into()),
            entries: vec![entry],
            ..ReaderList::default()
        })
    }

    async fn output_read(&self, at: &OutputPlace, path: &str) -> Result<ReaderContent, TaskError> {
        let kind = if path.ends_with(".png") {
            ReaderKind::Images
        } else {
            ReaderKind::Docs
        };
        let open = ReaderOpen {
            kind,
            path: path.to_owned(),
            html: true,
            scope: DiffScope::Uncommitted,
        };
        self.reader_read(&at.dir, &open).await
    }

    async fn reader_read(
        &self,
        _dir: &Path,
        open: &ReaderOpen,
    ) -> Result<ReaderContent, TaskError> {
        let (text, data) = match (open.kind, open.path.as_str()) {
            (ReaderKind::Docs, "PLAN.md") => (Some("# Plan\n"), None),
            (ReaderKind::Changes, "a.txt") => (Some("@@ -1 +1 @@\n-one\n+two\n"), None),
            (ReaderKind::Images, "shot.png") => (None, Some("iVBORw==")),
            _ => {
                return Err(TaskError::Invalid(format!(
                    "{} is not a listed file",
                    open.path
                )));
            }
        };
        Ok(ReaderContent {
            path: open.path.clone(),
            text: text.map(str::to_owned),
            data: data.map(str::to_owned),
            ..ReaderContent::default()
        })
    }

    /// The root is the only folder; its zip is an empty one, the 22 bytes
    /// of an end record. Clients only save what they get.
    async fn reader_folder(&self, _dir: &Path, folder: &str) -> Result<Vec<u8>, TaskError> {
        if !folder.is_empty() {
            return Err(TaskError::Invalid(format!(
                "{folder} has no documents or images the Reader lists"
            )));
        }
        let mut zip = b"PK\x05\x06".to_vec();
        zip.resize(22, 0);
        Ok(zip)
    }
}

fn fake_loop(terminal: &str, state: &str, reason: Option<&str>) -> LoopInfo {
    LoopInfo {
        terminal: terminal.into(),
        check: "make test".into(),
        max_attempts: 3,
        timeout: 600,
        state: state.into(),
        attempts: 0,
        armed_at: 1,
        since: 1,
        reason: reason.map(str::to_owned),
        last_check: None,
        resumes_at: None,
    }
}

/// The settings the client cross tests expect.
fn start_settings() -> Settings {
    Settings {
        revision: "1".into(),
        read_only: false,
        problem: None,
        // Personal's env names its login (`CLAUDE_CONFIG_DIR`); onboarding offers it.
        found_logins: vec![muxa_protocol::settings::FoundLogin {
            agent: "claude-code".into(),
            home: None,
            workspace: Some("Personal".into()),
        }],
        subscriptions: vec![SubscriptionSpec {
            name: "claude-work".into(),
            agent: "claude-code".into(),
            home: "~/.claude-work".into(),
            plan: Some("Max 20x".into()),
        }],
        workers: vec![WorkerSpec {
            name: "reviewer".into(),
            description: Some("Reviews diffs".into()),
            agent: "claude-code".into(),
            args: Vec::new(),
            instructions: None,
            workspaces: None,
            task_loop: None,
        }],
        workspaces: vec![SettingsWorkspace {
            name: "Personal".into(),
            root: "~/personal".into(),
            repos: vec!["~/src/app".into()],
            found_repos: vec!["app".into(), "docs".into()],
            hidden_repos: vec!["docs".into()],
            park_after: None,
            agent: SettingsAgent {
                fallback: None,
                fallback_command: None,
                command: Some("claude".into()),
                env: vec![EnvKey {
                    key: "CLAUDE_CONFIG_DIR".into(),
                    set: true,
                }],
            },
            task_loop: Some(SettingsLoop {
                checks: LoopChecks::List(vec!["make test".into()]),
            }),
            routines_enabled: true,
            direct_writes: false,
            claude_connectors: false,
            bot_rules: Default::default(),
            subscriptions: Vec::new(),
            switch_subscriptions: true,
            connections: vec![SettingsConnection {
                spec: ConnectionSpec {
                    name: "github".into(),
                    env: "GITHUB_TOKEN".into(),
                    account: Some("me@example.com".into()),
                    access: Some(Access::Read),
                },
                secret: SecretState::Set,
            }],
            mcp: vec![
                McpSpec {
                    name: "docs".into(),
                    command: Some("npx".into()),
                    args: Some(vec!["-y".into(), "docs-mcp".into()]),
                    url: None,
                    kind: None,
                    env: Default::default(),
                    headers: Default::default(),
                    connections: Vec::new(),
                    enabled: None,
                },
                McpSpec {
                    name: "web".into(),
                    command: None,
                    args: None,
                    url: Some("https://web.example/mcp".into()),
                    kind: None,
                    env: Default::default(),
                    headers: Default::default(),
                    connections: Vec::new(),
                    enabled: Some(false),
                },
            ],
            routines: vec![SettingsRoutine {
                spec: RoutineSpec {
                    name: "digest".into(),
                    at: Some("08:00".into()),
                    schedule: None,
                    timezone: Some("Europe/Berlin".into()),
                    worker: None,
                    instructions: "routines/digest.md".into(),
                    project: None,
                    enabled: true,
                    items: None,
                    direct_writes: false,
                    category: None,
                    bot: None,
                    read_only: false,
                    on: None,
                },
                instructions_text: Some("Summarize the day.\n".into()),
            }],
            bots: Vec::new(),
            routines_problem: None,
            library: None,
            shared_memory: true,
            bots_on_codex: None,
            projects: vec![ProjectSpec {
                name: "Shop".into(),
                description: Some("The web shop".into()),
                repos: vec!["app".into()],
            }],
        }],
        assistant: None,
        build: Some(SettingsBuild {
            dir: Some("/ssd/build".into()),
            drop_after: None,
            dir_found: true,
            extra_paths: Vec::new(),
        }),
        library: Some(muxa_protocol::settings::SettingsLibrary {
            path: "~/.config/muxa/library".into(),
            exists: true,
            instructions: Some("Answer briefly.\n".into()),
            skills: vec![muxa_protocol::settings::LibrarySkill {
                name: "spec-qa".into(),
                description: "Check acceptance criteria in the running app".into(),
                workspace: None,
                codex: "linked".into(),
            }],
            workspaces: vec![muxa_protocol::settings::LibraryWorkspace {
                workspace: "Personal".into(),
                instructions: Some(String::new()),
                memory_files: 2,
                memory_bytes: 812,
                memory_lines: 4,
            }],
            ..Default::default()
        }),
    }
}

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    let path = std::env::args()
        .nth(1)
        .ok_or("usage: fake_server SOCKET [--no-backend]")?;
    let no_backend = std::env::args().nth(2).as_deref() == Some("--no-backend");
    let _ = std::fs::remove_file(&path);
    let listener = UnixListener::bind(&path)?;
    let backend = FakeBackend::new();
    let demo = Launch {
        name: Some("demo".into()),
        labels: [("muxa.dir".to_owned(), "/work/demo".to_owned())].into(),
        ..Launch::default()
    };
    let id = backend.run(&demo).await?.id;
    backend.emit(&id, b"hello ");
    let sessions = Arc::new(Sessions::new());
    let inbox = Arc::new(Inbox::memory());
    let host = Arc::new(FakeHost {
        settings: MemorySettings::new(start_settings()),
        paused: MemoryPaused::default(),
        threads: Threads::memory(),
        workspace_bots: WorkspaceBots::default(),
        filings: muxa_server::filing::Filings::memory(),
        images: Default::default(),
    });
    let (b, h) = (backend.clone(), Arc::clone(&host));
    tokio::spawn(async move { muxa_server::bot_talks::watch(&b, h.as_ref()).await });
    println!("ready");
    loop {
        let (stream, _) = listener.accept().await?;
        let (backend, sessions, inbox, host) = (
            backend.clone(),
            Arc::clone(&sessions),
            Arc::clone(&inbox),
            Arc::clone(&host),
        );
        tokio::spawn(async move {
            let (r, w) = stream.into_split();
            let config = Config {
                server: "muxa fake".into(),
                backend: (!no_backend).then(|| "fake".into()),
                park: PARK,
                host: Some(HostInfo {
                    id: "fa4e0000000000000000000000000001".into(),
                    name: "fake".into(),
                }),
            };
            if no_backend {
                let absent = Absent::new("herdr-core is not installed");
                let services = Services {
                    backend: &absent,
                    host: host.as_ref(),
                    sessions: &sessions,
                    inbox: &inbox,
                };
                let _ = serve(&services, r, w, &config).await;
                return;
            }
            let services = Services {
                backend: &backend,
                host: host.as_ref(),
                sessions: &sessions,
                inbox: &inbox,
            };
            let _ = serve(&services, r, w, &config).await;
        });
    }
}
