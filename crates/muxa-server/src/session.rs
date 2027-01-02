//! One client connection: the handshake, then control requests on channel 0
//! and terminal frames on the channels the client attached.

use std::collections::{HashMap, HashSet};
use std::io::Read;
use std::time::Duration;

use base64::Engine;
use base64::engine::general_purpose::STANDARD;
use muxa_backend::{
    BackendError, Change, ChangeStream, Labels, SessionBackend, Size, TerminalId, TerminalInfo,
};
use muxa_inbox::Inbox;
use muxa_protocol::v2::{
    self, ClientMsg, DiffScope, ErrorCode, Frame, Kind, Reply, Resume, ResumeChannel, Resumed,
    ServerMsg,
};
use tokio::io::{AsyncRead, AsyncWrite};
use tokio::sync::{broadcast, mpsc, oneshot, watch};

use crate::attachment::{Attachment, Checked, Cmd, Link};
use crate::close_thread;
use crate::on_purpose::EndedOnPurpose;
use crate::opened::Opened;
use crate::plans::Denied;
use crate::reader::{self, ReaderOpen, Readers};
use crate::sessions::{Handle, Sessions};
use crate::tasks::{self, Host, TaskError, TaskSpec};
use crate::threads::{Threads, kept};
use crate::uploads;
use crate::wire::{self, Incoming};
use crate::{filing, logins, message_images, projects, shells, workspace_bot};
use crate::{inbox, item_actions, migrate, paused, task_actions, task_items, usage};

/// The most scrollback lines one attach may ask for.
const MAX_HISTORY: u32 = 10_000;

/// How often followed conversations are read again.
const CHAT_TICK: Duration = Duration::from_millis(700);
/// How often a `host-watch` gets a new sample (ADR 0105).
const HOST_TICK: Duration = Duration::from_secs(10);

/// How long a client's attachments wait for its resume.
pub const PARK: Duration = Duration::from_secs(10 * 60);

pub struct Config {
    /// `muxa 0.1.0`, sent in `welcome`.
    pub server: String,
    /// `herdr-core 0.1.21`, sent in `welcome`; None without one (ADR 0111).
    pub backend: Option<String>,
    /// [`PARK`], shorter in tests.
    pub park: Duration,
    /// The host's identity, sent in `welcome` (ADR 0109).
    pub host: Option<v2::HostInfo>,
}

#[derive(Debug, thiserror::Error)]
pub enum ServeError {
    #[error("the client sent no hello")]
    NoHello,
    #[error("the client speaks protocol {0}, not 2")]
    Version(u32),
    #[error("broken connection: {0}")]
    Broken(String),
    #[error("could not make a session token: {0}")]
    Token(std::io::Error),
}

/// What every connection shares: one per server.
pub struct Services<'a, B, H> {
    pub backend: &'a B,
    pub host: &'a H,
    pub sessions: &'a Sessions,
    pub inbox: &'a Inbox,
}

struct Session<'a, B: SessionBackend, H: Host> {
    backend: &'a B,
    host: &'a H,
    inbox: &'a Inbox,
    /// The Inbox's revisions, after `watch`.
    inbox_watch: Option<watch::Receiver<u64>>,
    /// The host's Task Loop changes, after `watch`.
    loop_watch: Option<watch::Receiver<u64>>,
    paused_watch: Option<watch::Receiver<u64>>,
    thread_watch: Option<watch::Receiver<u64>>,
    bot_watch: Option<watch::Receiver<u64>>,
    filing_watch: Option<watch::Receiver<u64>>,
    opened: &'a Opened,
    on_purpose: &'a EndedOnPurpose,
    /// Terminals the user opened on any device, after `watch`.
    opened_watch: Option<broadcast::Receiver<String>>,
    /// The backend's changes, after `watch`.
    changes: Option<B::Changes>,
    out: mpsc::UnboundedSender<Frame>,
    ended: mpsc::UnboundedSender<u32>,
    attachments: HashMap<u32, Handle>,
    next_channel: u32,
    park_for: Duration,
    readers: Readers,
    /// Followed conversations: chat number to the host's handle.
    chats: HashMap<u32, u64>,
    next_chat: u32,
    /// `host` notifications are on, after `host-watch`.
    host_watch: bool,
}

/// What to start on a resumed channel once `welcome` is out.
enum Start<S> {
    /// A parked attachment whose buffer covers the client's offset.
    Parked(u32),
    /// A fresh attach, with a paint.
    Fresh {
        channel: u32,
        terminal: TerminalId,
        stream: S,
        last_seq: u64,
    },
}

/// Serves one client until it leaves, the connection breaks or a resume
/// with its token takes over. Its attachments are then parked for
/// `config.park`; the programs keep running.
pub async fn serve<B, H, R, W>(
    services: &Services<'_, B, H>,
    reader: R,
    writer: W,
    config: &Config,
) -> Result<(), ServeError>
where
    B: SessionBackend,
    H: Host,
    R: AsyncRead + Unpin + Send + 'static,
    W: AsyncWrite + Unpin + Send + 'static,
{
    let mut incoming = wire::spawn_reader(reader);
    let out = wire::spawn_writer(writer);

    let resume = handshake(&mut incoming, &out).await?;

    let (ended, mut ended_rx) = mpsc::unbounded_channel();
    let Services {
        backend,
        host,
        sessions,
        inbox,
    } = *services;
    let mut session = Session {
        backend,
        host,
        inbox,
        inbox_watch: None,
        loop_watch: None,
        paused_watch: None,
        thread_watch: None,
        bot_watch: None,
        filing_watch: None,
        opened: sessions.opened(),
        on_purpose: sessions.on_purpose(),
        opened_watch: None,
        changes: None,
        out,
        ended,
        attachments: HashMap::new(),
        next_channel: 1,
        park_for: config.park,
        readers: Readers::default(),
        chats: HashMap::new(),
        next_chat: 1,
        host_watch: false,
    };
    let mut chat_tick = tokio::time::interval(CHAT_TICK);
    chat_tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
    let mut reader_tick = tokio::time::interval(reader::TICK);
    reader_tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
    let mut host_tick = tokio::time::interval(HOST_TICK);
    host_tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
    let (token, resumed, starts) = match resume {
        Some(r) => session.resume(sessions, r).await?,
        None => (token().map_err(ServeError::Token)?, Vec::new(), Vec::new()),
    };
    let mut kick = sessions.begin(&token);
    send(
        &session.out,
        &ServerMsg::Welcome {
            version: v2::VERSION,
            server: config.server.clone(),
            backend: config.backend.clone(),
            token: token.clone(),
            resumed,
            host: config.host.clone(),
        },
    );
    session.start(starts);

    let result = loop {
        tokio::select! {
            msg = incoming.recv() => match msg {
                Some(Incoming::Frame(frame)) => session.frame(frame).await,
                Some(Incoming::Broken(e)) => break Err(ServeError::Broken(e)),
                None => break Ok(()),
            },
            Some(channel) = ended_rx.recv() => {
                session.attachments.remove(&channel);
            }
            change = next_change(&mut session.changes) => session.change(change).await,
            _ = chat_tick.tick(), if !session.chats.is_empty() => {
                session.poll_chats().await;
            }
            _ = reader_tick.tick(), if !session.readers.open.is_empty() => {
                session.refresh_readers().await;
            }
            _ = host_tick.tick(), if session.host_watch => {
                session.send_host().await;
            }
            () = next_revision(&mut session.loop_watch) => {
                let loops = session.host.loops().await;
                send(&session.out, &ServerMsg::Loops { loops });
            }
            () = next_revision(&mut session.paused_watch) => {
                session.send_paused().await;
            }
            () = next_revision(&mut session.thread_watch) => {
                let threads = session.host.threads().map(Threads::list).unwrap_or_default();
                send(&session.out, &ServerMsg::Threads { threads });
            }
            () = next_revision(&mut session.bot_watch) => {
                let bots = session.workspace_bots();
                send(&session.out, &ServerMsg::WorkspaceBots { bots });
            }
            () = next_revision(&mut session.filing_watch) => {
                let filings = session.filings();
                send(&session.out, &ServerMsg::Filings { filings });
            }
            opened = next_opened(&mut session.opened_watch) => {
                session.opened_changed(opened).await;
            }
            () = next_revision(&mut session.inbox_watch) => {
                let inbox = session.inbox.view();
                send(&session.out, &ServerMsg::Inbox { inbox });
            }
            _ = &mut kick => {
                tracing::info!("a resume took over this session");
                break Ok(());
            }
        }
    };
    // A resume opens its chats again.
    for handle in session.chats.values() {
        session.host.chat_close(*handle).await;
    }
    for handle in session.attachments.values() {
        let _ = handle.cmds.send(Cmd::Park);
    }
    sessions.park(&token, session.attachments, config.park);
    result
}

async fn handshake(
    incoming: &mut mpsc::Receiver<Incoming>,
    out: &mpsc::UnboundedSender<Frame>,
) -> Result<Option<Resume>, ServeError> {
    let frame = match incoming.recv().await {
        Some(Incoming::Frame(f)) if f.channel == 0 && f.kind == Kind::Data => f,
        Some(Incoming::Broken(e)) => return Err(ServeError::Broken(e)),
        _ => return Err(ServeError::NoHello),
    };
    let (version, resume) = match serde_json::from_slice::<ClientMsg>(&frame.payload) {
        Ok(ClientMsg::Hello {
            version, resume, ..
        }) => (version, resume),
        _ => return Err(ServeError::NoHello),
    };
    if version != v2::VERSION {
        send(
            out,
            &ServerMsg::Error {
                id: None,
                code: ErrorCode::Version,
                message: format!("this server speaks protocol {}", v2::VERSION),
            },
        );
        return Err(ServeError::Version(version));
    }
    Ok(resume)
}

/// 128 random bits as hex: the session token a client resumes with.
fn token() -> std::io::Result<String> {
    let mut bytes = [0u8; 16];
    std::fs::File::open("/dev/urandom")?.read_exact(&mut bytes)?;
    Ok(bytes.iter().map(|b| format!("{b:02x}")).collect())
}

fn send(out: &mpsc::UnboundedSender<Frame>, msg: &ServerMsg) {
    match Frame::control(msg) {
        Ok(frame) => {
            let _ = out.send(frame);
        }
        Err(e) => tracing::warn!(error = %e, "control message not encoded"),
    }
}

pub(crate) fn to_wire(t: TerminalInfo) -> v2::Terminal {
    // A time without a report would be an invented state.
    let state_since_ms = t.status.as_ref().and(t.status_since_ms);
    v2::Terminal {
        id: t.id.as_str().to_owned(),
        name: t.name,
        live: t.live,
        status: t.status.map(|s| v2::Status {
            state: s.state,
            app: s.app,
        }),
        state_since_ms,
        labels: t.labels,
        cols: t.size.cols,
        rows: t.size.rows,
        opened_ms: None,
    }
}

pub(crate) fn code_of(e: &BackendError) -> ErrorCode {
    match e {
        BackendError::NotFound(_) => ErrorCode::NotFound,
        BackendError::Closed => ErrorCode::Closed,
        BackendError::Invalid(_) => ErrorCode::BadRequest,
        BackendError::Failed { .. } => ErrorCode::Backend,
    }
}

impl<B: SessionBackend, H: Host> Session<'_, B, H> {
    async fn frame(&mut self, frame: Frame) {
        if frame.channel == 0 {
            if frame.kind == Kind::Data {
                self.control(&frame.payload).await;
            }
            return;
        }
        let Some(Handle { cmds, .. }) = self.attachments.get(&frame.channel) else {
            // Late frames for a channel that just closed.
            return;
        };
        let cmd = match frame.kind {
            Kind::Data => frame.split_u64().map(|(seq, bytes)| Cmd::Input {
                seq,
                bytes: bytes.to_vec(),
            }),
            Kind::Credit => frame.as_u32().map(Cmd::Credit),
            Kind::Resize => frame
                .as_size()
                .filter(|(c, r)| *c > 0 && *r > 0)
                .map(|(cols, rows)| Cmd::Resize(Size { cols, rows })),
            Kind::Close => Some(Cmd::Detach),
            Kind::Ack => None,
        };
        if let Some(cmd) = cmd {
            let _ = cmds.send(cmd);
        }
    }

    async fn control(&mut self, payload: &[u8]) {
        let msg = match serde_json::from_slice::<ClientMsg>(payload) {
            Ok(msg) => msg,
            Err(e) => {
                // A request this server does not know still gets its reply, so a
                // newer client does not wait for ever (ADR 0104).
                self.error(
                    request_id(payload),
                    ErrorCode::BadRequest,
                    bad_message(payload, &e),
                );
                return;
            }
        };
        match msg {
            ClientMsg::Hello { .. } => {
                self.error(None, ErrorCode::BadRequest, "hello was already sent".into());
            }
            ClientMsg::Terminals { id } => match self.backend.list().await {
                Ok(all) => self.reply(
                    id,
                    Reply::Terminals {
                        terminals: all.into_iter().map(|t| self.wire(t)).collect(),
                    },
                ),
                Err(e) => self.error(Some(id), code_of(&e), e.to_string()),
            },
            ClientMsg::Attach {
                id,
                terminal,
                cols,
                rows,
                history,
            } => {
                self.attach(id, terminal, Size { cols, rows }, history)
                    .await;
            }
            ClientMsg::Detach { id, channel } => match self.attachments.get(&channel) {
                Some(handle) => {
                    let _ = handle.cmds.send(Cmd::Detach);
                    self.reply(id, Reply::Empty {});
                }
                None => self.error(
                    Some(id),
                    ErrorCode::NotFound,
                    format!("no channel {channel}"),
                ),
            },
            ClientMsg::StartTask {
                id,
                workspace,
                title,
                goal,
                places,
                connections,
                mcp,
                plan,
                task_loop,
                bot,
                chrome,
                agent,
                thread,
                project,
            } => {
                if let Err(why) = tasks::known_agent(agent.as_deref()) {
                    return self.error(Some(id), ErrorCode::BadRequest, why);
                }
                let spec = TaskSpec {
                    workspace,
                    title,
                    goal,
                    places,
                    connections,
                    mcp,
                    plan,
                    bot,
                    chrome,
                    agent,
                    project,
                    background: None,
                };
                self.start_task(id, spec, task_loop, thread.as_deref())
                    .await;
            }
            ClientMsg::Threads { id } => {
                let threads = self.host.threads().map(Threads::list).unwrap_or_default();
                self.reply(id, Reply::ThreadList { threads });
            }
            ClientMsg::Thread { id, thread } => {
                match self.host.threads().and_then(|t| t.get(&thread)) {
                    Some(record) => self.reply(id, Reply::ThreadOne(record)),
                    None => self.no_thread(id, &thread),
                }
            }
            ClientMsg::ThreadOutput {
                id,
                thread,
                terminal,
                path,
            } => {
                let threads = self.host.threads();
                let Some(at) = threads.and_then(|t| t.output(&thread, &terminal, &path)) else {
                    let why = format!("{path} is not an output of Thread {thread}");
                    return self.error(Some(id), ErrorCode::NotFound, why);
                };
                match self.host.output_read(&at, &path).await {
                    Ok(content) => self.reply(id, Reply::Output { content }),
                    Err(e) => self.error(Some(id), task_code(&e), e.to_string()),
                }
            }
            ClientMsg::Stats { id, days } => {
                let stats = self.host.threads().map(|t| t.stats(days));
                let stats = stats.unwrap_or_default();
                self.reply(id, Reply::Stats { stats });
            }
            ClientMsg::ThreadDone {
                id,
                thread,
                done: true,
                worktree,
            } => {
                let done = close_thread::finish(
                    self.backend,
                    self.host,
                    self.on_purpose,
                    self.inbox,
                    &thread,
                    worktree.unwrap_or_default(),
                )
                .await;
                match done {
                    Ok(()) => self.reply(id, Reply::Empty {}),
                    Err((code, message)) => self.error(Some(id), code, message),
                }
            }
            ClientMsg::ThreadDone { id, thread, .. } => {
                match self.host.threads().map(|t| t.reopen(&thread)) {
                    Some(Ok(true)) => self.reply(id, Reply::Empty {}),
                    Some(Err(e)) => self.error(Some(id), ErrorCode::Backend, e),
                    Some(Ok(false)) | None => self.no_thread(id, &thread),
                }
            }
            ClientMsg::ThreadProject {
                id,
                thread,
                project,
            } => {
                let moved = projects::move_thread(self.host, &thread, project.as_deref()).await;
                match moved {
                    Ok(()) => self.reply(id, Reply::Empty {}),
                    Err((code, message)) => self.error(Some(id), code, message),
                }
            }
            ClientMsg::PlanApprove {
                id,
                thread,
                revision,
            } => self.plan_reply(id, &thread, |t| t.approve_plan(&thread, revision)),
            ClientMsg::PlanStop { id, thread } => {
                self.plan_reply(id, &thread, |t| t.stop_plan(&thread));
            }
            ClientMsg::TaskMessage { id, terminal, text } => {
                let sent =
                    task_actions::message(self.backend, self.host, self.inbox, &terminal, &text)
                        .await;
                match sent {
                    Ok(agent) => {
                        let terminal = self.wire(agent);
                        self.reply(id, Reply::Sent { terminal });
                    }
                    Err((code, message)) => self.error(Some(id), code, message),
                }
            }
            ClientMsg::WorkspaceMessage {
                id,
                workspace,
                text,
                thread,
                project,
                images,
            } => {
                let to = workspace_bot::To {
                    workspace: &workspace,
                    thread: thread.as_deref(),
                    project: project.as_deref(),
                };
                let sent = workspace_bot::message(
                    self.backend,
                    self.host,
                    self.inbox,
                    &to,
                    &text,
                    &images,
                )
                .await;
                match sent {
                    Ok(agent) => {
                        let terminal = self.wire(agent);
                        self.reply(id, Reply::Sent { terminal });
                    }
                    Err((code, message)) => self.error(Some(id), code, message),
                }
            }
            ClientMsg::WorkspaceRead {
                id,
                workspace,
                project,
                thread,
            } => {
                let to = workspace_bot::To {
                    workspace: &workspace,
                    thread: thread.as_deref(),
                    project: project.as_deref(),
                };
                workspace_bot::read(self.host, &to);
                self.reply(id, Reply::Empty {});
            }
            ClientMsg::MessageImage { id, name, data } => {
                match message_images::keep(self.host, &name, &data).await {
                    Ok(image) => self.reply(id, Reply::ImageKept { image }),
                    Err((code, message)) => self.error(Some(id), code, message),
                }
            }
            ClientMsg::MessageFile { id, text, images } => {
                let filed = filing::file(self.backend, self.host, self.inbox, &text, &images).await;
                self.filing_reply(id, filed);
            }
            ClientMsg::Filings { id } => {
                let filings = self.filings();
                self.reply(id, Reply::FilingList { filings });
            }
            ClientMsg::FilingSend {
                id,
                filing,
                workspace,
                project,
            } => {
                let place = v2::FilingPlace { workspace, project };
                let sent = filing::send(self.backend, self.host, self.inbox, &filing, place).await;
                self.filing_reply(id, sent);
            }
            ClientMsg::FilingDrop { id, filing } => {
                match filing::drop_one(self.host, &filing).await {
                    Ok(()) => self.reply(id, Reply::Empty {}),
                    Err((code, message)) => self.error(Some(id), code, message),
                }
            }
            ClientMsg::WorkspaceBots { id } => {
                let bots = self.workspace_bots();
                self.reply(
                    id,
                    Reply::WorkspaceBotList {
                        bots,
                        images: self.host.takes_images(),
                        files: self.host.takes_images(),
                    },
                );
            }
            ClientMsg::Loops { id } => {
                let loops = self.host.loops().await;
                self.reply(id, Reply::Loops { loops });
            }
            ClientMsg::LoopStart {
                id,
                terminal,
                spec,
                reset,
            } => {
                let started = match self.agent(&terminal).await {
                    Ok(t) => self
                        .host
                        .loop_start(&t, &spec, reset)
                        .await
                        .map_err(|e| (task_code(&e), e.to_string())),
                    Err(e) => Err(e),
                };
                match started {
                    Ok(info) => self.reply(id, Reply::Loop { info }),
                    Err((code, message)) => self.error(Some(id), code, message),
                }
            }
            ClientMsg::ChatOpen { id, terminal } => self.open_chat(id, &terminal).await,
            ClientMsg::ChatClose { id, chat } => match self.chats.remove(&chat) {
                Some(handle) => {
                    self.host.chat_close(handle).await;
                    self.reply(id, Reply::Empty {});
                }
                None => self.error(Some(id), ErrorCode::NotFound, format!("no chat {chat}")),
            },
            ClientMsg::ChatImage { id, chat, path } => {
                let Some(&handle) = self.chats.get(&chat) else {
                    let why = format!("no chat {chat}");
                    return self.error(Some(id), ErrorCode::NotFound, why);
                };
                match self.host.chat_image(handle, &path).await {
                    Ok(content) => self.reply(id, Reply::Output { content }),
                    Err(e) => self.error(Some(id), task_code(&e), e.to_string()),
                }
            }
            ClientMsg::LoopStop { id, terminal } => match self.host.loop_stop(&terminal).await {
                Ok(info) => self.reply(id, Reply::Loop { info }),
                Err(e) => self.error(Some(id), task_code(&e), e.to_string()),
            },
            ClientMsg::Watch { id } => self.watch(id).await,
            ClientMsg::Routines { id } => match self.host.routines().await {
                Ok(list) => self.reply(
                    id,
                    Reply::Routines {
                        routines: list.routines,
                        problems: list.problems,
                        off: list.off,
                    },
                ),
                Err(e) => self.error(Some(id), task_code(&e), e.to_string()),
            },
            ClientMsg::RunRoutine {
                id,
                workspace,
                name,
            } => match self.host.run_routine(self.backend, &workspace, &name).await {
                Ok(()) => self.reply(id, Reply::Empty {}),
                Err(e) => self.error(Some(id), task_code(&e), e.to_string()),
            },
            ClientMsg::LoginStart { id, subscription } => {
                match logins::start(self.backend, self.host, &subscription).await {
                    Ok((t, existing)) => self.reply(
                        id,
                        Reply::Started {
                            terminal: self.wire(t),
                            existing,
                        },
                    ),
                    Err((code, message)) => self.error(Some(id), code, message),
                }
            }
            ClientMsg::TaskShell { id, terminal } => {
                match shells::start(self.backend, self.host, &terminal).await {
                    Ok(t) => self.reply(
                        id,
                        Reply::Started {
                            terminal: self.wire(t),
                            existing: false,
                        },
                    ),
                    Err((code, message)) => self.error(Some(id), code, message),
                }
            }
            ClientMsg::Upload {
                id,
                terminal,
                name,
                data,
            } => match uploads::upload(self.backend, self.host, &terminal, &name, &data).await {
                Ok(path) => self.reply(id, Reply::Uploaded { path }),
                Err((code, message)) => self.error(Some(id), code, message),
            },
            ClientMsg::CloseTerminal { id, terminal } => {
                match shells::close(self.backend, &terminal).await {
                    Ok(()) => self.reply(id, Reply::Empty {}),
                    Err((code, message)) => self.error(Some(id), code, message),
                }
            }
            ClientMsg::TaskReview { id, terminal, note } => {
                match task_items::review(
                    self.backend,
                    self.inbox,
                    self.host.threads(),
                    &terminal,
                    note,
                )
                .await
                {
                    Ok(()) => self.reply(
                        id,
                        Reply::Inbox {
                            inbox: self.inbox.view(),
                        },
                    ),
                    Err((code, message)) => self.error(Some(id), code, message),
                }
            }
            ClientMsg::ReaderList {
                id,
                terminal,
                kind,
                html,
            } => {
                let listed = match reader::folder(self.backend, &terminal).await {
                    Ok(dir) => self
                        .host
                        .reader_list(&dir, kind, html)
                        .await
                        .map_err(|e| (task_code(&e), e.to_string())),
                    Err(e) => Err(e),
                };
                match listed {
                    Ok(list) => self.reply(id, Reply::Listed { list }),
                    Err((code, message)) => self.error(Some(id), code, message),
                }
            }
            ClientMsg::ReaderOpen {
                id,
                terminal,
                kind,
                path,
                html,
                scope,
            } => {
                let open = ReaderOpen {
                    kind,
                    path,
                    html,
                    scope: scope.unwrap_or(DiffScope::Uncommitted),
                };
                self.open_reader(id, &terminal, open).await;
            }
            ClientMsg::ReaderFolder {
                id,
                terminal,
                folder,
            } => {
                let zipped = match reader::folder(self.backend, &terminal).await {
                    Ok(dir) => self
                        .host
                        .reader_folder(&dir, &folder)
                        .await
                        .map_err(|e| (task_code(&e), e.to_string())),
                    Err(e) => Err(e),
                };
                match zipped {
                    Ok(bytes) => self.reply(
                        id,
                        Reply::Zipped {
                            zip: STANDARD.encode(bytes),
                        },
                    ),
                    Err((code, message)) => self.error(Some(id), code, message),
                }
            }
            ClientMsg::ReaderClose { id, reader } => match self.readers.open.remove(&reader) {
                Some(_) => self.reply(id, Reply::Empty {}),
                None => self.error(Some(id), ErrorCode::NotFound, format!("no reader {reader}")),
            },
            ClientMsg::Workspaces { id } => self.workspaces(id).await,
            ClientMsg::Subscriptions { id } => match self.host.subscriptions().await {
                Ok(subscriptions) => self.reply(id, Reply::Subscriptions { subscriptions }),
                Err(e) => self.error(Some(id), task_code(&e), e.to_string()),
            },
            ClientMsg::TokenUsage { id, day } => match self.host.token_usage(day).await {
                Ok(token_usage) => self.reply(id, Reply::TokenUsage { token_usage }),
                Err(e) => self.error(Some(id), task_code(&e), e.to_string()),
            },
            ClientMsg::Disk { id } => self.disk(id).await,
            ClientMsg::Host { id } => match self.host_report().await {
                Ok(host) => self.reply(id, Reply::Host { host }),
                Err((code, message)) => self.error(Some(id), code, message),
            },
            ClientMsg::HostCheck { id } => match self.host.host_check().await {
                Ok(host_check) => self.reply(id, Reply::HostCheck { host_check }),
                Err(e) => self.error(Some(id), task_code(&e), e.to_string()),
            },
            ClientMsg::HostWatch { id } => {
                self.host_watch = true;
                self.reply(id, Reply::Empty {});
                self.send_host().await;
            }
            ClientMsg::HostUnwatch { id } => {
                self.host_watch = false;
                self.reply(id, Reply::Empty {});
            }
            ClientMsg::DiskClean {
                id,
                paths,
                force,
                dry_run,
            } => {
                let clean = crate::tasks::DiskClean {
                    paths,
                    force,
                    dry_run,
                };
                self.disk_clean(id, clean).await
            }
            ClientMsg::DiskUnused {
                id,
                worktrees,
                simulators,
                force,
                dry_run,
            } => {
                let ask = crate::tasks::UnusedAsk {
                    worktrees,
                    simulators,
                    force,
                };
                match self.disk_unused(ask, dry_run).await {
                    Ok(done) => self.reply(
                        id,
                        Reply::DiskUnused {
                            dry_run,
                            worktrees: done.worktrees,
                            simulators: done.simulators,
                            simulators_off: done.simulators_off,
                        },
                    ),
                    Err((code, message)) => self.error(Some(id), code, message),
                }
            }
            ClientMsg::InboxApprove { id, item, worktree } => {
                let mode = worktree.unwrap_or_default();
                let done = task_actions::approve(
                    self.backend,
                    self.host,
                    self.on_purpose,
                    self.inbox,
                    &item,
                    mode,
                )
                .await;
                self.inbox_reply(id, done);
            }
            ClientMsg::CloseTask {
                id,
                terminal,
                worktree,
            } => {
                let mode = worktree.unwrap_or_default();
                let done = task_actions::close_task(
                    self.backend,
                    self.host,
                    self.on_purpose,
                    self.inbox,
                    &terminal,
                    mode,
                )
                .await;
                self.inbox_reply(id, done);
            }
            ClientMsg::PauseTask { id, terminal } => {
                match paused::pause(self.backend, self.host, self.on_purpose, &terminal).await {
                    Ok(paused) => {
                        let paused = self.paused_wire(paused);
                        self.reply(id, Reply::PausedOne { paused });
                    }
                    Err((code, message)) => self.error(Some(id), code, message),
                }
            }
            ClientMsg::ResumeTask { id, terminal } => {
                match paused::resume(self.backend, self.host, self.inbox, &terminal, None).await {
                    Ok((terminal, existing)) => self.reply(
                        id,
                        Reply::Started {
                            terminal: self.wire(terminal),
                            existing,
                        },
                    ),
                    Err((code, message)) => self.error(Some(id), code, message),
                }
            }
            ClientMsg::RestartTask {
                id,
                terminal,
                chrome,
            } => {
                match paused::restart(
                    self.backend,
                    self.host,
                    self.inbox,
                    self.on_purpose,
                    &terminal,
                    chrome,
                )
                .await
                {
                    Ok((terminal, existing)) => self.reply(
                        id,
                        Reply::Started {
                            terminal: self.wire(terminal),
                            existing,
                        },
                    ),
                    Err((code, message)) => self.error(Some(id), code, message),
                }
            }
            ClientMsg::PausedTasks { id } => {
                let paused = self.paused_list().await;
                self.reply(id, Reply::PausedList { paused });
            }
            ClientMsg::Opened { id, terminal } => self.open(id, &terminal).await,
            ClientMsg::InboxRequestChanges {
                id,
                item,
                comment,
                images,
            } => {
                let done = task_actions::request_changes(
                    self.backend,
                    self.host,
                    self.inbox,
                    &item,
                    &comment,
                    &images,
                )
                .await;
                self.inbox_reply(id, done);
            }
            ClientMsg::Settings { id } => match self.host.settings().await {
                Ok(settings) => self.reply(
                    id,
                    Reply::Settings {
                        settings: Box::new(settings),
                    },
                ),
                Err(e) => self.error(Some(id), task_code(&e), e.to_string()),
            },
            ClientMsg::SettingsUpdate { id, revision, ops } => {
                let renames: Vec<(String, String, String)> = ops
                    .iter()
                    .filter_map(|op| match op {
                        muxa_protocol::v2::SettingsOp::BotRename {
                            workspace,
                            from,
                            to,
                        } => Some((workspace.clone(), from.clone(), to.clone())),
                        _ => None,
                    })
                    .collect();
                match self.host.settings_update(&revision, ops).await {
                    Ok(settings) => {
                        // A renamed Bot's items follow it (ADR 0089).
                        if !renames.is_empty() {
                            let renamed = self.inbox.change(|b, _| {
                                for (w, from, to) in &renames {
                                    b.rename_bot(w, from, to);
                                }
                                Ok(())
                            });
                            if let Err(e) = renamed {
                                tracing::warn!(error = %e, "a renamed Bot's items keep the old name");
                            }
                        }
                        self.reply(
                            id,
                            Reply::Settings {
                                settings: Box::new(settings),
                            },
                        )
                    }
                    Err(e) => self.error(Some(id), task_code(&e), e.to_string()),
                }
            }
            ClientMsg::MigrateV1 { id, dry_run } => self.migrate_v1(id, dry_run).await,
            ClientMsg::InboxRetry { id, item } => {
                let done = task_actions::retry(self.backend, self.host, self.inbox, &item).await;
                self.inbox_reply(id, done);
            }
            ClientMsg::InboxApply { id, item } => {
                let done = item_actions::apply(self.host, self.inbox, &item).await;
                self.inbox_reply(id, done);
            }
            ClientMsg::InboxSuggestion { id, item, accept } => {
                let done = item_actions::suggestion(self.host, self.inbox, &item, accept).await;
                self.inbox_reply(id, done);
            }
            other => match inbox::handle(other, self.inbox, self.host).await {
                Some((id, Ok(body))) => self.reply(id, body),
                Some((id, Err((code, message)))) => self.error(Some(id), code, message),
                None => self.error(None, ErrorCode::BadRequest, "unknown request".into()),
            },
        }
    }

    async fn open_reader(&mut self, id: u64, terminal: &str, open: ReaderOpen) {
        let dir = match reader::folder(self.backend, terminal).await {
            Ok(dir) => dir,
            Err((code, message)) => return self.error(Some(id), code, message),
        };
        match self.host.reader_read(&dir, &open).await {
            Ok(content) => {
                let reader = self.readers.add(dir, open, &content);
                self.reply(id, Reply::Opened { reader, content });
            }
            Err(e) => self.error(Some(id), task_code(&e), e.to_string()),
        }
    }

    /// Sends each open file that changed, and ends the ones that cannot be
    /// read any more.
    async fn refresh_readers(&mut self) {
        let numbers: Vec<u32> = self.readers.open.keys().copied().collect();
        for reader in numbers {
            let Some(o) = self.readers.open.get(&reader) else {
                continue;
            };
            match self.host.reader_read(&o.dir, &o.open).await {
                Ok(content) => {
                    let stamp = reader::stamp(&content);
                    if let Some(o) = self.readers.open.get_mut(&reader)
                        && o.sent != stamp
                    {
                        o.sent = stamp;
                        send(&self.out, &ServerMsg::Reader { reader, content });
                    }
                }
                Err(e) => {
                    self.readers.open.remove(&reader);
                    let reason = e.to_string();
                    send(&self.out, &ServerMsg::ReaderEnded { reader, reason });
                }
            }
        }
    }

    async fn open_chat(&mut self, id: u64, terminal: &str) {
        let dir = match self.agent(terminal).await {
            Ok(t) => t.labels.get(tasks::DIR).map(std::path::PathBuf::from),
            Err((code, message)) => return self.error(Some(id), code, message),
        };
        let Some(dir) = dir else {
            return self.error(
                Some(id),
                ErrorCode::BadRequest,
                format!("{terminal} has no folder"),
            );
        };
        match self.host.chat_open(&dir).await {
            Ok((handle, update)) => {
                let chat = self.next_chat;
                self.next_chat += 1;
                self.chats.insert(chat, handle);
                let images = true;
                self.reply(
                    id,
                    Reply::Chat {
                        chat,
                        update,
                        images,
                    },
                );
            }
            Err(e) => self.error(Some(id), task_code(&e), e.to_string()),
        }
    }

    /// Sends what changed in each followed conversation, and ends the ones
    /// that are over.
    async fn poll_chats(&mut self) {
        let open: Vec<(u32, u64)> = self.chats.iter().map(|(c, h)| (*c, *h)).collect();
        for (chat, handle) in open {
            match self.host.chat_poll(handle).await {
                Ok(Some(update)) => send(&self.out, &ServerMsg::Chat { chat, update }),
                Ok(None) => {}
                Err(e) => {
                    self.chats.remove(&chat);
                    self.host.chat_close(handle).await;
                    let reason = e.to_string();
                    send(&self.out, &ServerMsg::ChatEnded { chat, reason });
                }
            }
        }
    }

    /// `terminal` when it is a Task's agent.
    async fn agent(&self, terminal: &str) -> Result<TerminalInfo, (ErrorCode, String)> {
        let t = self
            .backend
            .get(&TerminalId::new(terminal.to_owned()))
            .await
            .map_err(|e| (code_of(&e), e.to_string()))?;
        if task_items::is_agent(&t) {
            Ok(t)
        } else {
            Err((
                ErrorCode::BadRequest,
                format!("{terminal} is not a Task's agent; start Tasks with start-task"),
            ))
        }
    }

    /// The host's Workspaces, with the live Task agents that use each
    /// connection and MCP server.
    async fn workspaces(&mut self, id: u64) {
        let workspaces = match self.host.workspace_list().await {
            Ok(w) => w,
            Err(e) => return self.error(Some(id), task_code(&e), e.to_string()),
        };
        match self.backend.list().await {
            Ok(terminals) => {
                let workspaces = usage::with_tasks(workspaces, &terminals);
                self.reply(id, Reply::Workspaces { workspaces });
            }
            Err(e) => self.error(Some(id), code_of(&e), e.to_string()),
        }
    }

    /// A sample of the host, with the live terminals to group its processes.
    async fn host_report(&self) -> Result<v2::HostReport, (ErrorCode, String)> {
        let terminals = self
            .backend
            .list()
            .await
            .map_err(|e| (code_of(&e), e.to_string()))?;
        self.host
            .host_report(&crate::owners::owners(&terminals))
            .await
            .map_err(|e| (task_code(&e), e.to_string()))
    }

    /// A failed sample skips one notification; the next tick tries again.
    async fn send_host(&self) {
        match self.host_report().await {
            Ok(host) => send(&self.out, &ServerMsg::Host { host }),
            Err((_, e)) => tracing::warn!(error = %e, "host sample failed"),
        }
    }

    async fn disk(&mut self, id: u64) {
        let holds =
            match crate::holds::holds(self.backend, self.inbox, &self.host.paused().await).await {
                Ok(h) => h,
                Err(e) => return self.error(Some(id), ErrorCode::Backend, e),
            };
        match self.host.disk(&holds).await {
            Ok(rows) => self.reply(id, Reply::Disk { rows }),
            Err(e) => self.error(Some(id), task_code(&e), e.to_string()),
        }
    }

    /// Never without the terminals: a place that cannot be shown free stays.
    async fn disk_clean(&mut self, id: u64, clean: crate::tasks::DiskClean) {
        if clean.force && clean.paths.is_empty() {
            return self.error(
                Some(id),
                ErrorCode::BadRequest,
                "force needs the paths to remove".into(),
            );
        }
        let holds =
            match crate::holds::holds(self.backend, self.inbox, &self.host.paused().await).await {
                Ok(h) => h,
                Err(e) => return self.error(Some(id), ErrorCode::Backend, e),
            };
        let dry_run = clean.dry_run;
        match self.host.disk_clean(&holds, clean).await {
            Ok(done) => self.reply(
                id,
                Reply::DiskCleaned {
                    dry_run,
                    removed: done.removed,
                    kept: done.kept,
                },
            ),
            Err(e) => self.error(Some(id), task_code(&e), e.to_string()),
        }
    }

    /// Lists first, also when it removes: sizes take a while, so what holds
    /// a place is read again just before.
    async fn disk_unused(
        &self,
        ask: crate::tasks::UnusedAsk,
        dry_run: bool,
    ) -> Result<crate::tasks::DiskUnused, (ErrorCode, String)> {
        let refused = |e: TaskError| (task_code(&e), e.to_string());
        let holds = self.all_holds().await?;
        let plan = self.host.disk_unused(&holds, ask, None).await;
        let plan = plan.map_err(refused)?;
        if dry_run {
            return Ok(plan);
        }
        let holds = self.all_holds().await?;
        let done = self.host.disk_unused(&holds, ask, Some(plan)).await;
        done.map_err(refused)
    }

    async fn all_holds(&self) -> Result<crate::holds::Holds, (ErrorCode, String)> {
        let failed = |e: String| (ErrorCode::Backend, e);
        let paused = self.host.paused().await;
        let mut holds = crate::holds::holds(self.backend, self.inbox, &paused)
            .await
            .map_err(failed)?;
        let threads = self.host.threads().map(|t| t.list()).unwrap_or_default();
        holds
            .add_threads(self.backend, &threads)
            .await
            .map_err(failed)?;
        Ok(holds)
    }

    async fn migrate_v1(&mut self, id: u64, dry_run: bool) {
        let found = match self.host.v1_tasks().await {
            Ok(f) => f,
            Err(e) => return self.error(Some(id), task_code(&e), e.to_string()),
        };
        match migrate::migrate(self.inbox, found, dry_run) {
            Ok((tasks, added)) => {
                tracing::info!(tasks = tasks.len(), added, dry_run, "v1 tasks migrated");
                self.reply(id, Reply::Migrated { tasks, added });
            }
            Err(e) => self.error(Some(id), ErrorCode::Backend, e.to_string()),
        }
    }

    /// The live agent muxa runs in an adopted place: a second Resume finds it
    /// instead of a refusal for the busy folder.
    async fn adopted_agent(&self, spec: &TaskSpec) -> Result<Option<TerminalInfo>, BackendError> {
        let wanted: Box<dyn Fn(&TerminalInfo) -> bool + Send> = if let Some(path) = spec.existing()
        {
            let (path, ws) = (path.to_owned(), spec.workspace.clone());
            // Another Workspace's agent in the folder is not this Task's.
            Box::new(move |t| {
                t.labels.get(tasks::DIR) == Some(&path)
                    && t.labels.get(tasks::WORKSPACE).is_none_or(|w| *w == ws)
            })
        } else if let Some(repo) = spec.checkout() {
            let (repo, ws) = (repo.to_owned(), spec.workspace.clone());
            Box::new(move |t| {
                t.labels.get(tasks::CHECKOUT) == Some(&repo)
                    && t.labels.get(tasks::WORKSPACE) == Some(&ws)
            })
        } else {
            return Ok(None);
        };
        Ok(self
            .backend
            .list()
            .await?
            .into_iter()
            .find(|t| t.live && task_items::is_agent(t) && wanted(t)))
    }

    fn no_thread(&self, id: u64, thread: &str) {
        self.error(Some(id), ErrorCode::NotFound, format!("no Thread {thread}"));
    }

    fn plan_reply(
        &self,
        id: u64,
        thread: &str,
        answer: impl FnOnce(&Threads) -> Result<(), Denied>,
    ) {
        match self.host.threads().map(answer) {
            Some(Ok(())) => self.reply(id, Reply::Empty {}),
            None | Some(Err(Denied::NotFound)) => {
                let message = format!("no Thread {thread} with a plan");
                self.error(Some(id), ErrorCode::NotFound, message);
            }
            Some(Err(Denied::Changed)) => {
                let message = "the plan changed meanwhile; read it again".to_owned();
                self.error(Some(id), ErrorCode::Conflict, message);
            }
            Some(Err(Denied::Failed(e))) => {
                self.error(Some(id), task_code(&TaskError::Failed(String::new())), e);
            }
        }
    }

    fn workspace_bots(&self) -> Vec<v2::WorkspaceBot> {
        let bots = self.host.workspace_bots();
        bots.map(|b| b.list()).unwrap_or_default()
    }

    fn filings(&self) -> Vec<v2::Filing> {
        let all = self.host.filings();
        all.map(filing::Filings::list).unwrap_or_default()
    }

    fn filing_reply(&self, id: u64, filed: Result<v2::Filing, crate::task_actions::Refusal>) {
        match filed {
            Ok(filing) => self.reply(id, Reply::FilingOne { filing }),
            Err((code, message)) => self.error(Some(id), code, message),
        }
    }

    async fn start_task(
        &mut self,
        id: u64,
        spec: TaskSpec,
        task_loop: Option<v2::LoopSpec>,
        thread: Option<&str>,
    ) {
        if spec.bot.as_deref() == Some(workspace_bot::WORKSPACE_BOT) {
            let message = "send workspace-message to talk to the Workspace Bot";
            return self.error(Some(id), ErrorCode::BadRequest, message.into());
        }
        if let Some(t) = thread
            && self.host.threads().and_then(|all| all.get(t)).is_none()
        {
            return self.no_thread(id, t);
        }
        let by = workspace_bot::By {
            thread,
            ..Default::default()
        };
        let spec = &match projects::placed(self.host, spec, thread).await {
            Ok(spec) => spec,
            Err((code, message)) => return self.error(Some(id), code, message),
        };
        match self.adopted_agent(spec).await {
            Ok(Some(terminal)) => {
                workspace_bot::join(self.host, spec, &terminal, &by);
                let (terminal, existing) = (self.wire(terminal), true);
                return self.reply(id, Reply::Started { terminal, existing });
            }
            Ok(None) => {}
            Err(e) => return self.error(Some(id), code_of(&e), e.to_string()),
        }
        if let Some(l) = &task_loop
            && let Err(e) = self.host.loop_check(&spec.workspace, l).await
        {
            return self.error(Some(id), task_code(&e), e.to_string());
        }
        let started =
            workspace_bot::start_new(self.backend, self.host, self.inbox, spec, &by).await;
        let (terminal, existing) = match started {
            Ok(s) => s,
            Err((code, message)) => return self.error(Some(id), code, message),
        };
        if let Some(l) = &task_loop
            && let Err(e) = self.host.loop_start(&terminal, l, false).await
        {
            let message = format!("the Task started, but its loop did not: {e}");
            return self.error(Some(id), task_code(&e), message);
        }
        let terminal = self.wire(terminal);
        self.reply(id, Reply::Started { terminal, existing });
    }

    /// Subscribes to every terminal's changes. A second `watch` starts over.
    async fn watch(&mut self, id: u64) {
        match self.backend.subscribe(&Labels::new()).await {
            Ok((_, changes)) => {
                self.changes = Some(changes);
                let mut revisions = self.inbox.subscribe();
                revisions.mark_unchanged();
                self.inbox_watch = Some(revisions);
                self.loop_watch = self.host.loop_changes().map(|mut r| {
                    r.mark_unchanged();
                    r
                });
                self.paused_watch = self.host.paused_changes().map(|mut r| {
                    r.mark_unchanged();
                    r
                });
                self.thread_watch = self.host.threads().map(|t| {
                    let mut r = t.changes();
                    r.mark_unchanged();
                    r
                });
                self.bot_watch = self.host.workspace_bots().map(|b| {
                    let mut r = b.changes();
                    r.mark_unchanged();
                    r
                });
                self.filing_watch = self.host.filings().map(|f| {
                    let mut r = f.changes();
                    r.mark_unchanged();
                    r
                });
                self.opened_watch = Some(self.opened.subscribe());
                self.reply(id, Reply::Empty {});
            }
            Err(e) => self.error(Some(id), code_of(&e), e.to_string()),
        }
    }

    /// Sends a change as the terminal now is. `None` ends the watch.
    async fn change(&mut self, change: Option<Result<Change, BackendError>>) {
        let id = match change {
            Some(Ok(Change::Created(t))) => {
                send(
                    &self.out,
                    &ServerMsg::Changed {
                        terminal: self.wire(t),
                    },
                );
                return;
            }
            Some(Ok(
                Change::Status { id, .. } | Change::Resized { id, .. } | Change::Ended { id, .. },
            )) => id,
            Some(Ok(Change::Removed { id })) => {
                let terminal = id.as_str().to_owned();
                send(&self.out, &ServerMsg::Removed { terminal });
                return;
            }
            Some(Ok(Change::Resync(_))) => {
                send(&self.out, &ServerMsg::Resync {});
                return;
            }
            Some(Err(e)) => {
                tracing::info!(error = %e, "a change was lost");
                send(&self.out, &ServerMsg::Resync {});
                return;
            }
            None => {
                tracing::info!("the backend ended the watch");
                self.changes = None;
                send(&self.out, &ServerMsg::Resync {});
                return;
            }
        };
        match self.backend.get(&id).await {
            Ok(t) => send(
                &self.out,
                &ServerMsg::Changed {
                    terminal: self.wire(t),
                },
            ),
            Err(BackendError::NotFound(_)) => {
                let terminal = id.as_str().to_owned();
                send(&self.out, &ServerMsg::Removed { terminal });
            }
            Err(e) => {
                tracing::info!(error = %e, "a changed terminal could not be read");
                send(&self.out, &ServerMsg::Resync {});
            }
        }
    }

    /// A terminal as this server shows it, with when the user last opened it.
    fn wire(&self, t: TerminalInfo) -> v2::Terminal {
        let mut terminal = to_wire(t);
        terminal.opened_ms = self.opened.get(&terminal.id);
        terminal
    }

    /// A paused record with its times: it last changed when it paused.
    fn paused_wire(&self, mut paused: v2::Paused) -> v2::Paused {
        paused.terminal.state_since_ms = Some(paused.paused_at.saturating_mul(1000));
        paused.terminal.opened_ms = self.opened.get(&paused.terminal.id);
        paused
    }

    async fn paused_list(&self) -> Vec<v2::Paused> {
        let list = self.host.paused().await;
        list.into_iter().map(|p| self.paused_wire(p)).collect()
    }

    async fn send_paused(&self) {
        let paused = self.paused_list().await;
        send(&self.out, &ServerMsg::Paused { paused });
    }

    /// `opened`: a live or ended terminal, or a paused Task.
    async fn open(&mut self, id: u64, terminal: &str) {
        let known = match self
            .backend
            .get(&TerminalId::new(terminal.to_owned()))
            .await
        {
            Ok(_) => Ok(()),
            Err(BackendError::NotFound(_)) => {
                let paused = self.host.paused().await;
                if paused.iter().any(|p| p.terminal.id == terminal) {
                    Ok(())
                } else {
                    Err((ErrorCode::NotFound, format!("no terminal {terminal}")))
                }
            }
            Err(e) => Err((code_of(&e), e.to_string())),
        };
        match known {
            Ok(()) => {
                self.opened.record(terminal);
                if let Some(threads) = self.host.threads() {
                    kept(terminal, threads.opened(terminal));
                }
                self.reply(id, Reply::Empty {});
            }
            Err((code, message)) => self.error(Some(id), code, message),
        }
    }

    /// Sends the opened terminal, or the paused list when it is paused.
    /// `None`: opens were missed, so the client reads everything again.
    async fn opened_changed(&mut self, terminal: Option<String>) {
        let Some(terminal) = terminal else {
            send(&self.out, &ServerMsg::Resync {});
            self.send_paused().await;
            return;
        };
        match self.backend.get(&TerminalId::new(terminal)).await {
            Ok(t) => {
                let terminal = self.wire(t);
                send(&self.out, &ServerMsg::Changed { terminal });
            }
            Err(BackendError::NotFound(_)) => self.send_paused().await,
            Err(e) => {
                tracing::info!(error = %e, "an opened terminal could not be read");
                send(&self.out, &ServerMsg::Resync {});
            }
        }
    }

    async fn attach(&mut self, id: u64, terminal: String, size: Size, history: u32) {
        if size.cols == 0 || size.rows == 0 {
            self.error(
                Some(id),
                ErrorCode::BadRequest,
                "cols and rows must be above 0".into(),
            );
            return;
        }
        let tid = TerminalId::new(terminal);
        let stream = match self
            .backend
            .attach(&tid, size, history.min(MAX_HISTORY))
            .await
        {
            Ok(stream) => stream,
            Err(e) => {
                self.error(Some(id), code_of(&e), e.to_string());
                return;
            }
        };
        let channel = self.next_channel;
        self.next_channel += 1;
        // The reply goes before the paint and any output.
        self.reply(id, Reply::Attached { channel });
        self.spawn(channel, tid, stream, 0);
    }

    /// Paints `channel` and starts its attachment.
    fn spawn(&mut self, channel: u32, terminal: TerminalId, stream: B::Stream, last_seq: u64) {
        let (cmds, cmd_rx) = mpsc::unbounded_channel();
        send(&self.out, &ServerMsg::Paint { channel });
        tracing::info!(channel, terminal = %terminal, "attached");
        self.attachments.insert(channel, Handle { terminal, cmds });
        let attachment = Attachment::new(channel, stream, last_seq, self.link(), self.park_for);
        tokio::spawn(attachment.run(cmd_rx));
    }

    fn link(&self) -> Link {
        Link {
            out: self.out.clone(),
            ended: self.ended.clone(),
        }
    }

    /// Takes over the parked attachments of `resume.token` and decides, per
    /// channel, between its buffer and a fresh attach. Sends nothing.
    async fn resume(
        &mut self,
        sessions: &Sessions,
        resume: Resume,
    ) -> Result<(String, Vec<Resumed>, Vec<Start<B::Stream>>), ServeError> {
        let claimed = sessions.claim(&resume.token).await;
        let token = match claimed {
            Some(_) => resume.token.clone(),
            None => token().map_err(ServeError::Token)?,
        };
        let mut parked = claimed.unwrap_or_default();
        let mut seen = HashSet::new();
        let mut resumed = Vec::new();
        let mut starts = Vec::new();
        for ch in resume.channels {
            // Never reuse a channel the client named: it may still send on it.
            self.next_channel = self.next_channel.max(ch.channel.saturating_add(1));
            if ch.channel == 0 || ch.cols == 0 || ch.rows == 0 || !seen.insert(ch.channel) {
                continue;
            }
            let checked = match parked.remove(&ch.channel) {
                Some(h) if h.terminal.as_str() == ch.terminal => check(h, ch.offset).await,
                Some(h) => {
                    let _ = h.cmds.send(Cmd::Detach);
                    None
                }
                None => None,
            };
            let start = match checked {
                Some((Checked::Resume(seq), handle)) => {
                    self.attachments.insert(ch.channel, handle);
                    Some((Start::Parked(ch.channel), Some(seq)))
                }
                Some((Checked::Repaint(seq), _)) => {
                    self.reattach(&ch, seq).await.map(|s| (s, Some(seq)))
                }
                None => self.reattach(&ch, ch.input_seq).await.map(|s| (s, None)),
            };
            if let Some((start, input_seq)) = start {
                resumed.push(Resumed {
                    channel: ch.channel,
                    input_seq,
                });
                starts.push(start);
            }
        }
        for h in parked.into_values() {
            let _ = h.cmds.send(Cmd::Detach);
        }
        Ok((token, resumed, starts))
    }

    async fn reattach(&self, ch: &ResumeChannel, last_seq: u64) -> Option<Start<B::Stream>> {
        let terminal = TerminalId::new(ch.terminal.clone());
        let size = Size {
            cols: ch.cols,
            rows: ch.rows,
        };
        match self
            .backend
            .attach(&terminal, size, ch.history.min(MAX_HISTORY))
            .await
        {
            Ok(stream) => Some(Start::Fresh {
                channel: ch.channel,
                terminal,
                stream,
                last_seq,
            }),
            Err(e) => {
                tracing::info!(channel = ch.channel, error = %e, "not resumed");
                None
            }
        }
    }

    /// Runs what `resume` decided, after `welcome`.
    fn start(&mut self, starts: Vec<Start<B::Stream>>) {
        for start in starts {
            match start {
                Start::Parked(channel) => {
                    if let Some(h) = self.attachments.get(&channel) {
                        let _ = h.cmds.send(Cmd::Resume(self.link()));
                    }
                }
                Start::Fresh {
                    channel,
                    terminal,
                    stream,
                    last_seq,
                } => self.spawn(channel, terminal, stream, last_seq),
            }
        }
    }

    /// The whole Inbox after a change, or why it did not happen.
    fn inbox_reply(&self, id: u64, done: Result<(), (ErrorCode, String)>) {
        match done {
            Ok(()) => self.reply(
                id,
                Reply::Inbox {
                    inbox: self.inbox.view(),
                },
            ),
            Err((code, message)) => self.error(Some(id), code, message),
        }
    }

    fn reply(&self, id: u64, body: Reply) {
        send(&self.out, &ServerMsg::Reply { id, body });
    }

    fn error(&self, id: Option<u64>, code: ErrorCode, message: String) {
        send(&self.out, &ServerMsg::Error { id, code, message });
    }
}

/// Asks a parked attachment whether its buffer covers `offset`. `None` when
/// it is gone (expired, or its program's end was already sent).
async fn check(handle: Handle, offset: u64) -> Option<(Checked, Handle)> {
    let (reply, answer) = oneshot::channel();
    handle.cmds.send(Cmd::Check { offset, reply }).ok()?;
    answer.await.ok().map(|c| (c, handle))
}

async fn next_change<C: ChangeStream>(
    changes: &mut Option<C>,
) -> Option<Result<Change, BackendError>> {
    match changes {
        Some(c) => c.next().await,
        None => std::future::pending().await,
    }
}

/// The next terminal opened on any device. `None`: some were missed.
async fn next_opened(opened: &mut Option<broadcast::Receiver<String>>) -> Option<String> {
    let Some(r) = opened.as_mut() else {
        return std::future::pending().await;
    };
    match r.recv().await {
        Ok(id) => Some(id),
        Err(broadcast::error::RecvError::Lagged(_)) => None,
        Err(broadcast::error::RecvError::Closed) => {
            *opened = None;
            std::future::pending().await
        }
    }
}

/// Waits for a new Inbox revision; forever when not watching or closed.
async fn next_revision(revisions: &mut Option<watch::Receiver<u64>>) {
    let changed = match revisions.as_mut() {
        Some(r) => r.changed().await.is_ok(),
        None => false,
    };
    if !changed {
        *revisions = None;
        std::future::pending::<()>().await;
    }
}

/// A settings update can carry secrets, and serde quotes a value of the
/// wrong type: only errors that name a field or an op are passed on.
/// serde's message can quote a value, so for a request that carries secrets or
/// file bytes it only says which field, or that the request is wrong.
/// The `id` of a message that did not parse, when it has a whole number one.
fn request_id(payload: &[u8]) -> Option<u64> {
    serde_json::from_slice::<serde_json::Value>(payload)
        .ok()?
        .get("id")?
        .as_u64()
}

fn bad_message(payload: &[u8], e: &serde_json::Error) -> String {
    let kind = serde_json::from_slice::<serde_json::Value>(payload)
        .ok()
        .and_then(|v| v["type"].as_str().map(str::to_owned));
    let guarded = matches!(kind.as_deref(), Some("settings-update" | "upload"));
    let text = e.to_string();
    let names_a_field = ["missing field", "unknown variant", "unknown field"]
        .iter()
        .any(|safe| text.starts_with(safe));
    match kind.as_deref() {
        Some(kind) if guarded && !names_a_field => {
            format!("bad message: {kind} does not match protocol/PROTOCOL-v2.md")
        }
        _ => format!("bad message: {text}"),
    }
}

pub(crate) fn start_code(e: &tasks::StartError) -> ErrorCode {
    match e {
        tasks::StartError::Backend(b) => code_of(b),
        tasks::StartError::InUse(_) => ErrorCode::Conflict,
    }
}

pub(crate) fn task_code(e: &TaskError) -> ErrorCode {
    match e {
        TaskError::Invalid(_) => ErrorCode::BadRequest,
        TaskError::Busy(_) => ErrorCode::Conflict,
        TaskError::Failed(_) => ErrorCode::Backend,
        TaskError::WouldLoseWork(_) => ErrorCode::WouldLoseWork,
        TaskError::Stale(_) => ErrorCode::Conflict,
        TaskError::ReadOnly(_) => ErrorCode::ReadOnly,
    }
}
