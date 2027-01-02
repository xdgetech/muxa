//! A protocol v2 client against the server on the fake backend.

use std::path::Path;
use std::sync::Arc;
use std::time::{Duration, Instant};

use base64::Engine;
use base64::engine::general_purpose::STANDARD;
use muxa_backend::fake::FakeBackend;
use muxa_backend::{Exit, Launch, SessionBackend, TerminalId, TerminalInfo};
use muxa_inbox::NewItem;
use muxa_protocol::v2::{
    ChatUpdate, Frame, INITIAL_CREDIT, ItemKind, Kind, LoopChecks, LoopInfo, LoopSpec, Paused,
    Place, PlaceKind, ReaderContent, ReaderEntry, ReaderKind, ReaderList, RoutineRef, UsedBy,
    V1Status, V1Task, Workspace, WorkspaceConnection, WorkspaceLoop, WorkspaceMcp, WorktreeMode,
};
use muxa_server::threads::{self, OutputPlace, Threads};
use muxa_server::{
    Config, Host, Inbox, MemoryPaused, Prepared, ReaderOpen, RoutineList, ServeError, Services,
    Sessions, TaskError, TaskSpec, serve, watch_tasks,
};
use serde_json::{Value, json};
use tokio::io::{AsyncReadExt, AsyncWriteExt, DuplexStream};
use tokio::task::JoinHandle;

/// Worktrees under `/work`; a branch named `bad` is refused.
struct FakeTasks;

impl Host for FakeTasks {
    /// One group per owner, with a process per terminal pid.
    async fn host_report(
        &self,
        owners: &[muxa_server::owners::UsageOwner],
    ) -> Result<muxa_protocol::v2::HostReport, TaskError> {
        let report = json!({
            "sampled_ms": 1, "cpu": {"percent": 5.0, "cores": 4}, "load": [0.5, 0.4, 0.3],
            "memory": {"total": 8, "used": 6, "pressure": "warn"},
            "swap": {"used": 0, "total": 0}, "disks": [], "alerts": ["memory"],
            "groups": owners.iter().map(|o| json!({
                "kind": o.kind, "name": o.name, "terminal": o.terminal,
                "cpu": 0.0, "memory": 0, "processes": o.pids.len(),
            })).collect::<Vec<_>>(),
        });
        serde_json::from_value(report).map_err(|e| TaskError::Failed(e.to_string()))
    }

    async fn upload(
        &self,
        dir: &std::path::Path,
        name: &str,
        bytes: Vec<u8>,
    ) -> Result<String, TaskError> {
        UPLOADS.with(|u| {
            u.borrow_mut()
                .push((dir.to_owned(), name.to_owned(), bytes))
        });
        Ok(format!(".muxa/uploads/{name}"))
    }

    async fn login_launch(
        &self,
        subscription: &str,
    ) -> Result<muxa_server::LoginLaunch, TaskError> {
        if subscription != "work" {
            return Err(TaskError::Invalid(format!(
                "no subscription named {subscription:?}"
            )));
        }
        Ok(muxa_server::LoginLaunch {
            argv: vec!["/bin/sh".into(), "-l".into(), "-c".into(), "claude".into()],
            cwd: Some("/home/me".into()),
            env: [(
                "CLAUDE_CONFIG_DIR".to_owned(),
                "/home/me/.claude-work".to_owned(),
            )]
            .into(),
        })
    }

    async fn prepare(&self, spec: &TaskSpec) -> Result<Prepared, TaskError> {
        if spec.branch().is_some_and(|(_, b)| b == "bad") {
            return Err(TaskError::Invalid("bad is not a branch".into()));
        }
        if spec.existing() == Some("/work/busy") {
            return Err(TaskError::Busy("claude already works in /work/busy".into()));
        }
        let mut argv = vec!["agent".to_owned()];
        if spec.plan {
            argv.push("--plan".into());
        }
        let (repo, branch) = spec.branch().unwrap_or(("", &spec.title));
        Ok(Prepared {
            dir: format!("/work/{branch}").into(),
            workspace: spec.workspace.clone(),
            title: spec.title.clone(),
            repo: Some(repo.into()),
            branch: Some(branch.to_owned()),
            checkout: spec.checkout().map(str::to_owned),
            argv,
            env: [("K".to_owned(), "v".to_owned())].into(),
            places: Vec::new(),
            // Every agent gets all the Workspace's (ADR 0075); a choice is ignored.
            connections: vec!["github".into()],
            mcp: vec!["docs".into()],
            bot: None,
            subscription: None,
            chrome: spec.chrome.unwrap_or(false),
            agent: None,
            fallback: None,
        })
    }

    async fn agent_started(&self, prepared: &Prepared) {
        STARTED.with(|s| s.borrow_mut().push(prepared.title.clone()));
    }

    async fn workspaces(&self) -> Vec<String> {
        vec!["Personal".into()]
    }

    async fn v1_tasks(&self) -> Result<Vec<V1Task>, TaskError> {
        let task = |id: &str, title: &str, status| V1Task {
            id: id.into(),
            workspace: "Personal".into(),
            title: title.into(),
            path: format!("/work/{title}"),
            exists: status != V1Status::Missing,
            status,
        };
        Ok(vec![
            task("t-000001", "Fix login", V1Status::New),
            task("t-000002", "Lost", V1Status::Missing),
            task("t-000003", "Away", V1Status::NoWorkspace),
        ])
    }

    async fn workspace_list(&self) -> Result<Vec<Workspace>, TaskError> {
        Ok(vec![Workspace {
            name: "Personal".into(),
            root: "/work".into(),
            repos: vec!["app".into()],
            agent: Some("claude".into()),
            task_loop: Some(WorkspaceLoop {
                checks: LoopChecks::Any,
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
            projects: Vec::new(),
            agents: Vec::new(),
        }])
    }

    /// A place under `/work/dirty` holds work.
    async fn check_close(&self, places: &[Place], mode: WorktreeMode) -> Result<(), TaskError> {
        let dirty = places.iter().any(|p| p.path.starts_with("/work/dirty"));
        if dirty && mode == WorktreeMode::Remove {
            return Err(TaskError::WouldLoseWork(
                "dirty has uncommitted changes".into(),
            ));
        }
        Ok(())
    }

    /// A place under `/work/stuck` cannot be removed.
    async fn close_places(&self, places: &[Place], mode: WorktreeMode) -> Result<(), TaskError> {
        if let Some(p) = places.iter().find(|p| p.path.starts_with("/work/stuck")) {
            return Err(TaskError::Failed(format!(
                "could not remove the worktree {}: Directory not empty",
                p.path
            )));
        }
        CLOSED.with(|c| c.borrow_mut().push((places.to_vec(), mode)));
        Ok(())
    }

    async fn stop_processes(&self, places: &[Place]) {
        let paths = places.iter().map(|p| p.path.clone()).collect();
        STOPPED.with(|s| s.borrow_mut().push(paths));
    }

    async fn restart(
        &self,
        ended: &TerminalInfo,
        reply: Option<&str>,
    ) -> Result<Prepared, TaskError> {
        let dir = ended.labels.get("muxa.dir").cloned().unwrap_or_default();
        Ok(Prepared {
            dir: dir.into(),
            workspace: "w".into(),
            title: ended.name.clone().unwrap_or_default(),
            argv: ["agent", "--again"]
                .into_iter()
                .chain(reply)
                .map(str::to_owned)
                .collect(),
            chrome: ended.labels.contains_key("muxa.chrome"),
            ..Prepared::default()
        })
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
            routines: vec![routine("digest", Some("09:00")), routine("audit", None)],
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
            Some("make test") => Ok(()),
            _ => Err(TaskError::Invalid("that check is not allowed".into())),
        }
    }

    /// Keeps the loop by the agent's own id, so `loops` finds it again.
    async fn loop_start(
        &self,
        agent: &TerminalInfo,
        spec: &LoopSpec,
        reset: bool,
    ) -> Result<LoopInfo, TaskError> {
        self.loop_check("", spec).await?;
        let id = agent.id.as_str().to_owned();
        let info = loop_info(&id, "armed");
        LOOPS.with(|l| l.borrow_mut().insert(id.clone(), info.clone()));
        if reset {
            RESETS.with(|r| r.borrow_mut().push(id));
        }
        bump_loops();
        Ok(info)
    }

    async fn loop_stop(&self, terminal: &str) -> Result<LoopInfo, TaskError> {
        let info = loop_info(terminal, "stopped");
        LOOPS.with(|l| l.borrow_mut().insert(terminal.to_owned(), info.clone()));
        Ok(info)
    }

    async fn loops(&self) -> Vec<LoopInfo> {
        LOOPS.with(|l| l.borrow().values().cloned().collect())
    }

    fn loop_changes(&self) -> Option<tokio::sync::watch::Receiver<u64>> {
        Some(LOOP_CHANGES.with(|c| c.subscribe()))
    }

    fn threads(&self) -> Option<&Threads> {
        Some(THREADS.with(|t| *t))
    }

    async fn paused(&self) -> Vec<Paused> {
        PAUSED.with(MemoryPaused::list)
    }

    async fn pause_keep(&self, paused: Paused) -> Result<(), TaskError> {
        PAUSED.with(|p| p.keep(paused, |_| Ok(())))
    }

    async fn pause_drop(&self, id: &str) -> Result<(), TaskError> {
        PAUSED.with(|p| p.remove(id, |_| Ok(())))
    }

    fn paused_changes(&self) -> Option<tokio::sync::watch::Receiver<u64>> {
        Some(PAUSED.with(MemoryPaused::changes))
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

    /// One user entry and a permission prompt; the agent in `/work/gone` has exited.
    async fn chat_open(&self, dir: &Path) -> Result<(u64, ChatUpdate), TaskError> {
        let handle = if dir.ends_with("gone") { 2 } else { 1 };
        Ok((handle, chat_update()))
    }

    async fn chat_poll(&self, handle: u64) -> Result<Option<ChatUpdate>, TaskError> {
        match handle {
            2 => Err(TaskError::Failed("Claude Code exited".into())),
            _ => Ok(None),
        }
    }

    /// The Markdown files directly in `dir`.
    async fn reader_list(
        &self,
        dir: &Path,
        _kind: ReaderKind,
        _html: bool,
    ) -> Result<ReaderList, TaskError> {
        let mut entries: Vec<ReaderEntry> = std::fs::read_dir(dir)
            .map_err(|e| TaskError::Failed(e.to_string()))?
            .filter_map(|e| e.ok()?.file_name().into_string().ok())
            .filter(|n| n.ends_with(".md"))
            .map(|path| ReaderEntry {
                path,
                ..ReaderEntry::default()
            })
            .collect();
        entries.sort_by(|a, b| a.path.cmp(&b.path));
        Ok(ReaderList {
            entries,
            ..ReaderList::default()
        })
    }

    async fn reader_read(&self, dir: &Path, open: &ReaderOpen) -> Result<ReaderContent, TaskError> {
        let text = std::fs::read_to_string(dir.join(&open.path))
            .map_err(|_| TaskError::Invalid(format!("{} is gone", open.path)))?;
        Ok(ReaderContent {
            path: open.path.clone(),
            text: Some(text),
            ..ReaderContent::default()
        })
    }

    /// Not a file: where the host was told to look.
    async fn output_read(&self, at: &OutputPlace, path: &str) -> Result<ReaderContent, TaskError> {
        let branch = at.branch.as_deref().unwrap_or("-");
        Ok(ReaderContent {
            path: path.to_owned(),
            text: Some(format!("{} {branch}", at.dir.display())),
            ..ReaderContent::default()
        })
    }

    /// Not a zip: the folder and the terminal's folder it was asked of.
    async fn reader_folder(&self, dir: &Path, folder: &str) -> Result<Vec<u8>, TaskError> {
        Ok(format!("{folder} of {}", dir.display()).into_bytes())
    }
}

fn chat_update() -> ChatUpdate {
    ChatUpdate {
        reset: true,
        entries: vec![muxa_protocol::ChatEntry {
            id: "u1".into(),
            kind: muxa_protocol::ChatKind::User,
            text: "Clean the build".into(),
            tool: None,
        }],
        truncated: false,
        prompt: Some(muxa_protocol::v2::ChatPrompt {
            entry: "t:1".into(),
            kind: muxa_protocol::PromptKind::Permission,
            question: None,
            options: vec![muxa_protocol::v2::ChatOption {
                label: "Allow".into(),
                input: "1".into(),
                cancel: false,
            }],
        }),
    }
}

thread_local! {
    /// Per test: each test's runtime, server included, runs on its own thread.
    static LOOP_CHANGES: tokio::sync::watch::Sender<u64> = tokio::sync::watch::channel(0).0;
    /// What `upload` was asked to write.
    static UPLOADS: std::cell::RefCell<Vec<(std::path::PathBuf, String, Vec<u8>)>> =
        const { std::cell::RefCell::new(Vec::new()) };
    /// The places of each `stop_processes` call.
    static STOPPED: std::cell::RefCell<Vec<Vec<String>>> =
        const { std::cell::RefCell::new(Vec::new()) };
    /// What `close_places` was asked to remove.
    static CLOSED: std::cell::RefCell<Vec<(Vec<Place>, WorktreeMode)>> =
        const { std::cell::RefCell::new(Vec::new()) };
    /// The loops `loop_start` made, by agent terminal id.
    static LOOPS: std::cell::RefCell<std::collections::BTreeMap<String, LoopInfo>> =
        const { std::cell::RefCell::new(std::collections::BTreeMap::new()) };
    /// The agents whose loop `loop_start` started over.
    static RESETS: std::cell::RefCell<Vec<String>> = const { std::cell::RefCell::new(Vec::new()) };
    /// The paused Tasks.
    static PAUSED: MemoryPaused = MemoryPaused::default();
    static THREADS: &'static Threads = Box::leak(Box::new(Threads::memory()));
    /// The titles of the agents `agent_started` heard of.
    static STARTED: std::cell::RefCell<Vec<String>> = const { std::cell::RefCell::new(Vec::new()) };
}

fn bump_loops() {
    LOOP_CHANGES.with(|c| c.send_modify(|n| *n += 1));
}

fn loop_info(terminal: &str, state: &str) -> LoopInfo {
    LoopInfo {
        terminal: terminal.into(),
        check: "make test".into(),
        max_attempts: 3,
        timeout: 600,
        state: state.into(),
        attempts: 0,
        armed_at: 1,
        since: 1,
        reason: None,
        last_check: None,
        resumes_at: None,
    }
}

const PARK: Duration = Duration::from_secs(60);

struct Client {
    io: DuplexStream,
    buf: Vec<u8>,
    server: JoinHandle<Result<(), ServeError>>,
}

impl Client {
    async fn start(backend: &FakeBackend, version: u32) -> Client {
        let hello = json!({"type": "hello", "version": version, "client": "test", "resume": null});
        Client::connect(backend, &Arc::new(Sessions::new()), PARK, hello).await
    }

    async fn connect(
        backend: &FakeBackend,
        sessions: &Arc<Sessions>,
        park: Duration,
        hello: Value,
    ) -> Client {
        Client::connect_with(backend, sessions, &Arc::new(Inbox::memory()), park, hello).await
    }

    async fn connect_with(
        backend: &FakeBackend,
        sessions: &Arc<Sessions>,
        inbox: &Arc<Inbox>,
        park: Duration,
        hello: Value,
    ) -> Client {
        let (client_end, server_end) = tokio::io::duplex(8 << 20);
        let backend = backend.clone();
        let sessions = Arc::clone(sessions);
        let inbox = Arc::clone(inbox);
        let server = tokio::spawn(async move {
            let (r, w) = tokio::io::split(server_end);
            let config = Config {
                server: "muxa test".into(),
                backend: Some("fake".into()),
                park,
                host: None,
            };
            let services = Services {
                backend: &backend,
                host: &FakeTasks,
                sessions: &sessions,
                inbox: &inbox,
            };
            serve(&services, r, w, &config).await
        });
        let mut client = Client {
            io: client_end,
            buf: Vec::new(),
            server,
        };
        client.control(hello).await;
        client
    }

    /// Ends the connection the way a lost network does, and waits for the
    /// server to notice.
    async fn drop_connection(self) {
        let Client { io, server, .. } = self;
        drop(io);
        server.await.unwrap().unwrap();
    }

    async fn send(&mut self, frame: Frame) {
        self.io.write_all(&frame.encode().unwrap()).await.unwrap();
    }

    async fn control(&mut self, msg: Value) {
        self.send(Frame::new(0, Kind::Data, msg.to_string().into_bytes()))
            .await;
    }

    async fn read(&mut self) -> Frame {
        self.read_for(Duration::from_secs(2)).await
    }

    async fn read_for(&mut self, wait: Duration) -> Frame {
        tokio::time::timeout(wait, async {
            loop {
                if let Some(f) = Frame::decode(&mut self.buf).unwrap() {
                    return f;
                }
                // On the heap: each future that holds it is on the test's stack.
                let mut chunk = vec![0u8; 65536];
                let n = self.io.read(&mut chunk).await.unwrap();
                assert!(n > 0, "server closed the connection");
                self.buf.extend_from_slice(&chunk[..n]);
            }
        })
        .await
        .expect("a frame in time")
    }

    async fn read_control(&mut self) -> Value {
        let f = self.read().await;
        assert_eq!(
            (f.channel, f.kind),
            (0, Kind::Data),
            "expected a control message"
        );
        serde_json::from_slice(&f.payload).unwrap()
    }

    async fn welcome(&mut self) -> Value {
        let w = self.read_control().await;
        assert_eq!(w["type"], "welcome");
        w
    }

    /// Attaches and returns the channel, after the reply and the paint.
    async fn attach(&mut self, id: u64, terminal: &TerminalId) -> u32 {
        self.control(
            json!({"type": "attach", "id": id, "terminal": terminal.as_str(),
                            "cols": 100, "rows": 30, "history": 50}),
        )
        .await;
        let reply = self.read_control().await;
        assert_eq!(
            (reply["type"].as_str(), reply["id"].as_u64()),
            (Some("reply"), Some(id)),
            "{reply}"
        );
        let channel = reply["channel"].as_u64().unwrap() as u32;
        assert_eq!(
            self.read_control().await,
            json!({"type": "paint", "channel": channel})
        );
        channel
    }

    /// Reads output on `channel` until `n` bytes arrived; returns them with
    /// the first offset.
    async fn output(&mut self, channel: u32, n: usize) -> (u64, Vec<u8>) {
        let mut first = None;
        let mut got = Vec::new();
        while got.len() < n {
            let f = self.read().await;
            assert_eq!(
                (f.channel, f.kind),
                (channel, Kind::Data),
                "expected output"
            );
            let (offset, bytes) = f.split_u64().unwrap();
            first.get_or_insert(offset);
            got.extend_from_slice(bytes);
        }
        (first.unwrap(), got)
    }
}

async fn terminal(backend: &FakeBackend) -> TerminalId {
    backend
        .run(&Launch {
            name: Some("one".into()),
            ..Launch::default()
        })
        .await
        .unwrap()
        .id
}

#[tokio::test]
async fn a_client_of_another_version_is_refused() {
    let backend = FakeBackend::new();
    let mut client = Client::start(&backend, 1).await;
    let err = client.read_control().await;
    assert_eq!(
        (err["type"].as_str(), err["code"].as_str()),
        (Some("error"), Some("version"))
    );
    assert!(matches!(
        client.server.await.unwrap(),
        Err(ServeError::Version(1))
    ));
}

#[tokio::test]
async fn welcome_then_the_live_terminals_without_screens() {
    let backend = FakeBackend::new();
    let id = terminal(&backend).await;
    backend.emit(&id, b"secret screen");
    let mut client = Client::start(&backend, 2).await;
    let welcome = client.welcome().await;
    assert_eq!(welcome["token"].as_str().map(str::len), Some(32));
    client.control(json!({"type": "terminals", "id": 1})).await;
    let reply = client.read_control().await;
    assert_eq!(reply["terminals"][0]["id"], json!(id.as_str()));
    assert_eq!(reply["terminals"][0]["name"], json!("one"));
    assert!(!reply.to_string().contains("secret"));
}

#[tokio::test]
async fn attach_paints_then_streams_output_with_offsets() {
    let backend = FakeBackend::new();
    let id = terminal(&backend).await;
    backend.emit(&id, b"hello ");
    let mut client = Client::start(&backend, 2).await;
    client.welcome().await;
    let ch = client.attach(1, &id).await;
    assert_eq!(client.output(ch, 6).await, (0, b"hello ".to_vec()));
    backend.emit(&id, b"world");
    assert_eq!(client.output(ch, 5).await, (6, b"world".to_vec()));
    assert_eq!(backend.size(&id).map(|s| (s.cols, s.rows)), Some((100, 30)));
}

#[tokio::test]
async fn input_is_applied_once_per_sequence_number() {
    let backend = FakeBackend::new();
    let id = terminal(&backend).await;
    let mut client = Client::start(&backend, 2).await;
    client.welcome().await;
    let ch = client.attach(1, &id).await;
    for (seq, bytes) in [(1, &b"a"[..]), (1, b"a"), (2, b"b")] {
        client.send(Frame::input(ch, seq, bytes)).await;
    }
    let mut acks = Vec::new();
    while acks.len() < 3 {
        let f = client.read().await;
        if f.kind == Kind::Ack {
            acks.push(f.split_u64().unwrap().0);
        }
    }
    assert_eq!(acks, vec![1, 1, 2]);
    assert_eq!(backend.inputs(&id), vec![b"a".to_vec(), b"b".to_vec()]);
}

#[tokio::test]
async fn output_stops_at_the_credit_and_resumes_with_more() {
    let backend = FakeBackend::new();
    let id = terminal(&backend).await;
    let mut client = Client::start(&backend, 2).await;
    client.welcome().await;
    let ch = client.attach(1, &id).await;
    let credit = INITIAL_CREDIT as usize;
    backend.emit(&id, &vec![b'x'; credit + 1000]);
    let (_, first) = client.output(ch, credit).await;
    assert_eq!(first.len(), credit);
    // Nothing more arrives without credit.
    let more = tokio::time::timeout(Duration::from_millis(200), client.read()).await;
    assert!(more.is_err(), "output past the credit");
    client.send(Frame::credit(ch, 4096)).await;
    assert_eq!(client.output(ch, 1000).await.0, credit as u64);
}

#[tokio::test]
async fn a_killed_program_closes_its_channel_with_the_exit() {
    let backend = FakeBackend::new();
    let id = terminal(&backend).await;
    let mut client = Client::start(&backend, 2).await;
    client.welcome().await;
    let ch = client.attach(1, &id).await;
    client.send(Frame::resize(ch, 120, 40)).await;
    tokio::time::sleep(Duration::from_millis(50)).await;
    assert_eq!(backend.size(&id).map(|s| (s.cols, s.rows)), Some((120, 40)));
    backend.kill(&id).await.unwrap();
    let close = client.read().await;
    assert_eq!((close.channel, close.kind), (ch, Kind::Close));
    let exit: Value = serde_json::from_slice(&close.payload).unwrap();
    assert_eq!(exit["reason"], "killed");
    tokio::time::sleep(Duration::from_millis(50)).await;
    client
        .control(json!({"type": "detach", "id": 2, "channel": ch}))
        .await;
    assert_eq!(client.read_control().await["code"], "not-found");
}

#[tokio::test]
async fn an_unknown_terminal_is_not_found() {
    let backend = FakeBackend::new();
    let mut client = Client::start(&backend, 2).await;
    client.welcome().await;
    client
        .control(json!({"type": "attach", "id": 9, "terminal": "nope", "cols": 80, "rows": 24}))
        .await;
    let err = client.read_control().await;
    assert_eq!(
        (err["id"].as_u64(), err["code"].as_str()),
        (Some(9), Some("not-found"))
    );
}

#[tokio::test]
async fn a_client_that_does_not_return_is_detached_and_programs_keep_running() {
    let backend = FakeBackend::new();
    let id = terminal(&backend).await;
    let sessions = Arc::new(Sessions::new());
    let mut client =
        Client::connect(&backend, &sessions, Duration::from_millis(100), hello(None)).await;
    client.welcome().await;
    client.attach(1, &id).await;
    client.drop_connection().await;
    // Parked: still attached, for a resume.
    assert_eq!(backend.viewers(&id), 1);
    tokio::time::sleep(Duration::from_millis(300)).await;
    assert_eq!(backend.viewers(&id), 0);
    assert!(backend.get(&id).await.unwrap().live);
}

fn hello(resume: Option<Value>) -> Value {
    json!({"type": "hello", "version": 2, "client": "test", "resume": resume})
}

fn resume(token: &Value, channel: u32, id: &TerminalId, offset: u64, input_seq: u64) -> Value {
    json!({"token": token, "channels": [{"channel": channel, "terminal": id.as_str(),
        "offset": offset, "input_seq": input_seq, "cols": 100, "rows": 30}]})
}

/// A client that attached `id` and read its first output, `hello `.
async fn attached(
    backend: &FakeBackend,
    sessions: &Arc<Sessions>,
    id: &TerminalId,
) -> (Client, Value, u32) {
    backend.emit(id, b"hello ");
    let mut client = Client::connect(backend, sessions, PARK, hello(None)).await;
    let token = client.welcome().await["token"].clone();
    let ch = client.attach(1, id).await;
    assert_eq!(client.output(ch, 6).await, (0, b"hello ".to_vec()));
    (client, token, ch)
}

#[tokio::test]
async fn a_resume_sends_only_the_output_the_client_missed() {
    let backend = FakeBackend::new();
    let id = terminal(&backend).await;
    let sessions = Arc::new(Sessions::new());
    let (client, token, ch) = attached(&backend, &sessions, &id).await;
    client.drop_connection().await;
    backend.emit(&id, b"world");

    // The client lost the last bytes of `hello ` on the way.
    let mut client = Client::connect(
        &backend,
        &sessions,
        PARK,
        hello(Some(resume(&token, ch, &id, 3, 0))),
    )
    .await;
    let welcome = client.welcome().await;
    assert_eq!(welcome["token"], token);
    assert_eq!(welcome["resumed"], json!([{"channel": ch, "input_seq": 0}]));
    assert_eq!(client.output(ch, 8).await, (3, b"lo world".to_vec()));
    // The channel goes on as before.
    backend.emit(&id, b"!");
    assert_eq!(client.output(ch, 1).await, (11, b"!".to_vec()));
    assert_eq!(backend.viewers(&id), 1);
}

#[tokio::test]
async fn input_resent_after_a_resume_is_not_applied_twice() {
    let backend = FakeBackend::new();
    let id = terminal(&backend).await;
    let sessions = Arc::new(Sessions::new());
    let (mut client, token, ch) = attached(&backend, &sessions, &id).await;
    client.send(Frame::input(ch, 1, b"y")).await;
    // Applied, but the ACK is lost with the connection.
    while backend.inputs(&id).is_empty() {
        tokio::time::sleep(Duration::from_millis(5)).await;
    }
    client.drop_connection().await;

    let mut client = Client::connect(
        &backend,
        &sessions,
        PARK,
        hello(Some(resume(&token, ch, &id, 6, 0))),
    )
    .await;
    let welcome = client.welcome().await;
    assert_eq!(welcome["resumed"], json!([{"channel": ch, "input_seq": 1}]));
    client.send(Frame::input(ch, 1, b"y")).await;
    client.send(Frame::input(ch, 2, b"n")).await;
    let mut acks = Vec::new();
    while acks.len() < 2 {
        let f = client.read().await;
        if f.kind == Kind::Ack {
            acks.push(f.split_u64().unwrap().0);
        }
    }
    assert_eq!(acks, vec![1, 2]);
    assert_eq!(backend.inputs(&id), vec![b"y".to_vec(), b"n".to_vec()]);
}

#[tokio::test]
async fn output_past_the_buffer_gets_a_paint_and_keeps_the_input_count() {
    let backend = FakeBackend::new();
    let id = terminal(&backend).await;
    let sessions = Arc::new(Sessions::new());
    let (mut client, token, ch) = attached(&backend, &sessions, &id).await;
    client.send(Frame::input(ch, 1, b"y")).await;
    while backend.inputs(&id).is_empty() {
        tokio::time::sleep(Duration::from_millis(5)).await;
    }
    client.drop_connection().await;
    backend.emit(&id, &vec![b'x'; 300 * 1024]);
    tokio::time::sleep(Duration::from_millis(50)).await;
    // The parked viewer let go when its buffer could no longer cover the client.
    assert_eq!(backend.viewers(&id), 0);

    let mut client = Client::connect(
        &backend,
        &sessions,
        PARK,
        hello(Some(resume(&token, ch, &id, 6, 0))),
    )
    .await;
    let welcome = client.welcome().await;
    assert_eq!(welcome["resumed"], json!([{"channel": ch, "input_seq": 1}]));
    assert_eq!(
        client.read_control().await,
        json!({"type": "paint", "channel": ch})
    );
    let (offset, bytes) = client.output(ch, 6).await;
    assert_eq!((offset, &bytes[..6]), (0, &b"hello "[..]));
    client.send(Frame::input(ch, 1, b"y")).await;
    client.send(Frame::input(ch, 2, b"n")).await;
    while backend.inputs(&id).len() < 2 {
        tokio::time::sleep(Duration::from_millis(5)).await;
    }
    assert_eq!(backend.inputs(&id), vec![b"y".to_vec(), b"n".to_vec()]);
}

#[tokio::test]
async fn an_unknown_token_repaints_each_live_terminal_and_drops_the_rest() {
    let backend = FakeBackend::new();
    let id = terminal(&backend).await;
    backend.emit(&id, b"screen");
    let sessions = Arc::new(Sessions::new());
    let channels = json!({"token": "00", "channels": [
        {"channel": 4, "terminal": id.as_str(), "offset": 99, "input_seq": 7, "cols": 90, "rows": 20},
        {"channel": 5, "terminal": "gone", "offset": 0, "input_seq": 0, "cols": 90, "rows": 20}]});
    let mut client = Client::connect(&backend, &sessions, PARK, hello(Some(channels))).await;
    let welcome = client.welcome().await;
    assert_ne!(welcome["token"], "00");
    assert_eq!(
        welcome["resumed"],
        json!([{"channel": 4, "input_seq": null}])
    );
    assert_eq!(
        client.read_control().await,
        json!({"type": "paint", "channel": 4})
    );
    assert_eq!(client.output(4, 6).await, (0, b"screen".to_vec()));
    assert_eq!(backend.size(&id).map(|s| (s.cols, s.rows)), Some((90, 20)));
    // Old input is not applied again, and new channels do not reuse 4.
    client.send(Frame::input(4, 7, b"old")).await;
    client.send(Frame::input(4, 8, b"new")).await;
    while backend.inputs(&id).is_empty() {
        tokio::time::sleep(Duration::from_millis(5)).await;
    }
    assert_eq!(backend.inputs(&id), vec![b"new".to_vec()]);
    let other = terminal(&backend).await;
    client
        .control(
            json!({"type": "attach", "id": 1, "terminal": other.as_str(), "cols": 80, "rows": 24}),
        )
        .await;
    let reply = loop {
        let f = client.read().await;
        if f.channel == 0 {
            break serde_json::from_slice::<Value>(&f.payload).unwrap();
        }
    };
    assert_eq!(reply["channel"], 6);
}

#[tokio::test]
async fn a_resume_takes_over_a_connection_that_is_still_open() {
    let backend = FakeBackend::new();
    let id = terminal(&backend).await;
    let sessions = Arc::new(Sessions::new());
    let (mut old, token, ch) = attached(&backend, &sessions, &id).await;
    let mut new = Client::connect(
        &backend,
        &sessions,
        PARK,
        hello(Some(resume(&token, ch, &id, 6, 0))),
    )
    .await;
    let welcome = new.welcome().await;
    assert_eq!(welcome["resumed"], json!([{"channel": ch, "input_seq": 0}]));
    backend.emit(&id, b"x");
    assert_eq!(new.output(ch, 1).await, (6, b"x".to_vec()));
    // The old connection was closed.
    let mut rest = Vec::new();
    let n = tokio::time::timeout(Duration::from_secs(2), old.io.read_to_end(&mut rest)).await;
    assert!(n.is_ok(), "the old connection is still open");
    assert_eq!(backend.viewers(&id), 1);
}

#[tokio::test]
async fn a_program_that_ended_while_parked_closes_after_the_missed_output() {
    let backend = FakeBackend::new();
    let id = terminal(&backend).await;
    let sessions = Arc::new(Sessions::new());
    let (client, token, ch) = attached(&backend, &sessions, &id).await;
    client.drop_connection().await;
    backend.emit(&id, b"bye");
    backend.kill(&id).await.unwrap();
    let mut client = Client::connect(
        &backend,
        &sessions,
        PARK,
        hello(Some(resume(&token, ch, &id, 6, 0))),
    )
    .await;
    client.welcome().await;
    assert_eq!(client.output(ch, 3).await, (6, b"bye".to_vec()));
    let close = client.read().await;
    assert_eq!((close.channel, close.kind), (ch, Kind::Close));
    let exit: Value = serde_json::from_slice(&close.payload).unwrap();
    assert_eq!(exit["reason"], "killed");
}

#[tokio::test]
async fn start_task_runs_the_agent_in_its_worktree_once() {
    let backend = FakeBackend::new();
    let mut client = Client::start(&backend, 2).await;
    client.welcome().await;
    let start = json!({"type": "start-task", "id": 1, "workspace": "w", "title": "Fix login", "places": [{"kind": "branch", "repo": "/src/app", "branch": "fix"}], "plan": true});
    client.control(start.clone()).await;
    let reply = client.read_control().await;
    assert_eq!(reply["existing"], false, "{reply}");
    let labels = &reply["terminal"]["labels"];
    assert_eq!(
        labels["muxa.title"], "Fix login",
        "the apps show the title as written"
    );
    assert_eq!(
        (
            &labels["muxa.kind"],
            &labels["muxa.role"],
            &labels["muxa.dir"],
            &labels["muxa.branch"]
        ),
        (
            &json!("task"),
            &json!("agent"),
            &json!("/work/fix"),
            &json!("fix")
        )
    );
    assert_eq!(labels["muxa.workspace"], "w");
    assert_eq!(labels["muxa.places"], "[]");
    assert_eq!(
        reply["terminal"]["name"], "Fix login",
        "the title names the terminal; herdr's backend slugs it"
    );
    let launches = backend.launches();
    assert_eq!(launches[0].argv, vec!["agent", "--plan"]);
    assert_eq!(
        launches[0].cwd.as_deref(),
        Some(std::path::Path::new("/work/fix"))
    );
    assert_eq!(launches[0].env.get("K").map(String::as_str), Some("v"));

    // The same Task again finds the running agent.
    client
        .control(json!({"type": "start-task", "id": 2, "workspace": "w", "title": "fix", "places": [{"kind": "branch", "repo": "/src/app", "branch": "fix"}]}))
        .await;
    let again = client.read_control().await;
    assert_eq!(again["existing"], true);
    assert_eq!(again["terminal"]["id"], reply["terminal"]["id"]);
    assert_eq!(backend.launches().len(), 1);

    // Once the agent ended, a start runs a new one.
    let id = TerminalId::new(reply["terminal"]["id"].as_str().unwrap());
    backend.kill(&id).await.unwrap();
    client
        .control(json!({"type": "start-task", "id": 3, "workspace": "w", "title": "fix", "places": [{"kind": "branch", "repo": "/src/app", "branch": "fix"}]}))
        .await;
    assert_eq!(client.read_control().await["existing"], false);
}

#[tokio::test]
async fn migrate_v1_adds_each_adoptable_task_once() {
    let backend = FakeBackend::new();
    let mut client = Client::start(&backend, 2).await;
    client.welcome().await;
    let statuses = |reply: &Value| -> Vec<String> {
        reply["tasks"]
            .as_array()
            .unwrap()
            .iter()
            .map(|t| t["status"].as_str().unwrap().to_owned())
            .collect()
    };
    let dry = request(
        &mut client,
        json!({"type": "migrate-v1", "id": 1, "dry_run": true}),
    )
    .await;
    assert_eq!(statuses(&dry), ["new", "missing", "no-workspace"], "{dry}");
    assert_eq!(dry["added"], 0);
    let inbox = request(&mut client, json!({"type": "inbox", "id": 2})).await;
    assert!(titles(&inbox["inbox"]).is_empty());

    let run = request(&mut client, json!({"type": "migrate-v1", "id": 3})).await;
    assert_eq!(statuses(&run), ["added", "missing", "no-workspace"]);
    assert_eq!(run["added"], 1);
    let inbox = request(&mut client, json!({"type": "inbox", "id": 4})).await;
    let item = &inbox["inbox"]["items"][0];
    assert_eq!(item["title"], "Resume: Fix login");
    assert_eq!(item["source"], "v1");
    assert_eq!(
        item["place"],
        json!({"workspace": "Personal", "path": "/work/Fix login"})
    );

    let again = request(&mut client, json!({"type": "migrate-v1", "id": 5})).await;
    assert_eq!(statuses(&again)[0], "in-inbox");
    assert_eq!(again["added"], 0);
}

/// Two Workspaces with one repo get one worktree per branch: the second
/// start is refused, not handed the first Workspace's agent.
#[tokio::test]
async fn a_branch_another_workspaces_task_works_on_is_refused() {
    let backend = FakeBackend::new();
    let mut client = Client::start(&backend, 2).await;
    client.welcome().await;
    let start = |id: u64, ws: &str| {
        json!({"type": "start-task", "id": id, "workspace": ws, "title": "Fix",
               "places": [{"kind": "branch", "repo": "/src/app", "branch": "fix"}]})
    };
    let first = request(&mut client, start(1, "a")).await;
    assert_eq!(first["existing"], false, "{first}");
    let other = request(&mut client, start(2, "b")).await;
    assert_eq!(other["code"], "conflict", "{other}");
    assert!(
        other["message"].as_str().unwrap().contains("Workspace a"),
        "{other}"
    );
    assert_eq!(backend.launches().len(), 1);
    let same = request(&mut client, start(3, "a")).await;
    assert_eq!(
        (same["existing"].clone(), same["terminal"]["id"].clone()),
        (json!(true), first["terminal"]["id"].clone())
    );
}

#[tokio::test]
async fn another_workspaces_start_keeps_a_paused_task_in_the_place() {
    let backend = FakeBackend::new();
    let inbox = Arc::new(Inbox::memory());
    let sessions = Arc::new(Sessions::new());
    let mut client = Client::connect_with(&backend, &sessions, &inbox, PARK, hello(None)).await;
    client.welcome().await;
    let first = request(
        &mut client,
        json!({"type": "start-task", "id": 1, "workspace": "a", "title": "fix",
               "places": [{"kind": "branch", "repo": "/src/app", "branch": "fix"}]}),
    )
    .await;
    let agent = first["terminal"]["id"].as_str().unwrap().to_owned();
    request(
        &mut client,
        json!({"type": "pause-task", "id": 2, "terminal": agent}),
    )
    .await;

    let other = request(
        &mut client,
        json!({"type": "start-task", "id": 3, "workspace": "b", "title": "fix",
               "places": [{"kind": "branch", "repo": "/src/app", "branch": "fix"}]}),
    )
    .await;
    assert_eq!(other["code"], "conflict", "{other}");
    let listed = request(&mut client, json!({"type": "paused-tasks", "id": 4})).await;
    assert_eq!(
        listed["paused"][0]["terminal"]["id"],
        json!(agent),
        "{listed}"
    );
}

#[tokio::test]
async fn resume_finds_muxas_agent_in_the_place_before_the_host_refuses_it() {
    let backend = FakeBackend::new();
    let mut client = Client::start(&backend, 2).await;
    client.welcome().await;
    let resume = |id: u64| {
        json!({"type": "start-task", "id": id, "workspace": "w", "title": "Fix",
               "places": [{"kind": "existing", "path": "/work/busy"}]})
    };
    let refused = request(&mut client, resume(1)).await;
    assert_eq!(refused["code"], "conflict", "{refused}");
    let agent = task_agent(&backend, "/work/busy").await;
    let found = request(&mut client, resume(2)).await;
    assert_eq!(
        (found["existing"].clone(), found["terminal"]["id"].clone()),
        (json!(true), json!(agent.as_str()))
    );
    assert_eq!(backend.launches().len(), 1, "only the agent the test ran");
}

#[tokio::test]
async fn a_second_checkout_start_finds_the_running_agent() {
    let backend = FakeBackend::new();
    let mut client = Client::start(&backend, 2).await;
    client.welcome().await;
    let start = |id: u64| {
        json!({"type": "start-task", "id": id, "workspace": "w", "title": "app main",
               "places": [{"kind": "checkout", "repo": "app"}]})
    };
    let first = request(&mut client, start(1)).await;
    assert_eq!(first["existing"], false, "{first}");
    assert_eq!(first["terminal"]["labels"]["muxa.checkout"], "app");
    let again = request(&mut client, start(2)).await;
    assert_eq!(
        (again["existing"].clone(), again["terminal"]["id"].clone()),
        (json!(true), first["terminal"]["id"].clone())
    );
}

#[tokio::test]
async fn a_task_the_host_refuses_is_a_bad_request() {
    let backend = FakeBackend::new();
    let mut client = Client::start(&backend, 2).await;
    client.welcome().await;
    client
        .control(json!({"type": "start-task", "id": 4, "workspace": "w", "title": "bad", "places": [{"kind": "branch", "repo": "/src/app", "branch": "bad"}]}))
        .await;
    let err = client.read_control().await;
    assert_eq!(
        (err["code"].as_str(), err["message"].as_str()),
        (Some("bad-request"), Some("bad is not a branch"))
    );
    assert!(backend.launches().is_empty());
}

#[tokio::test]
async fn watch_sends_each_change_as_the_terminal_now_is() {
    let backend = FakeBackend::new();
    let mut client = Client::start(&backend, 2).await;
    client.welcome().await;
    client.control(json!({"type": "watch", "id": 1})).await;
    assert_eq!(
        client.read_control().await,
        json!({"type": "reply", "id": 1})
    );

    let id = terminal(&backend).await;
    let created = client.read_control().await;
    assert_eq!(
        (created["type"].as_str(), created["terminal"]["id"].as_str()),
        (Some("changed"), Some(id.as_str()))
    );
    assert!(
        created["terminal"].get("state_since_ms").is_none(),
        "no report, no time"
    );
    backend.set_status(&id, "blocked");
    let status = client.read_control().await;
    assert_eq!(
        status["terminal"]["status"],
        json!({"state": "blocked", "app": "fake"})
    );
    assert!(
        status["terminal"]["state_since_ms"].as_u64().unwrap() > 0,
        "{status}"
    );
    backend.kill(&id).await.unwrap();
    assert_eq!(client.read_control().await["terminal"]["live"], false);
    backend.remove(&id).await.unwrap();
    assert_eq!(
        client.read_control().await,
        json!({"type": "removed", "terminal": id.as_str()})
    );
}

async fn request(client: &mut Client, msg: Value) -> Value {
    client.control(msg).await;
    loop {
        let reply = client.read_control().await;
        if reply["type"] == "reply" || reply["type"] == "error" {
            return reply;
        }
    }
}

fn titles(inbox: &Value) -> Vec<&str> {
    inbox["items"]
        .as_array()
        .unwrap()
        .iter()
        .map(|i| i["title"].as_str().unwrap())
        .collect()
}

#[tokio::test]
async fn a_capture_line_becomes_fields_then_an_item() {
    let backend = FakeBackend::new();
    let mut client = Client::start(&backend, 2).await;
    client.welcome().await;
    let parsed = request(
        &mut client,
        json!({"type": "parse-capture", "id": 1,
        "text": "reply to the bank #personal due fri", "today": "2026-11-25"}),
    )
    .await;
    assert_eq!(
        parsed["capture"],
        json!({"kind": "reply", "title": "to the bank", "workspace": "Personal", "due": "2026-11-27"})
    );
    let mut add = parsed["capture"].clone();
    add["type"] = json!("inbox-add");
    add["id"] = json!(2);
    let added = request(&mut client, add).await;
    let item = &added["inbox"]["items"][0];
    assert_eq!(
        (item["kind"].as_str(), item["source"].as_str()),
        (Some("reply"), Some("capture"))
    );
    assert_eq!(added["inbox"]["revision"], 1);
}

#[tokio::test]
async fn the_user_orders_moves_down_and_finishes_items() {
    let backend = FakeBackend::new();
    let mut client = Client::start(&backend, 2).await;
    client.welcome().await;
    for (id, title) in [(1, "a"), (2, "b"), (3, "c")] {
        request(
            &mut client,
            json!({"type": "inbox-add", "id": id, "kind": "todo", "title": title}),
        )
        .await;
    }
    let inbox = request(&mut client, json!({"type": "inbox", "id": 4})).await["inbox"].clone();
    assert_eq!(titles(&inbox), ["c", "b", "a"]);
    let a = inbox["items"][2]["id"].as_str().unwrap().to_owned();
    let b = inbox["items"][1]["id"].as_str().unwrap().to_owned();
    let moved = request(
        &mut client,
        json!({"type": "inbox-move", "id": 5, "item": a, "index": 0}),
    )
    .await;
    assert_eq!(titles(&moved["inbox"]), ["a", "c", "b"]);
    let later = request(
        &mut client,
        json!({"type": "inbox-later", "id": 6, "item": a}),
    )
    .await;
    assert_eq!(titles(&later["inbox"]), ["c", "b", "a"]);
    // An older app still sends a time; Later ignores it and hides nothing.
    let older = request(
        &mut client,
        json!({"type": "inbox-later", "id": 61, "item": b, "until": 4_000_000_000_i64}),
    )
    .await;
    assert_eq!(titles(&older["inbox"]), ["c", "a", "b"]);
    assert!(older["inbox"]["items"][2].get("later_until").is_none());
    let done = request(
        &mut client,
        json!({"type": "inbox-done", "id": 7, "item": a}),
    )
    .await;
    assert_eq!(
        (
            titles(&done["inbox"]),
            done["inbox"]["done"][0]["id"].as_str()
        ),
        (vec!["c", "b"], Some(a.as_str()))
    );
    let reopened = request(
        &mut client,
        json!({"type": "inbox-reopen", "id": 8, "item": a}),
    )
    .await;
    assert_eq!(titles(&reopened["inbox"]), ["a", "c", "b"]);
    request(
        &mut client,
        json!({"type": "inbox-delete", "id": 9, "item": a}),
    )
    .await;
    let gone = request(
        &mut client,
        json!({"type": "inbox-done", "id": 10, "item": a}),
    )
    .await;
    assert_eq!(gone["code"], "not-found");
    let bad = request(
        &mut client,
        json!({"type": "inbox-add", "id": 11, "kind": "todo", "title": "x", "due": "fri"}),
    )
    .await;
    assert_eq!(bad["code"], "bad-request");
    // Items made just now are not a day old; the book's tests cover removal.
    let kept = request(
        &mut client,
        json!({"type": "inbox-delete-older", "id": 12, "days": 1}),
    )
    .await;
    assert_eq!(titles(&kept["inbox"]), ["c", "b"]);
    for days in [0, 3651] {
        let bad = request(
            &mut client,
            json!({"type": "inbox-delete-older", "id": 13, "days": days}),
        )
        .await;
        assert_eq!(bad["code"], "bad-request", "{days} days");
    }
}

#[tokio::test]
async fn the_user_protects_items_and_still_deletes_one() {
    let backend = FakeBackend::new();
    let mut client = Client::start(&backend, 2).await;
    client.welcome().await;
    let added = request(
        &mut client,
        json!({"type": "inbox-add", "id": 1, "kind": "read", "title": "a"}),
    )
    .await;
    let a = added["inbox"]["items"][0]["id"]
        .as_str()
        .unwrap()
        .to_owned();
    let protected = request(
        &mut client,
        json!({"type": "inbox-protect", "id": 2, "item": a}),
    )
    .await;
    assert!(protected["inbox"]["items"][0]["protected"].is_i64());
    let unprotected = request(
        &mut client,
        json!({"type": "inbox-unprotect", "id": 3, "item": a}),
    )
    .await;
    assert!(unprotected["inbox"]["items"][0].get("protected").is_none());
    let missing = request(
        &mut client,
        json!({"type": "inbox-protect", "id": 4, "item": "i999"}),
    )
    .await;
    assert_eq!(missing["code"], "not-found");
    // Items made just now are not a day old; the book's tests cover removal.
    let kept = request(
        &mut client,
        json!({"type": "inbox-delete-category", "id": 5, "days": 1, "category": ""}),
    )
    .await;
    assert_eq!(titles(&kept["inbox"]), ["a"]);
    for days in [0, 3651] {
        let bad = request(
            &mut client,
            json!({"type": "inbox-delete-category", "id": 6, "days": days, "category": "News"}),
        )
        .await;
        assert_eq!(bad["code"], "bad-request", "{days} days");
    }
    request(
        &mut client,
        json!({"type": "inbox-protect", "id": 7, "item": a}),
    )
    .await;
    let deleted = request(
        &mut client,
        json!({"type": "inbox-delete", "id": 8, "item": a}),
    )
    .await;
    assert!(titles(&deleted["inbox"]).is_empty(), "Delete still deletes");
}

#[tokio::test]
async fn a_watching_client_gets_each_inbox_change() {
    let backend = FakeBackend::new();
    let (sessions, inbox) = (Arc::new(Sessions::new()), Arc::new(Inbox::memory()));
    let mut phone = Client::connect_with(&backend, &sessions, &inbox, PARK, hello(None)).await;
    phone.welcome().await;
    request(&mut phone, json!({"type": "watch", "id": 1})).await;
    let mut mac = Client::connect_with(&backend, &sessions, &inbox, PARK, hello(None)).await;
    mac.welcome().await;
    request(
        &mut mac,
        json!({"type": "inbox-add", "id": 1, "kind": "read", "title": "RFC 9000"}),
    )
    .await;
    let note = phone.read_control().await;
    assert_eq!(note["type"], "inbox");
    assert_eq!(titles(&note["inbox"]), ["RFC 9000"]);
}

#[tokio::test]
async fn an_opened_task_reaches_every_watching_device() {
    let backend = FakeBackend::new();
    let (sessions, inbox) = (Arc::new(Sessions::new()), Arc::new(Inbox::memory()));
    let id = terminal(&backend).await;
    let mut phone = Client::connect_with(&backend, &sessions, &inbox, PARK, hello(None)).await;
    phone.welcome().await;
    request(&mut phone, json!({"type": "watch", "id": 1})).await;
    let mut ipad = Client::connect_with(&backend, &sessions, &inbox, PARK, hello(None)).await;
    ipad.welcome().await;
    let listed = request(&mut ipad, json!({"type": "terminals", "id": 1})).await;
    assert!(
        listed["terminals"][0].get("opened_ms").is_none(),
        "{listed}"
    );

    let reply = request(
        &mut ipad,
        json!({"type": "opened", "id": 2, "terminal": id.as_str()}),
    )
    .await;
    assert_eq!(reply, json!({"type": "reply", "id": 2}));
    let note = phone.read_control().await;
    assert_eq!(note["type"], "changed");
    assert_eq!(note["terminal"]["id"], id.as_str());
    let at = note["terminal"]["opened_ms"].as_u64().unwrap();
    let listed = request(&mut ipad, json!({"type": "terminals", "id": 3})).await;
    assert_eq!(listed["terminals"][0]["opened_ms"].as_u64(), Some(at));

    let missing = request(
        &mut ipad,
        json!({"type": "opened", "id": 4, "terminal": "nope"}),
    )
    .await;
    assert_eq!(missing["code"], "not-found");
}

#[tokio::test]
async fn a_task_ready_for_review_makes_one_review_item() {
    let backend = FakeBackend::new();
    let mut client = Client::start(&backend, 2).await;
    client.welcome().await;
    let started = request(
        &mut client,
        json!({"type": "start-task", "id": 1, "workspace": "w", "title": "fix", "places": [{"kind": "branch", "repo": "/r", "branch": "fix"}]}),
    )
    .await;
    let agent = started["terminal"]["id"].clone();
    for id in [2, 3] {
        let reply = request(
            &mut client,
            json!({"type": "task-review", "id": id, "terminal": agent, "note": "PR #4"}),
        )
        .await;
        assert_eq!(titles(&reply["inbox"]), ["Review fix"], "{reply}");
        assert_eq!(reply["inbox"]["items"][0]["kind"], "review");
    }
    let shell = terminal(&backend).await;
    let refused = request(
        &mut client,
        json!({"type": "task-review", "id": 4, "terminal": shell.as_str()}),
    )
    .await;
    assert_eq!(refused["code"], "bad-request");
}

#[tokio::test]
async fn a_failed_agent_makes_one_failed_item_and_a_kill_none() {
    let backend = FakeBackend::new();
    let inbox = Arc::new(Inbox::memory());
    let run = |branch: &str| Launch {
        labels: [
            ("muxa.kind".to_owned(), "task".to_owned()),
            ("muxa.role".to_owned(), "agent".to_owned()),
            ("muxa.branch".to_owned(), branch.to_owned()),
        ]
        .into(),
        ..Launch::default()
    };
    // Failed before anyone watched.
    let early = backend.run(&run("early")).await.unwrap().id;
    let exit = |code| Exit {
        reason: "exited".into(),
        code: Some(code),
        signal: None,
    };
    backend.end(&early, exit(2)).unwrap();
    let (watched, inbox2) = (backend.clone(), Arc::clone(&inbox));
    tokio::spawn(async move { watch_tasks(&watched, &inbox2, &Sessions::new(), None).await });
    tokio::time::sleep(Duration::from_millis(50)).await;

    let crash = backend.run(&run("crash")).await.unwrap().id;
    let clean = backend.run(&run("clean")).await.unwrap().id;
    let killed = backend.run(&run("killed")).await.unwrap().id;
    backend.end(&crash, exit(1)).unwrap();
    backend.end(&clean, exit(0)).unwrap();
    backend.kill(&killed).await.unwrap();
    tokio::time::sleep(Duration::from_millis(100)).await;
    let view = serde_json::to_value(inbox.view()).unwrap();
    assert_eq!(
        titles(&view),
        ["The agent of crash stopped", "The agent of early stopped"]
    );
    assert_eq!(view["items"][0]["note"], "It exited with code 1.");
    assert_eq!(view["items"][0]["kind"], "failed");
}

#[tokio::test]
async fn an_agent_that_waits_has_an_item_until_it_goes_on() {
    let backend = FakeBackend::new();
    let inbox = Arc::new(Inbox::memory());
    let sessions = Arc::new(Sessions::new());
    let early = task_agent(&backend, "/work/early").await;
    backend.set_status(&early, "blocked");
    let watched = watch_with(&backend, &inbox, &sessions).await;
    let waits = || -> Vec<Option<String>> {
        let items = inbox.view().items;
        assert!(
            items
                .iter()
                .all(|i| i.waiting && i.kind == ItemKind::Decide)
        );
        items.into_iter().map(|i| i.terminal).collect()
    };
    let id = |t: &TerminalId| Some(t.as_str().to_owned());
    let settle = || tokio::time::sleep(Duration::from_millis(50));
    assert_eq!(waits(), [id(&early)], "it waited before the server ran");

    let agent = task_agent(&backend, "/work/fix").await;
    backend.set_status(&agent, "waiting");
    backend.set_status(&agent, "blocked");
    settle().await;
    assert_eq!(waits(), [id(&agent), id(&early)], "one item per agent");
    backend.set_status(&agent, "working");
    settle().await;
    assert_eq!(waits(), [id(&early)]);
    backend.kill(&early).await.unwrap();
    settle().await;
    assert!(waits().is_empty());
    assert!(inbox.view().done.is_empty(), "an ended wait is not Done");

    // A wait that ended while the server was away goes on its next start.
    backend.set_status(&agent, "blocked");
    settle().await;
    watched.abort();
    backend.set_status(&agent, "working");
    let watched = watch_with(&backend, &inbox, &sessions).await;
    assert!(waits().is_empty());

    // A talk with a Bot shows its wait on the Bot's page.
    let launch = Launch {
        labels: [
            ("muxa.kind".to_owned(), "task".to_owned()),
            ("muxa.role".to_owned(), "agent".to_owned()),
            ("muxa.bot".to_owned(), "b".to_owned()),
        ]
        .into(),
        ..Launch::default()
    };
    let talk = backend.run(&launch).await.unwrap().id;
    backend.set_status(&talk, "blocked");
    settle().await;
    assert!(waits().is_empty());
    watched.abort();
}

#[tokio::test]
async fn a_task_joins_the_thread_it_names_or_gets_its_own() {
    let backend = FakeBackend::new();
    let mut client = Client::start(&backend, 2).await;
    client.welcome().await;
    let start = |id: u64, branch: &str, thread: Option<&str>| {
        json!({"type": "start-task", "id": id, "workspace": "w", "title": branch, "thread": thread,
               "places": [{"kind": "branch", "repo": "/src/app", "branch": branch}]})
    };
    let missing = request(&mut client, start(1, "one", Some("th9"))).await;
    assert_eq!(missing["code"], "not-found");
    assert!(backend.list().await.unwrap().is_empty(), "nothing started");
    request(&mut client, start(2, "one", None)).await;
    request(&mut client, start(3, "two", Some("th1"))).await;
    request(&mut client, start(4, "three", None)).await;
    let list = request(&mut client, json!({"type": "threads", "id": 5})).await;
    let shape: Vec<_> = list["threads"]
        .as_array()
        .unwrap()
        .iter()
        .map(|t| {
            (
                t["title"].as_str().unwrap(),
                t["tasks"].as_array().unwrap().len(),
            )
        })
        .collect();
    assert_eq!(shape, [("three", 1), ("one", 2)]);
    for t in backend.list().await.unwrap() {
        backend.set_status(&t.id, "done");
    }
    let done = json!({"type": "thread-done", "id": 6, "thread": "th1", "done": true});
    assert_eq!(request(&mut client, done).await["type"], "reply");
    let one = request(
        &mut client,
        json!({"type": "thread", "id": 7, "thread": "th1"}),
    )
    .await;
    assert_eq!(one["thread"]["done"], true);
    let log = one["log"].as_array().unwrap().iter();
    let kinds: Vec<_> = log.map(|e| e["kind"].as_str().unwrap()).collect();
    assert_eq!(kinds, ["task", "task", "closed", "closed"]);
}

/// A Thread `th1` with a Task in each of `dirs`, whose agents ended their turn.
async fn thread_of(backend: &FakeBackend, dirs: &[&str]) -> Vec<TerminalId> {
    let mut agents = Vec::new();
    for dir in dirs {
        let id = task_agent(backend, dir).await;
        let terminal = backend.get(&id).await.unwrap();
        let started = threads::Started {
            terminal: &terminal,
            thread: (!agents.is_empty()).then_some("th1"),
            title: dir.trim_start_matches("/work/"),
            goal: None,
            by_bot: false,
            step: None,
            project: None,
            agent: None,
            opened: Some(false),
        };
        THREADS.with(|t| t.started(&started)).unwrap();
        backend.set_status(&id, "done");
        agents.push(id);
    }
    agents
}

fn thread_done(id: u64, worktree: Option<&str>) -> Value {
    let mut msg = json!({"type": "thread-done", "id": id, "thread": "th1", "done": true});
    if let Some(mode) = worktree {
        msg["worktree"] = json!(mode);
    }
    msg
}

fn first_thread() -> muxa_protocol::v2::ThreadRecord {
    THREADS.with(|t| t.get("th1")).unwrap()
}

#[tokio::test]
async fn a_done_thread_closes_its_live_paused_and_lost_tasks() {
    let backend = FakeBackend::new();
    let mut client = Client::start(&backend, 2).await;
    client.welcome().await;
    let all = thread_of(&backend, &["/work/a", "/work/b", "/work/c"]).await;
    review_item(&mut client, &all[0]).await;
    review_item(&mut client, &all[1]).await;
    let pause = json!({"type": "pause-task", "id": 1, "terminal": all[1].as_str()});
    assert_eq!(request(&mut client, pause).await["type"], "reply");
    // Removed outside muxa.
    backend.kill(&all[2]).await.unwrap();
    backend.remove(&all[2]).await.unwrap();

    let done = request(&mut client, thread_done(2, None)).await;
    assert_eq!(done["type"], "reply", "{done}");
    assert!(backend.list().await.unwrap().is_empty());
    assert!(PAUSED.with(MemoryPaused::list).is_empty());
    let closed = CLOSED.with(|c| c.borrow().clone());
    let paths: Vec<_> = closed.iter().map(|(p, _)| p[0].path.as_str()).collect();
    assert_eq!(paths, ["/work/a", "/work/b"]);
    assert!(closed.iter().all(|(_, m)| *m == WorktreeMode::Remove));
    let inbox = request(&mut client, json!({"type": "inbox", "id": 3})).await;
    assert_eq!(inbox["inbox"]["items"], json!([]), "{inbox}");
    let record = first_thread();
    assert!(record.thread.done && record.thread.tasks.iter().all(|t| t.closed));
    let kinds: Vec<_> = record.log.iter().map(|e| e.kind.as_str()).collect();
    assert_eq!(kinds[kinds.len() - 3..], ["closed", "closed", "closed"]);

    // Open Again brings nothing back, and Done works again.
    let open = json!({"type": "thread-done", "id": 4, "thread": "th1", "done": false});
    assert_eq!(request(&mut client, open).await["type"], "reply");
    assert!(!first_thread().thread.done);
    assert!(backend.list().await.unwrap().is_empty());
    let again = request(&mut client, thread_done(5, None)).await;
    assert_eq!(again["type"], "reply", "{again}");
    assert!(first_thread().thread.done);
    let gone = json!({"type": "thread-done", "id": 6, "thread": "th9", "done": true});
    assert_eq!(request(&mut client, gone).await["code"], "not-found");
}

#[tokio::test]
async fn a_thread_with_work_to_lose_or_a_working_agent_asks_first() {
    let backend = FakeBackend::new();
    let mut client = Client::start(&backend, 2).await;
    client.welcome().await;
    let dirs = ["/work/a", "/work/dirty-b", "/work/c", "/work/d", "/work/e"];
    let all = thread_of(&backend, &dirs).await;
    backend.set_status(&all[2], "working");
    backend.set_status(&all[3], "blocked");
    LOOPS.with(|l| {
        let id = all[4].as_str().to_owned();
        l.borrow_mut().insert(id.clone(), loop_info(&id, "armed"))
    });

    // An older app sends no `worktree`.
    for (id, mode) in [(1, None), (2, Some("remove"))] {
        let refused = request(&mut client, thread_done(id, mode)).await;
        assert_eq!(refused["code"], "would-lose-work", "{refused}");
        assert_eq!(
            refused["message"],
            "\"dirty-b\": dirty has uncommitted changes\n\
             \"c\": its agent still works\n\
             \"d\": its agent waits for your answer\n\
             \"e\": its Task Loop still runs"
        );
    }
    for t in &all {
        assert!(backend.get(t).await.unwrap().live, "nothing changed");
    }
    assert!(CLOSED.with(|c| c.borrow().is_empty()));
    assert!(!first_thread().thread.done);

    let forced = request(&mut client, thread_done(3, Some("force"))).await;
    assert_eq!(forced["type"], "reply", "{forced}");
    assert!(backend.list().await.unwrap().is_empty());
    assert!(CLOSED.with(|c| c.borrow().iter().all(|(_, m)| *m == WorktreeMode::Force)));
    assert!(first_thread().thread.done);
}

#[tokio::test]
async fn an_agent_without_a_report_is_not_taken_as_finished() {
    let backend = FakeBackend::new();
    let mut client = Client::start(&backend, 2).await;
    client.welcome().await;
    let start = json!({"type": "start-task", "id": 1, "workspace": "w", "title": "one"});
    request(&mut client, start).await;
    let refused = request(&mut client, thread_done(2, None)).await;
    assert_eq!(refused["code"], "would-lose-work", "{refused}");
    assert!(
        refused["message"]
            .as_str()
            .unwrap()
            .contains("did not report that it finished")
    );
}

#[tokio::test]
async fn a_thread_with_a_task_that_did_not_close_stays_open() {
    let backend = FakeBackend::new();
    let mut client = Client::start(&backend, 2).await;
    client.welcome().await;
    let all = thread_of(&backend, &["/work/a", "/work/stuck", "/work/c"]).await;
    for (id, closed) in [(1, true), (2, false)] {
        let failed = request(&mut client, thread_done(id, None)).await;
        assert_eq!(failed["code"], "backend", "{failed}");
        let message = failed["message"].as_str().unwrap();
        assert_eq!(
            message.contains("Closed: \"a\", \"c\"."),
            closed,
            "{message}"
        );
        assert!(message.contains("Still open:\n\"stuck\": "), "{message}");
        assert!(message.contains("Directory not empty"), "{message}");
        let thread = first_thread().thread;
        assert!(!thread.done);
        let open: Vec<_> = thread.tasks.iter().filter(|t| !t.closed).collect();
        assert_eq!(open.len(), 1);
        assert_eq!(open[0].terminal, all[1].as_str());
    }
}

/// ADR 0132: only a path that the Task's review named opens, also after Approve.
#[tokio::test]
async fn a_threads_outputs_stay_after_its_task_closed() {
    let backend = FakeBackend::new();
    let mut client = Client::start(&backend, 2).await;
    client.welcome().await;
    let started = request(
        &mut client,
        json!({"type": "start-task", "id": 1, "workspace": "w", "title": "one",
               "places": [{"kind": "branch", "repo": "/src/app", "branch": "one"}]}),
    )
    .await;
    let agent = started["terminal"]["id"].as_str().unwrap().to_owned();
    let files = ["docs/plan.md".to_owned()];
    THREADS.with(|t| t.reviewed(&agent, &files, &[])).unwrap();
    THREADS.with(|t| t.closed(&agent, "approved")).unwrap();

    let one = json!({"type": "thread", "id": 2, "thread": "th1"});
    let outputs = request(&mut client, one).await["outputs"].clone();
    assert_eq!(outputs[0]["files"], json!(["docs/plan.md"]));
    let open = |id: u64, path: &str| json!({"type": "thread-output", "id": id, "thread": "th1", "terminal": agent, "path": path});
    let read = request(&mut client, open(3, "docs/plan.md")).await;
    let dir = &one_task(&mut client).await["dir"];
    let told = format!("{} one", dir.as_str().unwrap());
    assert_eq!(read["content"]["text"], told, "{read}");
    let other = request(&mut client, open(4, "README.md")).await;
    assert_eq!(other["code"], "not-found", "{other}");
}

async fn one_task(client: &mut Client) -> Value {
    let one = json!({"type": "thread", "id": 91, "thread": "th1"});
    request(client, one).await["thread"]["tasks"][0].clone()
}

/// The migration of ADR 0123: Tasks that ran before get a Thread each, once.
#[tokio::test]
async fn tasks_from_before_threads_get_one_each() {
    let backend = FakeBackend::new();
    task_agent(&backend, "/work/fix").await;
    let talk = Launch {
        labels: [
            ("muxa.kind".to_owned(), "task".to_owned()),
            ("muxa.role".to_owned(), "agent".to_owned()),
            ("muxa.bot".to_owned(), "b".to_owned()),
        ]
        .into(),
        ..Launch::default()
    };
    backend.run(&talk).await.unwrap();
    let inbox = Inbox::memory();
    for _ in 0..2 {
        let watched = threads::watch(&backend, &FakeTasks, &inbox);
        let _ = tokio::time::timeout(Duration::from_millis(50), watched).await;
    }
    let list = THREADS.with(|t| t.list());
    assert_eq!(list.len(), 1);
    assert_eq!((list[0].title.as_str(), list[0].tasks.len()), ("fix", 1));
}

#[tokio::test]
async fn routines_are_listed_and_run_now() {
    let backend = FakeBackend::new();
    let mut client = Client::start(&backend, 2).await;
    client.welcome().await;
    let list = request(&mut client, json!({"type": "routines", "id": 1})).await;
    assert_eq!(list["routines"][0]["name"], "digest");
    assert_eq!(list["routines"][0]["at"], "09:00");
    assert!(list["routines"][1].get("at").is_none());
    assert_eq!(
        list["off"],
        json!([{"workspace": "lab", "count": 2}]),
        "a Workspace with its Routines turned off"
    );
    let ran = request(
        &mut client,
        json!({"type": "run-routine", "id": 2, "workspace": "Personal", "name": "audit"}),
    )
    .await;
    assert_eq!(ran, json!({"type": "reply", "id": 2}));
    let busy = request(
        &mut client,
        json!({"type": "run-routine", "id": 3, "workspace": "Personal", "name": "digest"}),
    )
    .await;
    assert_eq!(busy["code"], "conflict");
}

/// Waits for the next `reader` or `reader-ended` notification; the server
/// reads open files every 2 s.
async fn reader_note(client: &mut Client) -> Value {
    let until = Instant::now() + Duration::from_secs(8);
    loop {
        assert!(Instant::now() < until, "no reader notification");
        let frame = client.read_for(Duration::from_secs(8)).await;
        let f: Value = serde_json::from_slice(&frame.payload).unwrap();
        if f["type"] == "reader" || f["type"] == "reader-ended" {
            return f;
        }
    }
}

#[tokio::test]
async fn the_reader_follows_a_file_of_the_terminals_folder() {
    let dir = std::env::temp_dir().join(format!("muxa-server-reader-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    std::fs::write(dir.join("PLAN.md"), "# one").unwrap();
    std::fs::write(dir.join("notes.txt"), "no").unwrap();
    let backend = FakeBackend::new();
    let agent = backend
        .run(&Launch {
            labels: [("muxa.dir".to_owned(), dir.display().to_string())].into(),
            ..Launch::default()
        })
        .await
        .unwrap()
        .id;
    let mut client = Client::start(&backend, 2).await;
    client.welcome().await;
    let listed = request(
        &mut client,
        json!({"type": "reader-list", "id": 1, "terminal": agent.as_str(), "kind": "docs"}),
    )
    .await;
    assert_eq!(listed["list"], json!({"entries": [{"path": "PLAN.md"}]}));
    let opened = request(
        &mut client,
        json!({"type": "reader-open", "id": 2, "terminal": agent.as_str(), "kind": "docs", "path": "PLAN.md"}),
    )
    .await;
    let reader = opened["reader"].clone();
    assert_eq!(
        opened["content"],
        json!({"path": "PLAN.md", "text": "# one"})
    );
    std::fs::write(dir.join("PLAN.md"), "# two").unwrap();
    let changed = reader_note(&mut client).await;
    assert_eq!(
        changed,
        json!({"type": "reader", "reader": reader, "content": {"path": "PLAN.md", "text": "# two"}})
    );
    std::fs::remove_file(dir.join("PLAN.md")).unwrap();
    let ended = reader_note(&mut client).await;
    assert_eq!(
        (&ended["type"], &ended["reader"]),
        (&json!("reader-ended"), &reader)
    );
    let closed = request(
        &mut client,
        json!({"type": "reader-close", "id": 3, "reader": reader}),
    )
    .await;
    assert_eq!(closed["code"], "not-found", "an ended reader is closed");
    let zipped = request(
        &mut client,
        json!({"type": "reader-folder", "id": 5, "terminal": agent.as_str(), "folder": "out"}),
    )
    .await;
    let zip = zipped["zip"].as_str().unwrap();
    assert_eq!(
        STANDARD.decode(zip).unwrap(),
        format!("out of {}", dir.display()).into_bytes()
    );

    // A terminal muxa did not start has no folder.
    let shell = terminal(&backend).await;
    let refused = request(
        &mut client,
        json!({"type": "reader-list", "id": 4, "terminal": shell.as_str(), "kind": "docs"}),
    )
    .await;
    assert_eq!(refused["code"], "bad-request");
    let refused = request(
        &mut client,
        json!({"type": "reader-folder", "id": 6, "terminal": shell.as_str(), "folder": ""}),
    )
    .await;
    assert_eq!(refused["code"], "bad-request");
    let _ = std::fs::remove_dir_all(&dir);
}

#[tokio::test]
async fn a_task_starts_with_its_loop_and_watchers_see_loop_changes() {
    let backend = FakeBackend::new();
    let mut client = Client::start(&backend, 2).await;
    client.welcome().await;
    let refused = request(
        &mut client,
        json!({"type": "start-task", "id": 1, "workspace": "w", "title": "bad",
               "loop": {"check": "rm -rf /"}}),
    )
    .await;
    assert_eq!(refused["code"], "bad-request");
    assert!(
        backend.launches().is_empty(),
        "a refused loop starts no agent"
    );
    let started = request(
        &mut client,
        json!({"type": "start-task", "id": 2, "workspace": "w", "title": "fix",
               "loop": {"check": "make test"}}),
    )
    .await;
    let agent = started["terminal"]["id"].clone();
    assert_eq!(
        request(&mut client, json!({"type": "watch", "id": 3})).await["type"],
        "reply"
    );
    let again = request(
        &mut client,
        json!({"type": "loop-start", "id": 4, "terminal": agent, "loop": {"check": "make test"}, "reset": true}),
    )
    .await;
    assert_eq!(again["loop"]["state"], "armed");
    let note = loop {
        let n = client.read_control().await;
        if n["type"] == "loops" {
            break n;
        }
    };
    assert_eq!(note["loops"][0]["check"], "make test");
    let stopped = request(
        &mut client,
        json!({"type": "loop-stop", "id": 5, "terminal": agent}),
    )
    .await;
    assert_eq!(stopped["loop"]["state"], "stopped");
    let listed = request(&mut client, json!({"type": "loops", "id": 6})).await;
    assert_eq!(listed["loops"].as_array().unwrap().len(), 1);
    let shell = terminal(&backend).await;
    let not_agent = request(
        &mut client,
        json!({"type": "loop-start", "id": 7, "terminal": shell.as_str(), "loop": {"check": "make test"}}),
    )
    .await;
    assert_eq!(not_agent["code"], "bad-request");
}

#[tokio::test]
async fn a_chats_image_is_asked_of_the_open_chat() {
    let backend = FakeBackend::new();
    let mut client = Client::start(&backend, 2).await;
    client.welcome().await;
    let fix = json!({"type": "start-task", "id": 1, "workspace": "w", "title": "fix"});
    let fix = request(&mut client, fix).await;
    let ask =
        |id: u64, path: &str| json!({"type": "chat-image", "id": id, "chat": 1, "path": path});
    let early = request(&mut client, ask(2, "shot.png")).await;
    assert_eq!(early["code"], "not-found", "no chat is open");
    let open = json!({"type": "chat-open", "id": 3, "terminal": fix["terminal"]["id"]});
    request(&mut client, open).await;
    let shot = request(&mut client, ask(4, "shot.png")).await;
    assert_eq!(
        shot["content"],
        json!({"path": "shot.png", "data": "iVBORw=="})
    );
    let gone = request(&mut client, ask(5, "gone.png")).await;
    assert_eq!(gone["code"], "bad-request");
    assert_eq!(gone["message"], "The image is not on the host.");
    request(
        &mut client,
        json!({"type": "chat-close", "id": 6, "chat": 1}),
    )
    .await;
    let closed = request(&mut client, ask(7, "shot.png")).await;
    assert_eq!(closed["code"], "not-found");
}

#[tokio::test]
async fn a_chat_opens_with_the_conversation_and_ends_with_the_agent() {
    let backend = FakeBackend::new();
    let mut client = Client::start(&backend, 2).await;
    client.welcome().await;
    let fix = request(
        &mut client,
        json!({"type": "start-task", "id": 1, "workspace": "w", "title": "fix"}),
    )
    .await;
    let opened = request(
        &mut client,
        json!({"type": "chat-open", "id": 2, "terminal": fix["terminal"]["id"]}),
    )
    .await;
    assert_eq!(opened["chat"], 1);
    assert_eq!(opened["update"]["reset"], true);
    assert_eq!(opened["update"]["entries"][0]["text"], "Clean the build");
    assert_eq!(opened["images"], true);
    assert_eq!(
        opened["update"]["prompt"]["options"][0],
        json!({"label": "Allow", "input": "1"})
    );
    let gone = request(
        &mut client,
        json!({"type": "start-task", "id": 3, "workspace": "w", "title": "gone"}),
    )
    .await;
    let second = request(
        &mut client,
        json!({"type": "chat-open", "id": 4, "terminal": gone["terminal"]["id"]}),
    )
    .await;
    assert_eq!(second["chat"], 2);
    let ended = client.read_for(Duration::from_secs(3)).await;
    let ended: Value = serde_json::from_slice(&ended.payload).unwrap();
    assert_eq!(
        ended,
        json!({"type": "chat-ended", "chat": 2, "reason": "Claude Code exited"})
    );
    let closed = request(
        &mut client,
        json!({"type": "chat-close", "id": 5, "chat": 1}),
    )
    .await;
    assert_eq!(closed["type"], "reply");
    let shell = terminal(&backend).await;
    let refused = request(
        &mut client,
        json!({"type": "chat-open", "id": 6, "terminal": shell.as_str()}),
    )
    .await;
    assert_eq!(refused["code"], "bad-request");
}

#[tokio::test]
async fn disk_asks_the_host_and_force_needs_named_paths() {
    let backend = FakeBackend::new();
    let mut client = Client::start(&backend, 2).await;
    client.welcome().await;
    let reply = request(&mut client, json!({"type": "disk", "id": 1})).await;
    assert_eq!(reply["rows"], json!([]));
    let forced = request(
        &mut client,
        json!({"type": "disk-clean", "id": 2, "force": true}),
    )
    .await;
    assert_eq!(
        (forced["type"].as_str(), forced["code"].as_str()),
        (Some("error"), Some("bad-request"))
    );
    let refused = request(&mut client, json!({"type": "disk-clean", "id": 3})).await;
    assert_eq!(refused["code"], "bad-request");
    // This host lists nothing, so the request reached it.
    let unused = request(
        &mut client,
        json!({"type": "disk-unused", "id": 4, "worktrees": true}),
    )
    .await;
    assert_eq!(unused["code"], "bad-request");
    assert_eq!(unused["message"], "this host cannot clean its disk");
}

#[tokio::test]
async fn host_groups_a_task_with_its_shell_and_watch_sends_samples() {
    let backend = FakeBackend::new();
    let labels = |role: &str| {
        [
            ("muxa.kind", "task"),
            ("muxa.role", role),
            ("muxa.dir", "/work/a"),
            ("muxa.title", "Fix the bug"),
        ]
        .into_iter()
        .map(|(k, v)| (k.to_owned(), v.to_owned()))
        .collect()
    };
    let agent = backend
        .run(&Launch {
            labels: labels("agent"),
            ..Launch::default()
        })
        .await
        .expect("agent");
    backend
        .run(&Launch {
            labels: labels("shell"),
            ..Launch::default()
        })
        .await
        .expect("shell");
    let mut client = Client::start(&backend, 2).await;
    client.welcome().await;

    let reply = request(&mut client, json!({"type": "host", "id": 1})).await;
    assert_eq!(reply["host"]["alerts"], json!(["memory"]));
    assert_eq!(
        reply["host"]["groups"],
        json!([{"kind": "task", "name": "Fix the bug", "terminal": agent.id.as_str(),
                "cpu": 0.0, "memory": 0, "processes": 2}])
    );

    let watching = request(&mut client, json!({"type": "host-watch", "id": 2})).await;
    assert_eq!(watching["type"], "reply");
    let sample = client.read_control().await;
    assert_eq!(sample["type"], "host");
    assert_eq!(sample["host"]["cpu"]["cores"], 4);
    let stopped = request(&mut client, json!({"type": "host-unwatch", "id": 3})).await;
    assert_eq!(stopped["type"], "reply");
}

#[tokio::test]
async fn workspaces_list_what_a_task_may_use() {
    let backend = FakeBackend::new();
    let mut client = Client::start(&backend, 2).await;
    client.welcome().await;
    let reply = request(&mut client, json!({"type": "workspaces", "id": 1})).await;
    assert_eq!(
        reply["workspaces"],
        json!([{"name": "Personal", "root": "/work", "repos": ["app"], "agent": "claude",
                "loop": {"checks": "any"},
                "connections": [{"name": "github", "default": true,
                    "used_by": {"routines": ["digest"], "tasks": []}, "last_used": 1_700_000_000}],
                "mcp": [{"name": "docs", "default": true,
                    "used_by": {"routines": [], "tasks": []}, "last_used": null}],
                "branches": {"app": "main"}}])
    );
}

#[tokio::test]
async fn workspaces_show_every_live_task_agent_under_each_connection_and_server() {
    let backend = FakeBackend::new();
    let mut client = Client::start(&backend, 2).await;
    client.welcome().await;
    let start = |id: u64, title: &str, extra: Value| {
        let mut msg =
            json!({"type": "start-task", "id": id, "workspace": "Personal", "title": title});
        if let (Some(m), Some(e)) = (msg.as_object_mut(), extra.as_object()) {
            m.extend(e.clone());
        }
        msg
    };
    let both = request(
        &mut client,
        start(
            1,
            "both",
            json!({"connections": ["github"], "mcp": ["docs"]}),
        ),
    )
    .await;
    let both = both["terminal"]["id"].as_str().unwrap().to_owned();
    let plain = request(&mut client, start(2, "plain", json!({}))).await;
    assert_eq!(plain["existing"], false, "{plain}");
    let again = request(
        &mut client,
        start(
            3,
            "both",
            json!({"connections": ["github"], "mcp": ["docs"]}),
        ),
    )
    .await;
    assert_eq!(again["existing"], true, "{again}");
    // Only a new agent counts as a start.
    assert_eq!(STARTED.with(|s| s.borrow().clone()), ["both", "plain"]);

    let plain = plain["terminal"]["id"].as_str().unwrap().to_owned();
    for launch in backend.launches() {
        assert_eq!(
            launch.labels.get("muxa.mcp").map(String::as_str),
            Some(r#"["docs"]"#),
            "named or not, every agent got the Workspace's server"
        );
    }
    let reply = request(&mut client, json!({"type": "workspaces", "id": 4})).await;
    let ws = &reply["workspaces"][0];
    assert_eq!(
        ws["connections"][0]["used_by"],
        json!({"routines": ["digest"], "tasks": [both, plain]})
    );
    assert_eq!(ws["mcp"][0]["used_by"]["tasks"], json!([both, plain]));

    backend
        .end(
            &TerminalId::new(&both),
            Exit {
                reason: "exited".into(),
                code: Some(0),
                signal: None,
            },
        )
        .unwrap();
    let reply = request(&mut client, json!({"type": "workspaces", "id": 5})).await;
    assert_eq!(
        reply["workspaces"][0]["connections"][0]["used_by"]["tasks"],
        json!([plain]),
        "an ended agent uses nothing"
    );
}

/// A live Task agent working in `dir`, with a branch place there and a
/// read-only one.
async fn task_agent(backend: &FakeBackend, dir: &str) -> TerminalId {
    let places = json!([{"kind": "branch", "path": dir, "branch": "fix"},
                        {"kind": "read", "path": "/src/docs"}]);
    let launch = Launch {
        name: Some("fix".into()),
        labels: [
            ("muxa.kind".to_owned(), "task".to_owned()),
            ("muxa.role".to_owned(), "agent".to_owned()),
            ("muxa.dir".to_owned(), dir.to_owned()),
            ("muxa.branch".to_owned(), "fix".to_owned()),
            ("muxa.places".to_owned(), places.to_string()),
        ]
        .into(),
        ..Launch::default()
    };
    backend.run(&launch).await.unwrap().id
}

/// A Review item for `agent`; its id.
async fn review_item(client: &mut Client, agent: &TerminalId) -> String {
    let reply = request(
        client,
        json!({"type": "task-review", "id": 90, "terminal": agent.as_str()}),
    )
    .await;
    let item = &reply["inbox"]["items"][0];
    assert_eq!(item["terminal"], agent.as_str(), "{reply}");
    item["id"].as_str().unwrap().to_owned()
}

#[tokio::test]
async fn approve_closes_the_task_unless_it_would_lose_work() {
    let backend = FakeBackend::new();
    let mut client = Client::start(&backend, 2).await;
    client.welcome().await;
    let agent = task_agent(&backend, "/work/dirty-fix").await;
    let item = review_item(&mut client, &agent).await;

    let refused = request(
        &mut client,
        json!({"type": "inbox-approve", "id": 1, "item": item}),
    )
    .await;
    assert_eq!(
        (refused["code"].as_str(), refused["message"].as_str()),
        (
            Some("would-lose-work"),
            Some("dirty has uncommitted changes")
        )
    );
    assert!(backend.get(&agent).await.unwrap().live, "nothing changed");
    assert!(CLOSED.with(|c| c.borrow().is_empty()));

    let forced = request(
        &mut client,
        json!({"type": "inbox-approve", "id": 2, "item": item, "worktree": "force"}),
    )
    .await;
    assert_eq!(forced["inbox"]["done"][0]["id"], item.as_str(), "{forced}");
    assert!(forced["inbox"]["items"].as_array().unwrap().is_empty());
    assert!(
        backend.get(&agent).await.is_err(),
        "the agent's terminal is gone"
    );
    let closed = CLOSED.with(|c| c.borrow().clone());
    assert_eq!(closed.len(), 1);
    assert_eq!(closed[0].1, WorktreeMode::Force);
    let kinds: Vec<PlaceKind> = closed[0].0.iter().map(|p| p.kind).collect();
    assert_eq!(kinds, [PlaceKind::Branch, PlaceKind::Read]);

    // A clean Task closes without force; a Todo has no Task to close.
    let clean = task_agent(&backend, "/work/fix").await;
    let item = review_item(&mut client, &clean).await;
    let ok = request(
        &mut client,
        json!({"type": "inbox-approve", "id": 3, "item": item}),
    )
    .await;
    assert_eq!(ok["type"], "reply", "{ok}");
    let todo = request(
        &mut client,
        json!({"type": "inbox-add", "id": 4, "kind": "todo", "title": "milk"}),
    )
    .await["inbox"]["items"][0]["id"]
        .clone();
    let wrong = request(
        &mut client,
        json!({"type": "inbox-approve", "id": 5, "item": todo}),
    )
    .await;
    assert_eq!(wrong["code"], "bad-request");
}

#[tokio::test]
async fn request_changes_types_the_comment_into_the_agent() {
    let backend = FakeBackend::new();
    let mut client = Client::start(&backend, 2).await;
    client.welcome().await;
    let agent = task_agent(&backend, "/work/fix").await;
    let item = review_item(&mut client, &agent).await;
    let bad = request(
        &mut client,
        json!({"type": "inbox-request-changes", "id": 1, "item": item, "comment": "no\u{1b}[201~"}),
    )
    .await;
    assert_eq!(bad["code"], "bad-request");
    let sent = request(
        &mut client,
        json!({"type": "inbox-request-changes", "id": 2, "item": item,
               "comment": "Rename it.\nAnd add a test."}),
    )
    .await;
    assert_eq!(sent["inbox"]["done"][0]["id"], item.as_str(), "{sent}");
    assert_eq!(
        backend.inputs(&agent),
        vec![
            b"\x1b[200~Rename it.\nAnd add a test.\x1b[201~".to_vec(),
            b"\r".to_vec()
        ],
        "Return is a write of its own"
    );

    let item = review_item(&mut client, &agent).await;
    request(
        &mut client,
        json!({"type": "inbox-request-changes", "id": 3, "item": item, "comment": "One more"}),
    )
    .await;
    let writes = backend.inputs(&agent);
    assert_eq!(
        writes[writes.len() - 2..],
        [b"One more".to_vec(), b"\r".to_vec()]
    );

    backend.report(&agent, "done", "codex");
    let item = review_item(&mut client, &agent).await;
    request(
        &mut client,
        json!({"type": "inbox-request-changes", "id": 4, "item": item, "comment": "One more"}),
    )
    .await;
    let writes = backend.inputs(&agent);
    assert_eq!(
        writes[writes.len() - 2..],
        [b"\x1b[200~One more\x1b[201~".to_vec(), b"\r".to_vec()],
        "Codex gets one line as a marked paste"
    );
}

#[tokio::test]
async fn a_reply_starts_an_ended_or_paused_agent_again() {
    let backend = FakeBackend::new();
    let inbox = Arc::new(Inbox::memory());
    let sessions = Arc::new(Sessions::new());
    let mut client = Client::connect_with(&backend, &sessions, &inbox, PARK, hello(None)).await;
    client.welcome().await;
    let agent = task_agent(&backend, "/work/fix").await;
    let item = review_item(&mut client, &agent).await;
    let other = NewItem {
        kind: ItemKind::Failed,
        title: "The agent of fix stopped".into(),
        note: None,
        workspace: None,
        due: None,
        source: "task".into(),
        key: None,
        once: false,
        terminal: Some(agent.as_str().into()),
        routine: None,
        place: None,
        extra: Default::default(),
    };
    let other = inbox.change(|b, now| b.add(other, now)).unwrap().unwrap();
    backend
        .end(
            &agent,
            Exit {
                reason: "exited".into(),
                code: Some(0),
                signal: None,
            },
        )
        .unwrap();

    let sent = request(
        &mut client,
        json!({"type": "inbox-request-changes", "id": 1, "item": item, "comment": "Add a test"}),
    )
    .await;
    assert_eq!(sent["inbox"]["done"][0]["id"], item.as_str(), "{sent}");
    let launch = backend.launches().last().cloned().unwrap();
    assert_eq!(launch.argv, ["agent", "--again", "Add a test"]);
    assert!(backend.get(&agent).await.is_err(), "the ended one is gone");

    // The Task's other item follows the new agent, and takes a reply too.
    let second = inbox.item(&other).unwrap().terminal.unwrap();
    assert_ne!(second, agent.as_str());
    request(
        &mut client,
        json!({"type": "pause-task", "id": 2, "terminal": second}),
    )
    .await;
    let sent = request(
        &mut client,
        json!({"type": "inbox-request-changes", "id": 3, "item": other, "comment": "Go on"}),
    )
    .await;
    assert_eq!(sent["inbox"]["done"][0]["id"], other.as_str(), "{sent}");
    let launch = backend.launches().last().cloned().unwrap();
    assert_eq!(launch.argv, ["agent", "--again", "Go on"]);
    let listed = request(&mut client, json!({"type": "paused-tasks", "id": 4})).await;
    assert_eq!(listed["paused"], json!([]));
}

/// ADR 0132: the user writes to a Task without an item and without its terminal on screen.
#[tokio::test]
async fn a_message_to_a_task_is_logged_and_starts_a_stopped_agent_again() {
    let backend = FakeBackend::new();
    let mut client = Client::start(&backend, 2).await;
    client.welcome().await;
    let started = request(
        &mut client,
        json!({"type": "start-task", "id": 1, "workspace": "w", "title": "one",
               "places": [{"kind": "branch", "repo": "/src/app", "branch": "one"}]}),
    )
    .await;
    let first = started["terminal"]["id"].as_str().unwrap().to_owned();
    let agent = TerminalId::new(first.clone());
    let item = review_item(&mut client, &agent).await;
    let say = |id: u64, terminal: &str, text: &str| json!({"type": "task-message", "id": id, "terminal": terminal, "text": text});

    let sent = request(&mut client, say(2, &first, "Add a test")).await;
    assert_eq!(sent["terminal"]["id"], first.as_str(), "{sent}");
    assert_eq!(
        backend.inputs(&agent),
        [b"Add a test".to_vec(), b"\r".to_vec()]
    );
    let inbox = request(&mut client, json!({"type": "inbox", "id": 3})).await;
    assert_eq!(
        inbox["inbox"]["done"][0]["id"],
        item.as_str(),
        "the open review is answered"
    );

    backend.set_status(&agent, "blocked");
    let menu = request(&mut client, say(4, &first, "1")).await;
    assert_eq!(menu["code"], "conflict", "{menu}");
    assert_eq!(
        backend.inputs(&agent).len(),
        2,
        "nothing typed into the menu"
    );

    request(
        &mut client,
        json!({"type": "pause-task", "id": 5, "terminal": first}),
    )
    .await;
    let again = request(&mut client, say(6, &first, "Go on")).await;
    let second = again["terminal"]["id"].as_str().unwrap();
    assert_ne!(second, first, "{again}");
    assert_eq!(
        backend.launches().last().unwrap().argv,
        ["agent", "--again", "Go on"]
    );

    let thread = request(
        &mut client,
        json!({"type": "thread", "id": 7, "thread": "th1"}),
    )
    .await;
    assert_eq!(thread["thread"]["tasks"][0]["terminal"], second);
    let replies: Vec<_> = thread["log"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|e| e["kind"] == "reply")
        .map(|e| e["text"].as_str().unwrap())
        .collect();
    assert_eq!(replies, ["Add a test", "Go on"]);
}

#[tokio::test]
async fn a_message_to_a_task_needs_text_and_a_known_task() {
    let backend = FakeBackend::new();
    let mut client = Client::start(&backend, 2).await;
    client.welcome().await;
    let agent = task_agent(&backend, "/work/fix").await;
    let empty = json!({"type": "task-message", "id": 1, "terminal": agent.as_str(), "text": " "});
    assert_eq!(request(&mut client, empty).await["code"], "bad-request");
    let gone = json!({"type": "task-message", "id": 2, "terminal": "t99", "text": "Go on"});
    assert_eq!(request(&mut client, gone).await["code"], "not-found");
    assert!(backend.inputs(&agent).is_empty());
}

#[tokio::test]
async fn a_reply_is_not_typed_into_a_menu() {
    let backend = FakeBackend::new();
    let mut client = Client::start(&backend, 2).await;
    client.welcome().await;
    let agent = task_agent(&backend, "/work/fix").await;
    let item = review_item(&mut client, &agent).await;
    backend.set_status(&agent, "blocked");
    let refused = request(
        &mut client,
        json!({"type": "inbox-request-changes", "id": 1, "item": item, "comment": "1"}),
    )
    .await;
    assert_eq!(refused["code"], "conflict", "{refused}");
    assert!(backend.inputs(&agent).is_empty());
}

#[tokio::test]
async fn retry_runs_again_what_made_the_failed_item() {
    let backend = FakeBackend::new();
    let inbox = Arc::new(Inbox::memory());
    let failed = |title: &str, terminal: Option<String>, routine: Option<&str>| NewItem {
        kind: ItemKind::Failed,
        title: title.into(),
        note: None,
        workspace: None,
        due: None,
        source: "task".into(),
        key: None,
        once: false,
        terminal,
        routine: routine.map(|name| RoutineRef {
            workspace: "Personal".into(),
            name: name.into(),
        }),
        place: None,
        extra: Default::default(),
    };
    let add = |new| inbox.change(|b, now| b.add(new, now)).unwrap().unwrap();
    let busy = add(failed("digest failed", None, Some("digest")));
    let audit = add(failed("audit failed", None, Some("audit")));
    let agent = task_agent(&backend, "/work/fix").await;
    backend
        .end(
            &agent,
            Exit {
                reason: "exited".into(),
                code: Some(1),
                signal: None,
            },
        )
        .unwrap();
    let stopped = add(failed(
        "The agent of fix stopped",
        Some(agent.as_str().into()),
        None,
    ));
    let capture = add(failed("odd", None, None));
    let sessions = Arc::new(Sessions::new());
    let mut client = Client::connect_with(&backend, &sessions, &inbox, PARK, hello(None)).await;
    client.welcome().await;

    let conflict = request(
        &mut client,
        json!({"type": "inbox-retry", "id": 1, "item": busy}),
    )
    .await;
    assert_eq!(conflict["code"], "conflict");
    let ran = request(
        &mut client,
        json!({"type": "inbox-retry", "id": 2, "item": audit}),
    )
    .await;
    assert_eq!(ran["inbox"]["done"][0]["id"], audit.as_str(), "{ran}");

    let restarted = request(
        &mut client,
        json!({"type": "inbox-retry", "id": 3, "item": stopped}),
    )
    .await;
    assert_eq!(
        restarted["inbox"]["done"][0]["id"],
        stopped.as_str(),
        "{restarted}"
    );
    let launch = backend.launches().last().cloned().unwrap();
    assert_eq!(launch.argv, ["agent", "--again"]);
    assert_eq!(STARTED.with(|s| s.borrow().clone()), ["fix"]);
    assert_eq!(
        launch.labels.get("muxa.dir").map(String::as_str),
        Some("/work/fix")
    );
    assert!(
        backend.get(&agent).await.is_err(),
        "the ended terminal is removed"
    );

    let nothing = request(
        &mut client,
        json!({"type": "inbox-retry", "id": 4, "item": capture}),
    )
    .await;
    assert_eq!(nothing["code"], "bad-request");
}

#[tokio::test]
async fn retry_starts_a_live_agents_task_loop_over() {
    let backend = FakeBackend::new();
    let inbox = Arc::new(Inbox::memory());
    let sessions = Arc::new(Sessions::new());
    let mut client = Client::connect_with(&backend, &sessions, &inbox, PARK, hello(None)).await;
    client.welcome().await;
    let started = request(
        &mut client,
        json!({"type": "start-task", "id": 1, "workspace": "Personal", "title": "fix",
               "loop": {"check": "make test"}}),
    )
    .await;
    let agent = started["terminal"]["id"].as_str().unwrap().to_owned();
    assert!(RESETS.with(|r| r.borrow().is_empty()));
    let item = |terminal: &str| NewItem {
        kind: ItemKind::Failed,
        title: "The loop of fix gave up".into(),
        note: None,
        workspace: None,
        due: None,
        source: "task".into(),
        key: None,
        once: false,
        terminal: Some(terminal.to_owned()),
        routine: None,
        place: None,
        extra: Default::default(),
    };
    let failed = inbox
        .change(|b, now| b.add(item(&agent), now))
        .unwrap()
        .unwrap();

    let retried = request(
        &mut client,
        json!({"type": "inbox-retry", "id": 2, "item": failed}),
    )
    .await;
    assert_eq!(
        retried["inbox"]["done"][0]["id"],
        failed.as_str(),
        "{retried}"
    );
    assert_eq!(RESETS.with(|r| r.borrow().clone()), [agent.as_str()]);
    assert_eq!(backend.launches().len(), 1, "the live agent keeps running");
    assert!(backend.get(&TerminalId::new(&agent)).await.unwrap().live);

    // A live agent without a loop has nothing to retry.
    let bare = task_agent(&backend, "/work/bare").await;
    let failed = inbox
        .change(|b, now| b.add(item(bare.as_str()), now))
        .unwrap()
        .unwrap();
    let refused = request(
        &mut client,
        json!({"type": "inbox-retry", "id": 3, "item": failed}),
    )
    .await;
    assert_eq!(refused["code"], "bad-request", "{refused}");
}

#[tokio::test]
async fn a_tasks_shells_start_in_its_place_and_only_they_close() {
    let backend = FakeBackend::new();
    let mut client = Client::start(&backend, 2).await;
    client.welcome().await;
    let agent = task_agent(&backend, "/work/fix").await;

    let started = request(
        &mut client,
        json!({"type": "task-shell", "id": 1, "terminal": agent.as_str()}),
    )
    .await;
    let shell = started["terminal"].clone();
    assert_eq!(shell["labels"]["muxa.role"], "shell", "{started}");
    assert_eq!(shell["labels"]["muxa.kind"], "task");
    assert_eq!(shell["labels"]["muxa.dir"], "/work/fix");
    assert_eq!(shell["name"], "fix-sh");
    let launch = backend.launches().pop().unwrap();
    assert_eq!(
        launch.cwd.as_deref(),
        Some(std::path::Path::new("/work/fix"))
    );
    assert_eq!(launch.argv, ["/bin/sh", "-l"]);
    assert!(launch.env.is_empty(), "a shell gets no secrets");

    // A shell beside a shell, or beside nothing, is refused.
    let wrong = request(
        &mut client,
        json!({"type": "task-shell", "id": 2, "terminal": shell["id"]}),
    )
    .await;
    assert_eq!(wrong["code"], "bad-request");
    // A taken name gets a number from the backend, as herdr-core needs.
    for (id, name) in [(3, "fix-sh-2"), (4, "fix-sh-3")] {
        let more = request(
            &mut client,
            json!({"type": "task-shell", "id": id, "terminal": agent.as_str()}),
        )
        .await;
        assert_eq!(more["type"], "reply", "{more}");
        assert_eq!(more["terminal"]["name"], name);
    }
    let fourth = request(
        &mut client,
        json!({"type": "task-shell", "id": 5, "terminal": agent.as_str()}),
    )
    .await;
    assert_eq!(fourth["code"], "conflict", "three shells per Task");

    let agent_close = request(
        &mut client,
        json!({"type": "close-terminal", "id": 6, "terminal": agent.as_str()}),
    )
    .await;
    assert_eq!(
        agent_close["code"], "bad-request",
        "the agent never closes this way"
    );
    assert!(backend.get(&agent).await.unwrap().live);
    let closed = request(
        &mut client,
        json!({"type": "close-terminal", "id": 7, "terminal": shell["id"]}),
    )
    .await;
    assert_eq!(closed["type"], "reply", "{closed}");
    let id = TerminalId::new(shell["id"].as_str().unwrap().to_owned());
    assert!(
        backend.get(&id).await.is_err(),
        "the shell's terminal is gone"
    );
}

#[tokio::test]
async fn approving_a_task_ends_its_shells() {
    let backend = FakeBackend::new();
    let mut client = Client::start(&backend, 2).await;
    client.welcome().await;
    let agent = task_agent(&backend, "/work/fix").await;
    let started = request(
        &mut client,
        json!({"type": "task-shell", "id": 1, "terminal": agent.as_str()}),
    )
    .await;
    let shell = TerminalId::new(started["terminal"]["id"].as_str().unwrap().to_owned());
    let item = review_item(&mut client, &agent).await;
    let ok = request(
        &mut client,
        json!({"type": "inbox-approve", "id": 2, "item": item}),
    )
    .await;
    assert_eq!(ok["type"], "reply", "{ok}");
    assert!(
        backend.get(&shell).await.is_err(),
        "the shell went with the Task"
    );
}

#[tokio::test]
async fn close_task_ends_a_task_without_its_item() {
    let backend = FakeBackend::new();
    let mut client = Client::start(&backend, 2).await;
    client.welcome().await;
    let dirty = task_agent(&backend, "/work/dirty-fix").await;
    let refused = request(
        &mut client,
        json!({"type": "close-task", "id": 1, "terminal": dirty.as_str()}),
    )
    .await;
    assert_eq!(refused["code"], "would-lose-work", "{refused}");
    assert!(backend.get(&dirty).await.unwrap().live, "nothing changed");

    let agent = task_agent(&backend, "/work/fix").await;
    let item = review_item(&mut client, &agent).await;
    let closed = request(
        &mut client,
        json!({"type": "close-task", "id": 2, "terminal": agent.as_str()}),
    )
    .await;
    assert_eq!(closed["inbox"]["done"][0]["id"], item.as_str(), "{closed}");
    assert!(
        backend.get(&agent).await.is_err(),
        "the agent's terminal is gone"
    );

    let shell = terminal(&backend).await;
    let wrong = request(
        &mut client,
        json!({"type": "close-task", "id": 3, "terminal": shell.as_str()}),
    )
    .await;
    assert_eq!(wrong["code"], "bad-request");
}

#[tokio::test]
async fn an_upload_goes_to_the_tasks_folder_by_the_host() {
    let backend = FakeBackend::new();
    let mut client = Client::start(&backend, 2).await;
    client.welcome().await;
    let agent = task_agent(&backend, "/work/fix").await;
    // "build log" in base64.
    let ok = request(
        &mut client,
        json!({"type": "upload", "id": 1, "terminal": agent.as_str(), "name": "build.log", "data": "YnVpbGQgbG9n"}),
    )
    .await;
    assert_eq!(ok["path"], ".muxa/uploads/build.log", "{ok}");
    let written = UPLOADS.with(|u| u.borrow().clone());
    assert_eq!(
        written,
        [(
            "/work/fix".into(),
            "build.log".to_owned(),
            b"build log".to_vec()
        )]
    );

    let refusals = [
        json!({"name": "../x", "data": "eA=="}),
        json!({"name": ".env", "data": "eA=="}),
        json!({"name": "x", "data": "not base64!"}),
    ];
    for (n, fields) in refusals.into_iter().enumerate() {
        let mut msg = json!({"type": "upload", "id": 10 + n, "terminal": agent.as_str()});
        msg.as_object_mut()
            .unwrap()
            .extend(fields.as_object().unwrap().clone());
        let refused = request(&mut client, msg).await;
        assert_eq!(refused["code"], "bad-request", "{refused}");
    }
    let plain = terminal(&backend).await;
    let wrong = request(
        &mut client,
        json!({"type": "upload", "id": 20, "terminal": plain.as_str(), "name": "x", "data": "eA=="}),
    )
    .await;
    assert_eq!(
        wrong["code"], "bad-request",
        "only a Task's terminal takes files"
    );
    let typo = request(
        &mut client,
        json!({"type": "upload", "id": 21, "terminal": 7, "name": "x", "data": "c2VjcmV0"}),
    )
    .await;
    let message = typo["message"].as_str().unwrap_or_default();
    assert!(
        !message.contains("c2VjcmV0"),
        "a bad upload never echoes its bytes: {message}"
    );
    assert_eq!(UPLOADS.with(|u| u.borrow().len()), 1);
}

/// An image goes up before the message that starts a paused Task again (ADR 0133).
#[tokio::test]
async fn an_upload_reaches_a_paused_tasks_folder() {
    let backend = FakeBackend::new();
    let mut client = Client::start(&backend, 2).await;
    client.welcome().await;
    let agent = task_agent(&backend, "/work/fix").await;
    request(
        &mut client,
        json!({"type": "pause-task", "id": 1, "terminal": agent.as_str()}),
    )
    .await;
    let ok = request(
        &mut client,
        json!({"type": "upload", "id": 2, "terminal": agent.as_str(), "name": "a.png", "data": "eA=="}),
    )
    .await;
    assert_eq!(ok["path"], ".muxa/uploads/a.png", "{ok}");
    let dirs = UPLOADS.with(|u| u.borrow().iter().map(|w| w.0.clone()).collect::<Vec<_>>());
    assert_eq!(dirs, [std::path::PathBuf::from("/work/fix")]);
}

/// Sends `msg` and reads until its reply and a `paused` notification came.
async fn request_paused(client: &mut Client, msg: Value) -> (Value, Value) {
    client.control(msg).await;
    let (mut reply, mut note) = (None, None);
    while reply.is_none() || note.is_none() {
        let m = client.read_control().await;
        match m["type"].as_str() {
            Some("reply" | "error") => reply = Some(m),
            Some("paused") => note = Some(m),
            _ => {}
        }
    }
    (reply.unwrap(), note.unwrap())
}

#[tokio::test]
async fn a_paused_task_keeps_its_items_and_resumes_where_it_worked() {
    let backend = FakeBackend::new();
    let inbox = Arc::new(Inbox::memory());
    let sessions = Arc::new(Sessions::new());
    let watched = watch_with(&backend, &inbox, &sessions).await;
    let mut client = Client::connect_with(&backend, &sessions, &inbox, PARK, hello(None)).await;
    client.welcome().await;
    let agent = task_agent(&backend, "/work/fix").await;
    backend.exit_on_kill(&agent, hung_up());
    let shell = request(
        &mut client,
        json!({"type": "task-shell", "id": 1, "terminal": agent.as_str()}),
    )
    .await;
    let shell = TerminalId::new(shell["terminal"]["id"].as_str().unwrap().to_owned());
    let item = review_item(&mut client, &agent).await;
    request(
        &mut client,
        json!({"type": "loop-start", "id": 2, "terminal": agent.as_str(),
               "loop": {"check": "make test"}}),
    )
    .await;
    request(&mut client, json!({"type": "watch", "id": 3})).await;

    let (paused, note) = request_paused(
        &mut client,
        json!({"type": "pause-task", "id": 4, "terminal": agent.as_str()}),
    )
    .await;
    let record = &paused["paused"];
    assert_eq!(record["terminal"]["id"], agent.as_str(), "{paused}");
    assert_eq!(record["terminal"]["live"], false);
    assert_eq!(record["terminal"]["labels"]["muxa.dir"], "/work/fix");
    assert_eq!(record["loop"]["check"], "make test");
    assert_eq!(
        record["terminal"]["state_since_ms"].as_u64(),
        record["paused_at"].as_u64().map(|s| s * 1000)
    );
    assert_eq!(note["paused"][0], *record);
    assert!(backend.get(&agent).await.is_err(), "the agent is gone");
    assert!(backend.get(&shell).await.is_err(), "its shell is gone");
    assert_eq!(
        LOOPS.with(|l| l.borrow()[agent.as_str()].state.clone()),
        "stopped"
    );
    assert!(
        CLOSED.with(|c| c.borrow().is_empty()),
        "no place is removed"
    );
    let listed = request(&mut client, json!({"type": "paused-tasks", "id": 5})).await;
    assert_eq!(listed["paused"][0], *record);
    let again = request(
        &mut client,
        json!({"type": "pause-task", "id": 6, "terminal": agent.as_str()}),
    )
    .await;
    assert_eq!(again["paused"], *record, "pausing again changes nothing");

    let (resumed, note) = request_paused(
        &mut client,
        json!({"type": "resume-task", "id": 7, "terminal": agent.as_str()}),
    )
    .await;
    let new = resumed["terminal"]["id"].as_str().unwrap().to_owned();
    assert_eq!(resumed["existing"], false, "{resumed}");
    assert_ne!(new, agent.as_str());
    assert_eq!(note["paused"], json!([]));
    let launch = backend.launches().last().cloned().unwrap();
    assert_eq!(launch.argv, ["agent", "--again"]);
    assert_eq!(launch.labels["muxa.dir"], "/work/fix");
    let open = inbox.item(&item).unwrap();
    assert_eq!(
        open.terminal.as_deref(),
        Some(new.as_str()),
        "the item follows"
    );
    assert_eq!(LOOPS.with(|l| l.borrow()[&new].state.clone()), "armed");
    assert!(
        RESETS.with(|r| r.borrow().is_empty()),
        "the attempts are kept"
    );
    assert!(
        inbox
            .view()
            .items
            .iter()
            .all(|i| i.kind != ItemKind::Failed),
        "a pause is no failure"
    );
    let gone = request(
        &mut client,
        json!({"type": "resume-task", "id": 8, "terminal": agent.as_str()}),
    )
    .await;
    assert_eq!(gone["code"], "not-found");
    watched.abort();
}

/// Runs the Task watch on `backend` with the server's `sessions`.
async fn watch_with(
    backend: &FakeBackend,
    inbox: &Arc<Inbox>,
    sessions: &Arc<Sessions>,
) -> JoinHandle<Result<(), muxa_backend::BackendError>> {
    let (b, i, s) = (backend.clone(), Arc::clone(inbox), Arc::clone(sessions));
    let watched = tokio::spawn(async move { watch_tasks(&b, &i, &s, None).await });
    tokio::time::sleep(Duration::from_millis(50)).await;
    watched
}

/// How a `sh -c` wrapper ends on the hang-up: code 129, not the signal.
fn hung_up() -> Exit {
    Exit {
        reason: "exited".into(),
        code: Some(129),
        signal: None,
    }
}

#[tokio::test]
async fn an_agent_muxa_ends_is_no_failure_but_its_own_129_is() {
    let backend = FakeBackend::new();
    let inbox = Arc::new(Inbox::memory());
    let sessions = Arc::new(Sessions::new());
    let watched = watch_with(&backend, &inbox, &sessions).await;
    let mut client = Client::connect_with(&backend, &sessions, &inbox, PARK, hello(None)).await;
    client.welcome().await;
    let closed = task_agent(&backend, "/work/fix").await;
    backend.exit_on_kill(&closed, hung_up());
    let reply = request(
        &mut client,
        json!({"type": "close-task", "id": 1, "terminal": closed.as_str()}),
    )
    .await;
    assert_eq!(reply["type"], "reply", "{reply}");

    let crashed = task_agent(&backend, "/work/crash").await;
    backend.end(&crashed, hung_up()).unwrap();
    tokio::time::sleep(Duration::from_millis(100)).await;
    let view = inbox.view();
    // close-task marks the Task's items Done, so a Failed item made by
    // mistake would sit in Done.
    let failed: Vec<_> = (view.items.into_iter())
        .chain(view.done)
        .filter(|i| i.kind == ItemKind::Failed)
        .map(|i| i.terminal)
        .collect();
    assert_eq!(failed, [Some(crashed.as_str().to_owned())]);
    watched.abort();
}

#[tokio::test]
async fn restart_task_turns_claude_in_chrome_on_and_off_and_keeps_the_task() {
    let backend = FakeBackend::new();
    let inbox = Arc::new(Inbox::memory());
    let sessions = Arc::new(Sessions::new());
    let mut client = Client::connect_with(&backend, &sessions, &inbox, PARK, hello(None)).await;
    client.welcome().await;
    let agent = task_agent(&backend, "/work/fix").await;
    let item = review_item(&mut client, &agent).await;

    let on = request(
        &mut client,
        json!({"type": "restart-task", "id": 1, "terminal": agent.as_str(), "chrome": true}),
    )
    .await;
    let new = on["terminal"]["id"].as_str().unwrap().to_owned();
    assert_eq!(on["existing"], false, "{on}");
    assert_eq!(on["terminal"]["labels"]["muxa.chrome"], "on");
    assert_eq!(on["terminal"]["labels"]["muxa.dir"], "/work/fix");
    assert!(backend.get(&agent).await.is_err(), "the old agent is gone");
    assert_eq!(
        inbox.item(&item).unwrap().terminal.as_deref(),
        Some(new.as_str())
    );
    let listed = request(&mut client, json!({"type": "paused-tasks", "id": 2})).await;
    assert_eq!(listed["paused"], json!([]), "no pause is left");

    let off = request(
        &mut client,
        json!({"type": "restart-task", "id": 3, "terminal": new, "chrome": false}),
    )
    .await;
    assert!(
        off["terminal"]["labels"].get("muxa.chrome").is_none(),
        "{off}"
    );
    let gone = request(
        &mut client,
        json!({"type": "restart-task", "id": 4, "terminal": "nope", "chrome": true}),
    )
    .await;
    assert_eq!(gone["code"], "not-found", "{gone}");
}

#[tokio::test]
async fn close_task_closes_a_paused_task_unless_it_would_lose_work() {
    let backend = FakeBackend::new();
    let mut client = Client::start(&backend, 2).await;
    client.welcome().await;
    let dirty = task_agent(&backend, "/work/dirty-fix").await;
    let agent = task_agent(&backend, "/work/fix").await;
    let item = review_item(&mut client, &agent).await;
    for (id, t) in [(1, &dirty), (2, &agent)] {
        let paused = request(
            &mut client,
            json!({"type": "pause-task", "id": id, "terminal": t.as_str()}),
        )
        .await;
        assert_eq!(paused["type"], "reply", "{paused}");
    }

    let refused = request(
        &mut client,
        json!({"type": "close-task", "id": 3, "terminal": dirty.as_str()}),
    )
    .await;
    assert_eq!(refused["code"], "would-lose-work", "{refused}");
    let closed = request(
        &mut client,
        json!({"type": "close-task", "id": 4, "terminal": agent.as_str()}),
    )
    .await;
    assert_eq!(closed["inbox"]["done"][0]["id"], item.as_str(), "{closed}");
    assert_eq!(
        CLOSED.with(|c| c.borrow()[0].0[0].path.clone()),
        "/work/fix"
    );
    let listed = request(&mut client, json!({"type": "paused-tasks", "id": 5})).await;
    let ids: Vec<&str> = listed["paused"]
        .as_array()
        .unwrap()
        .iter()
        .map(|p| p["terminal"]["id"].as_str().unwrap())
        .collect();
    assert_eq!(ids, [dirty.as_str()], "only the dirty one stays paused");

    let forced = request(
        &mut client,
        json!({"type": "close-task", "id": 6, "terminal": dirty.as_str(), "worktree": "force"}),
    )
    .await;
    assert_eq!(forced["type"], "reply", "{forced}");
    let last = CLOSED.with(|c| c.borrow().last().cloned().unwrap());
    assert_eq!(
        (last.0[0].path.as_str(), last.1),
        ("/work/dirty-fix", WorktreeMode::Force)
    );
    let listed = request(&mut client, json!({"type": "paused-tasks", "id": 7})).await;
    assert_eq!(listed["paused"], json!([]));
}

#[tokio::test]
async fn pause_and_close_stop_what_a_task_left_in_its_own_places() {
    let backend = FakeBackend::new();
    let mut client = Client::start(&backend, 2).await;
    client.welcome().await;
    let agent = task_agent(&backend, "/work/fix").await;
    let paused = request(
        &mut client,
        json!({"type": "pause-task", "id": 1, "terminal": agent.as_str()}),
    )
    .await;
    assert_eq!(paused["type"], "reply", "{paused}");
    let stopped = STOPPED.with(|s| s.borrow().clone());
    assert_eq!(stopped, [["/work/fix"]], "never the read place");

    let closed = request(
        &mut client,
        json!({"type": "close-task", "id": 2, "terminal": agent.as_str()}),
    )
    .await;
    assert_eq!(closed["type"], "reply", "{closed}");
    assert_eq!(
        STOPPED.with(|s| s.borrow().len()),
        2,
        "closing the paused Task stops them again"
    );

    // Two Tasks work in one place: closing one stops nothing there.
    let one = task_agent(&backend, "/work/shared").await;
    let _other = task_agent(&backend, "/work/shared").await;
    let closed = request(
        &mut client,
        json!({"type": "close-task", "id": 3, "terminal": one.as_str()}),
    )
    .await;
    assert_eq!(closed["type"], "reply", "{closed}");
    assert_eq!(STOPPED.with(|s| s.borrow().len()), 2);
}

#[tokio::test]
async fn a_close_that_cannot_remove_its_places_keeps_the_task_paused() {
    let backend = FakeBackend::new();
    let mut client = Client::start(&backend, 2).await;
    client.welcome().await;
    let agent = task_agent(&backend, "/work/stuck").await;
    let item = review_item(&mut client, &agent).await;
    for id in [1, 2] {
        let failed = request(
            &mut client,
            json!({"type": "close-task", "id": id, "terminal": agent.as_str()}),
        )
        .await;
        assert_eq!(failed["type"], "error", "{failed}");
        let message = failed["message"].as_str().unwrap();
        assert!(message.contains("Directory not empty"), "{message}");
        assert!(message.contains("close it again to retry"), "{message}");
    }
    let listed = request(&mut client, json!({"type": "paused-tasks", "id": 3})).await;
    assert_eq!(
        listed["paused"][0]["terminal"]["id"],
        agent.as_str(),
        "{listed}"
    );
    let inbox = request(&mut client, json!({"type": "inbox", "id": 4})).await;
    assert_eq!(
        inbox["inbox"]["items"][0]["id"],
        item.as_str(),
        "its item stays open"
    );
}

#[tokio::test]
async fn a_task_started_in_a_paused_place_ends_the_pause() {
    let backend = FakeBackend::new();
    let inbox = Arc::new(Inbox::memory());
    let sessions = Arc::new(Sessions::new());
    let mut client = Client::connect_with(&backend, &sessions, &inbox, PARK, hello(None)).await;
    client.welcome().await;
    let agent = task_agent(&backend, "/work/fix").await;
    let item = review_item(&mut client, &agent).await;
    request(
        &mut client,
        json!({"type": "pause-task", "id": 1, "terminal": agent.as_str()}),
    )
    .await;

    let started = request(
        &mut client,
        json!({"type": "start-task", "id": 2, "workspace": "Personal", "title": "fix",
               "places": [{"kind": "existing", "path": "/work/fix"}]}),
    )
    .await;
    let new = started["terminal"]["id"].as_str().unwrap();
    assert_eq!(inbox.item(&item).unwrap().terminal.as_deref(), Some(new));
    let listed = request(&mut client, json!({"type": "paused-tasks", "id": 3})).await;
    assert_eq!(listed["paused"], json!([]));
}

#[tokio::test]
async fn only_a_tasks_agent_pauses() {
    let backend = FakeBackend::new();
    let mut client = Client::start(&backend, 2).await;
    client.welcome().await;
    let other = terminal(&backend).await;
    let wrong = request(
        &mut client,
        json!({"type": "pause-task", "id": 1, "terminal": other.as_str()}),
    )
    .await;
    assert_eq!(wrong["code"], "bad-request", "{wrong}");
    assert!(backend.get(&other).await.unwrap().live);
    let gone = request(
        &mut client,
        json!({"type": "pause-task", "id": 2, "terminal": "t-none"}),
    )
    .await;
    assert_eq!(gone["code"], "not-found");
}

#[tokio::test]
async fn a_request_the_server_does_not_know_gets_its_id_back() {
    let backend = FakeBackend::new();
    let mut client = Client::start(&backend, 2).await;
    client.welcome().await;
    let unknown = request(&mut client, json!({"type": "from-the-future", "id": 7})).await;
    assert_eq!(
        (
            unknown["type"].as_str(),
            unknown["id"].as_u64(),
            unknown["code"].as_str()
        ),
        (Some("error"), Some(7), Some("bad-request")),
        "{unknown}"
    );
}

/// ADR 0103 §7: one login terminal per subscription, labelled so clients
/// find it; asking again opens the same one.
#[tokio::test]
async fn a_subscriptions_login_runs_once_in_its_own_terminal() {
    let backend = FakeBackend::new();
    let mut client = Client::start(&backend, 2).await;
    client.welcome().await;
    let started = request(
        &mut client,
        json!({"type": "login-start", "id": 1, "subscription": "work"}),
    )
    .await;
    let t = started["terminal"].clone();
    assert_eq!(t["labels"]["muxa.kind"], "login", "{started}");
    assert_eq!(t["labels"]["muxa.subscription"], "work");
    assert_eq!(started["existing"], false);
    let launch = backend.launches().pop().unwrap();
    assert_eq!(launch.argv, ["/bin/sh", "-l", "-c", "claude"]);
    assert_eq!(launch.env["CLAUDE_CONFIG_DIR"], "/home/me/.claude-work");
    let again = request(
        &mut client,
        json!({"type": "login-start", "id": 2, "subscription": "work"}),
    )
    .await;
    assert_eq!(
        (again["existing"].clone(), again["terminal"]["id"].clone()),
        (json!(true), t["id"].clone())
    );
    assert_eq!(backend.launches().len(), 1);
    let unknown = request(
        &mut client,
        json!({"type": "login-start", "id": 3, "subscription": "nope"}),
    )
    .await;
    assert_eq!(unknown["code"], "bad-request", "{unknown}");
}
