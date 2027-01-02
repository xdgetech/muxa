//! Protocol v2 (`protocol/PROTOCOL-v2.md`, ADR 0067): binary frames with JSON
//! control messages on channel 0. Pure encoding and decoding, no i/o.

use std::collections::BTreeMap;

use serde::{Deserialize, Serialize};

pub use crate::host_check::{Check, CheckState, Fix, HostCheck, SuggestedRoot};
pub use crate::settings::{ProjectSpec, Settings, SettingsOp};

pub const VERSION: u32 = 2;
/// The largest payload of one frame.
pub const MAX_PAYLOAD: usize = 16 * 1024 * 1024;
/// Output credit each terminal channel starts with.
pub const INITIAL_CREDIT: u32 = 256 * 1024;
pub const HEADER: usize = 9;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Kind {
    Data,
    Credit,
    Close,
    Resize,
    Ack,
}

impl Kind {
    pub fn code(self) -> u8 {
        match self {
            Kind::Data => 0,
            Kind::Credit => 1,
            Kind::Close => 2,
            Kind::Resize => 3,
            Kind::Ack => 4,
        }
    }

    pub fn from_code(code: u8) -> Option<Kind> {
        Some(match code {
            0 => Kind::Data,
            1 => Kind::Credit,
            2 => Kind::Close,
            3 => Kind::Resize,
            4 => Kind::Ack,
            _ => return None,
        })
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Frame {
    pub channel: u32,
    pub kind: Kind,
    pub payload: Vec<u8>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum FrameError {
    TooLarge(usize),
    UnknownKind(u8),
}

impl std::fmt::Display for FrameError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            FrameError::TooLarge(n) => write!(f, "frame payload of {n} bytes is over 16 MiB"),
            FrameError::UnknownKind(k) => write!(f, "unknown frame kind {k}"),
        }
    }
}

impl std::error::Error for FrameError {}

impl Frame {
    pub fn new(channel: u32, kind: Kind, payload: Vec<u8>) -> Frame {
        Frame {
            channel,
            kind,
            payload,
        }
    }

    /// A control message on channel 0.
    pub fn control<T: Serialize>(msg: &T) -> Result<Frame, serde_json::Error> {
        Ok(Frame::new(0, Kind::Data, serde_json::to_vec(msg)?))
    }

    /// Terminal output: `[offset u64 LE][bytes]`.
    pub fn output(channel: u32, offset: u64, bytes: &[u8]) -> Frame {
        Frame::new(channel, Kind::Data, with_u64(offset, bytes))
    }

    /// Terminal input: `[seq u64 LE][bytes]`.
    pub fn input(channel: u32, seq: u64, bytes: &[u8]) -> Frame {
        Frame::new(channel, Kind::Data, with_u64(seq, bytes))
    }

    pub fn ack(channel: u32, seq: u64) -> Frame {
        Frame::new(channel, Kind::Ack, seq.to_le_bytes().to_vec())
    }

    pub fn credit(channel: u32, bytes: u32) -> Frame {
        Frame::new(channel, Kind::Credit, bytes.to_le_bytes().to_vec())
    }

    pub fn resize(channel: u32, cols: u16, rows: u16) -> Frame {
        let mut p = cols.to_le_bytes().to_vec();
        p.extend_from_slice(&rows.to_le_bytes());
        Frame::new(channel, Kind::Resize, p)
    }

    pub fn encode(&self) -> Result<Vec<u8>, FrameError> {
        let len = self.payload.len();
        let len32 = u32::try_from(len)
            .ok()
            .filter(|_| len <= MAX_PAYLOAD)
            .ok_or(FrameError::TooLarge(len))?;
        let mut out = Vec::with_capacity(HEADER + len);
        out.extend_from_slice(&self.channel.to_le_bytes());
        out.push(self.kind.code());
        out.extend_from_slice(&len32.to_le_bytes());
        out.extend_from_slice(&self.payload);
        Ok(out)
    }

    /// Takes one whole frame from the front of `buf`, if it holds one.
    pub fn decode(buf: &mut Vec<u8>) -> Result<Option<Frame>, FrameError> {
        if buf.len() < HEADER {
            return Ok(None);
        }
        let len = u32::from_le_bytes([buf[5], buf[6], buf[7], buf[8]]) as usize;
        if len > MAX_PAYLOAD {
            return Err(FrameError::TooLarge(len));
        }
        let kind = Kind::from_code(buf[4]).ok_or(FrameError::UnknownKind(buf[4]))?;
        if buf.len() < HEADER + len {
            return Ok(None);
        }
        let channel = u32::from_le_bytes([buf[0], buf[1], buf[2], buf[3]]);
        let payload = buf[HEADER..HEADER + len].to_vec();
        buf.drain(..HEADER + len);
        Ok(Some(Frame {
            channel,
            kind,
            payload,
        }))
    }

    /// The u64 prefix of an output, input or ack payload, and the rest.
    pub fn split_u64(&self) -> Option<(u64, &[u8])> {
        let (head, rest) = self.payload.split_first_chunk::<8>()?;
        Some((u64::from_le_bytes(*head), rest))
    }

    pub fn as_u32(&self) -> Option<u32> {
        self.payload
            .as_slice()
            .try_into()
            .ok()
            .map(u32::from_le_bytes)
    }

    pub fn as_size(&self) -> Option<(u16, u16)> {
        match self.payload.as_slice() {
            [c0, c1, r0, r1] => Some((
                u16::from_le_bytes([*c0, *c1]),
                u16::from_le_bytes([*r0, *r1]),
            )),
            _ => None,
        }
    }
}

fn with_u64(n: u64, bytes: &[u8]) -> Vec<u8> {
    let mut p = Vec::with_capacity(8 + bytes.len());
    p.extend_from_slice(&n.to_le_bytes());
    p.extend_from_slice(bytes);
    p
}

/// What a program reported with OSC 7501.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Status {
    pub state: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub app: Option<String>,
}

/// A terminal's facts. Never its screen.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Terminal {
    pub id: String,
    #[serde(default)]
    pub name: Option<String>,
    pub live: bool,
    #[serde(default)]
    pub status: Option<Status>,
    #[serde(default)]
    pub labels: BTreeMap<String, String>,
    pub cols: u16,
    pub rows: u16,
    /// When `status` last changed, in Unix ms (ADR 0106). For a paused
    /// Task: when it paused.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub state_since_ms: Option<u64>,
    /// When a client last sent `opened` for this terminal, in Unix ms.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub opened_ms: Option<u64>,
}

/// A paused Task (ADR 0104): its agent as it was when it paused, with
/// `live: false` and no status. The id stays the Task's id while it is paused.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Paused {
    pub terminal: Terminal,
    /// Unix seconds.
    pub paused_at: u64,
    /// The Task Loop that was active at pause; resume arms it again.
    #[serde(rename = "loop", default, skip_serializing_if = "Option::is_none")]
    pub task_loop: Option<LoopSpec>,
}

/// The user's piece of work (ADR 0123): one or more Tasks.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Thread {
    pub id: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub workspace: Option<String>,
    /// The Workspace's Project it belongs to (ADR 0126).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub project: Option<String>,
    /// `claude-code` or `codex`, when the user picked one for it: what its
    /// Tasks start on (ADR 0137).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub agent: Option<String>,
    pub title: String,
    /// Unix seconds.
    pub created: u64,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub done: bool,
    /// The oldest first.
    #[serde(default)]
    pub tasks: Vec<ThreadTask>,
    /// The steps the Workspace Bot proposed (ADR 0125).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub plan: Option<Plan>,
}

/// The Workspace Bot's plan for a Thread (ADR 0125). The host starts its
/// steps after the user approved it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Plan {
    pub state: PlanState,
    /// Changes each time the plan needs the user; an approval names the one
    /// the user saw.
    pub revision: u32,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub summary: Option<String>,
    pub steps: Vec<PlanStep>,
    /// Why it asks or stopped.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub why: Option<String>,
    /// What the Bot says about the whole result.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub report: Option<String>,
    /// Times the host woke the Bot since the user last spoke.
    #[serde(default)]
    pub wakes: u32,
    /// When the Bot was told that every step is accepted, Unix seconds.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub told: Option<u64>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum PlanState {
    /// Waits for the user's approval; no step starts.
    Proposed,
    Active,
    /// The Bot stopped and asks the user; `why` says what.
    Asking,
    /// The user stopped it.
    Stopped,
    /// Every step is accepted; the user reviews the Thread.
    Done,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PlanStep {
    pub id: String,
    pub title: String,
    pub goal: String,
    pub place: PlaceSpec,
    /// The steps that must be accepted first.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub after: Vec<String>,
    /// Files in the Bot's place that go to the step's Task (ADR 0134).
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub images: Vec<String>,
    /// `claude-code` or `codex`; absent: the Thread's (ADR 0137).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub agent: Option<String>,
    pub state: StepState,
    /// The step's Task; a restart of its agent changes it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub terminal: Option<String>,
    /// Changes the Bot asked for by itself.
    #[serde(default)]
    pub changes: u32,
    #[serde(default)]
    pub failures: u32,
    /// The Task's review, or why the step failed.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub report: Option<StepReport>,
    /// Why the Bot accepted it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub accepted: Option<String>,
    /// What the user told the Task, until the Bot heard it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub reply: Option<String>,
    /// When the Bot was told about `report` or `reply`, Unix seconds.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub told: Option<u64>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum StepState {
    /// Not started.
    Waiting,
    Working,
    /// The Bot reviews it.
    Review,
    Failed,
    /// The user reviews it.
    User,
    Accepted,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct StepReport {
    pub note: String,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub links: Vec<ItemLink>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub files: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ThreadTask {
    /// The Task's agent; a restart changes it.
    pub terminal: String,
    pub title: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub dir: Option<String>,
    /// It leads to the repo once the worktree is gone (ADR 0132).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub branch: Option<String>,
    /// Approved or closed.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub closed: bool,
    /// The Workspace Bot started it (ADR 0124).
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub by_bot: bool,
    /// The user opened it in Focus (ADR 0127). Absent for a Task from before
    /// the host counted this.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub opened: Option<bool>,
}

/// How much the user stepped in (ADR 0127). It never leaves the host by itself.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct WorkStats {
    pub days: u32,
    /// Tasks closed in the period.
    pub tasks: u32,
    /// Of them, never opened in Focus.
    pub unopened: u32,
    /// Of them, started by the Workspace Bot.
    pub by_bot: u32,
    /// Threads done in the period.
    pub threads: u32,
    /// What the user wrote or decided in those Threads.
    pub interventions: u32,
}

/// What a Workspace's Bot did last (ADR 0124), the oldest first.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct WorkspaceBot {
    pub workspace: String,
    #[serde(default)]
    pub actions: Vec<BotAction>,
    /// Where the user's messages stand (ADR 0141), one for each place.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub talks: Vec<BotTalk>,
}

/// The user's last messages to a Workspace Bot from one place (ADR 0141): a
/// Thread, a Project, or the Workspace when it names neither.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct BotTalk {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub project: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub thread: Option<String>,
    /// `queued`, `working`, `waiting` (the Bot asks the user) or `unread`; a
    /// client shows no mark for another value.
    pub state: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct BotAction {
    /// Unix seconds.
    pub at: u64,
    /// `start-task`, `reply`, `plan`, `accept`, `change`, `ask` or `report`; a client
    /// shows another value as plain text.
    pub kind: String,
    /// The Task's title.
    pub title: String,
    /// Of a refused action: the one it named, else the one the user picked.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub thread: Option<String>,
    /// Only without a `thread`: the Project the user wrote in (ADR 0141).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub project: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub terminal: Option<String>,
    /// Why the host refused it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
}

/// A message the user wrote without a place (ADR 0128).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Filing {
    pub id: String,
    /// Unix seconds.
    pub at: u64,
    pub state: FilingState,
    pub text: String,
    /// The images that go with it (ADR 0134).
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub images: Vec<String>,
    /// Where it went, once `sent`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub place: Option<FilingPlace>,
    /// The Workspace Bot's agent that got it, once `sent`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub terminal: Option<String>,
    /// Up to 3 likely places in state `choose`. Empty: any place.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub choices: Vec<FilingPlace>,
    /// Why it was not sent.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum FilingState {
    /// The host looks for the place.
    Finding,
    /// The user picks it.
    Choose,
    Sent,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct FilingPlace {
    pub workspace: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub project: Option<String>,
}

/// What the user or the work said, the oldest first.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ThreadEntry {
    /// Unix seconds.
    pub at: u64,
    /// `task`, `message`, `review`, `reply`, `bot-reply`, `approved` or `closed`; a client shows
    /// another value as plain text.
    pub kind: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub text: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub terminal: Option<String>,
}

/// A Thread with its log.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ThreadRecord {
    pub thread: Thread,
    #[serde(default)]
    pub log: Vec<ThreadEntry>,
    /// What each Task's last review named (ADR 0132).
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub outputs: Vec<TaskOutputs>,
}

/// The files and pages to look at of one Task.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct TaskOutputs {
    pub terminal: String,
    /// Unix seconds.
    pub at: u64,
    /// Relative to the Task's working place.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub files: Vec<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub links: Vec<ItemLink>,
}

/// A place a client asks for (ADR 0068). A repo is absolute, or relative
/// to the Workspace's root as in ADR 0031.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "kebab-case")]
pub enum PlaceSpec {
    /// A new folder in the Workspace's tasks folder.
    Folder,
    /// A worktree of `repo` on a new or existing `branch`.
    Branch {
        repo: String,
        branch: String,
        #[serde(default)]
        base: Option<String>,
    },
    /// The repo's main checkout, never written.
    Read { repo: String },
    /// A folder or worktree that already exists in the Workspace: nothing is
    /// made. It is the working place.
    Existing { path: String },
    /// The repo's own checkout as the working place, as it is (ADR 0077).
    /// It is the only place; one muxa agent works there at a time.
    Checkout { repo: String },
    /// Every repo of the Workspace, each as a `read` place, beside the
    /// Task's folder (ADR 0077).
    AllRead,
}

/// A Task's place as it is: the `muxa.places` label of its agent terminal
/// holds a JSON list of them, the working place first.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Place {
    pub kind: PlaceKind,
    pub path: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub branch: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum PlaceKind {
    Folder,
    Branch,
    Read,
    /// A repo's own checkout; `branch` is the one it had when the Task started.
    Checkout,
}

/// How a program or stream ended; the CLOSE payload from the server.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Exit {
    pub reason: String,
    #[serde(default)]
    pub exit_code: Option<i64>,
    #[serde(default)]
    pub signal: Option<i64>,
}

/// Client → server on channel 0.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "kebab-case")]
pub enum ClientMsg {
    Hello {
        version: u32,
        client: String,
        #[serde(default)]
        resume: Option<Resume>,
    },
    Terminals {
        id: u64,
    },
    Attach {
        id: u64,
        terminal: String,
        cols: u16,
        rows: u16,
        #[serde(default)]
        history: u32,
    },
    Detach {
        id: u64,
        channel: u32,
    },
    /// Starts a Task's agent in its working place, or finds the one running
    /// there (ADR 0068).
    StartTask {
        id: u64,
        workspace: String,
        title: String,
        #[serde(default)]
        goal: Option<String>,
        /// Empty: one folder.
        #[serde(default)]
        places: Vec<PlaceSpec>,
        /// Deprecated and ignored: the agent gets all the Workspace's
        /// connections and MCP servers (ADR 0075). Still accepted.
        #[serde(default)]
        connections: Vec<String>,
        #[serde(default)]
        mcp: Vec<String>,
        /// Claude Code starts in plan mode (ADR 0060).
        #[serde(default)]
        plan: bool,
        /// A Task Loop on the agent from its start.
        #[serde(default, rename = "loop")]
        task_loop: Option<LoopSpec>,
        /// Talk to this Bot of the Workspace (ADR 0083): a folder Task whose
        /// agent starts from the Bot's Soul and Memory. A name with no Bot
        /// yet: the talk may propose adding it.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        bot: Option<String>,
        /// Claude Code runs with `--chrome` (ADR 0107). Absent: off, or for
        /// an adopted place, the choice of its paused record.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        chrome: Option<bool>,
        /// `claude-code` or `codex`: the agent of this Task, and of its
        /// Thread when that is new (ADR 0137). Absent: the Thread's, else
        /// the Workspace's with its fallback.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        agent: Option<String>,
        /// The Thread the Task belongs to (ADR 0123). Absent: a new one.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        thread: Option<String>,
        /// The Project of a new Thread (ADR 0126). Absent: the one of the
        /// first repo. A Task in a Thread gets the Thread's.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        project: Option<String>,
    },
    /// Every Thread without its log, the newest first (ADR 0123).
    Threads {
        id: u64,
    },
    /// One Thread with its log.
    Thread {
        id: u64,
        thread: String,
    },
    /// A file of a Thread's `outputs` (ADR 0132).
    ThreadOutput {
        id: u64,
        thread: String,
        terminal: String,
        path: String,
    },
    /// Closes the Thread's open Tasks and marks it done (ADR 0131), or opens
    /// it again.
    ThreadDone {
        id: u64,
        thread: String,
        done: bool,
        /// Absent: `remove`, which also asks about agents that still work.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        worktree: Option<WorktreeMode>,
    },
    /// Moves the Thread to a Project of its Workspace, or to none (ADR 0126).
    ThreadProject {
        id: u64,
        thread: String,
        #[serde(default)]
        project: Option<String>,
    },
    /// Approves the Thread's plan as the user saw it, or lets a plan that
    /// asks go on (ADR 0125).
    PlanApprove {
        id: u64,
        thread: String,
        revision: u32,
    },
    /// Ends the Thread's plan. Its running Tasks stay.
    PlanStop {
        id: u64,
        thread: String,
    },
    /// The user's message to a Task's agent (ADR 0132).
    TaskMessage {
        id: u64,
        terminal: String,
        text: String,
    },
    /// The user's message to the Workspace's Bot (ADR 0124).
    WorkspaceMessage {
        id: u64,
        workspace: String,
        text: String,
        /// The Thread the user picked. Absent: the Bot picks.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        thread: Option<String>,
        /// The Project the user wrote in (ADR 0128): a new Thread of this
        /// message goes into it. A `thread` wins.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        project: Option<String>,
        /// Names from `message-image`, in order (ADR 0134).
        #[serde(default, skip_serializing_if = "Vec::is_empty")]
        images: Vec<String>,
    },
    /// The user saw the Bot's answer to what they wrote in this place (ADR 0141).
    WorkspaceRead {
        id: u64,
        workspace: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        project: Option<String>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        thread: Option<String>,
    },
    /// Keeps an image on the host for a `workspace-message` or a
    /// `message-file` (ADR 0134). `data` is base64.
    MessageImage {
        id: u64,
        name: String,
        data: String,
    },
    /// The user's message without a place: the host finds the Workspace
    /// whose Bot gets it (ADR 0128).
    MessageFile {
        id: u64,
        text: String,
        #[serde(default, skip_serializing_if = "Vec::is_empty")]
        images: Vec<String>,
    },
    /// The messages without a place, the oldest first.
    Filings {
        id: u64,
    },
    /// The user picks the place of a message that was not sent.
    FilingSend {
        id: u64,
        filing: String,
        workspace: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        project: Option<String>,
    },
    /// Forgets a message of `filings`. One that was sent stays sent.
    FilingDrop {
        id: u64,
        filing: String,
    },
    /// What the Workspace Bots did last.
    WorkspaceBots {
        id: u64,
    },
    /// Asks for `changed`, `removed`, `resync` and `inbox` notifications.
    Watch {
        id: u64,
    },
    Inbox {
        id: u64,
    },
    /// Reads a Capture line into fields, for the client to show as chips.
    /// `today` is the device's local date, `YYYY-MM-DD`.
    ParseCapture {
        id: u64,
        text: String,
        today: String,
    },
    InboxAdd {
        id: u64,
        kind: ItemKind,
        title: String,
        #[serde(default)]
        note: Option<String>,
        #[serde(default)]
        workspace: Option<String>,
        #[serde(default)]
        due: Option<String>,
    },
    /// Puts an open item at `index` in the manual order.
    InboxMove {
        id: u64,
        item: String,
        index: usize,
    },
    /// Moves an open item to the bottom (ADR 0096).
    InboxLater {
        id: u64,
        item: String,
        /// Sent by apps before ADR 0096; ignored.
        #[serde(default)]
        until: Option<i64>,
    },
    InboxDone {
        id: u64,
        item: String,
    },
    InboxReopen {
        id: u64,
        item: String,
    },
    InboxDelete {
        id: u64,
        item: String,
    },
    /// Deletes every open and done item older than `days` (ADR 0095),
    /// except protected ones (ADR 0118).
    InboxDeleteOlder {
        id: u64,
        days: u32,
    },
    /// As [`ClientMsg::InboxDeleteOlder`], for one `category`; `""` is the
    /// items with none (ADR 0118).
    InboxDeleteCategory {
        id: u64,
        days: u32,
        category: String,
    },
    InboxProtect {
        id: u64,
        item: String,
    },
    InboxUnprotect {
        id: u64,
        item: String,
    },
    Routines {
        id: u64,
    },
    /// Runs a Routine now, outside its schedule.
    RunRoutine {
        id: u64,
        workspace: String,
        name: String,
    },
    /// Starts a shell in the working place of the Task whose agent this is
    /// (ADR 0079).
    TaskShell {
        id: u64,
        terminal: String,
    },
    /// Closes the Task of this agent terminal as `inbox-approve` does, and
    /// marks its open items Done (ADR 0079).
    CloseTask {
        id: u64,
        terminal: String,
        /// Absent: `remove`.
        #[serde(default)]
        worktree: Option<WorktreeMode>,
    },
    /// Stops the Task's agent and shells and keeps the Task (ADR 0104).
    PauseTask {
        id: u64,
        terminal: String,
    },
    /// Runs a paused Task's agent again; `terminal` is the paused id.
    ResumeTask {
        id: u64,
        terminal: String,
    },
    /// Runs a Task's agent again with Claude in Chrome on or off, keeping its
    /// conversation (ADR 0107): a pause, then a resume.
    RestartTask {
        id: u64,
        terminal: String,
        chrome: bool,
    },
    PausedTasks {
        id: u64,
    },
    /// ADR 0127.
    Stats {
        id: u64,
        days: u32,
    },
    /// The user opened this Task on a device (ADR 0106).
    Opened {
        id: u64,
        terminal: String,
    },
    /// A file from the user's device into the Task's working place, under
    /// `.muxa/uploads/` (ADR 0081). `data` is base64.
    Upload {
        id: u64,
        terminal: String,
        name: String,
        data: String,
    },
    /// Ends a Task's shell and removes its terminal. Only those.
    CloseTerminal {
        id: u64,
        terminal: String,
    },
    /// The Task of this agent terminal is ready for review: one Review item
    /// while it is open.
    TaskReview {
        id: u64,
        terminal: String,
        #[serde(default)]
        note: Option<String>,
    },
    /// The documents, changed files or images of the terminal's folder.
    ReaderList {
        id: u64,
        terminal: String,
        kind: ReaderKind,
        /// Documents: HTML files too (ADR 0065).
        #[serde(default)]
        html: bool,
    },
    /// Opens a listed file and follows it until `reader-close`.
    ReaderOpen {
        id: u64,
        terminal: String,
        kind: ReaderKind,
        path: String,
        #[serde(default)]
        html: bool,
        /// Changes: which diff. Absent: uncommitted.
        #[serde(default)]
        scope: Option<DiffScope>,
    },
    ReaderClose {
        id: u64,
        reader: u32,
    },
    /// The documents and images listed under `folder` of the terminal's
    /// folder, as one zip (ADR 0101). Empty `folder`: every listed file.
    ReaderFolder {
        id: u64,
        terminal: String,
        folder: String,
    },
    /// The Task Loops of the live Task agents.
    Loops {
        id: u64,
    },
    /// Starts or restarts the Task Loop of an agent terminal.
    LoopStart {
        id: u64,
        terminal: String,
        #[serde(rename = "loop")]
        spec: LoopSpec,
        /// The failed checks count from 0 again.
        #[serde(default)]
        reset: bool,
    },
    LoopStop {
        id: u64,
        terminal: String,
    },
    /// Follows the conversation of a Task's agent until `chat-close`.
    ChatOpen {
        id: u64,
        terminal: String,
    },
    ChatClose {
        id: u64,
        chat: u32,
    },
    /// An image that an entry of a followed conversation names (ADR 0151).
    ChatImage {
        id: u64,
        chat: u32,
        /// As the entry names it: the destination of a Markdown image, or a
        /// tool image's `path`.
        path: String,
    },
    /// The Workspaces of `workspaces.toml`, for starting a Task. Nothing secret.
    Workspaces {
        id: u64,
    },
    /// Each subscription and the plan limits its agents last reported (ADR 0103).
    Subscriptions {
        id: u64,
    },
    /// The tokens agents used on one day, by Workspace and by Task (ADR 0103
    /// §6). `day` is `YYYY-MM-DD` on the host's clock; absent, today.
    TokenUsage {
        id: u64,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        day: Option<String>,
    },
    /// Opens the agent's own login for a subscription in a host terminal,
    /// or the one already open (ADR 0103 §7). Answers `started`.
    LoginStart {
        id: u64,
        subscription: String,
    },
    /// The disk use of Task places, build folders and leftovers (ADR 0102).
    Disk {
        id: u64,
    },
    /// The host's CPU, memory and disks, and what uses them (ADR 0105).
    Host {
        id: u64,
    },
    /// What the host still needs before its first Task (ADR 0111).
    HostCheck {
        id: u64,
    },
    /// `host` notifications every 10 s until `host-unwatch`.
    HostWatch {
        id: u64,
    },
    HostUnwatch {
        id: u64,
    },
    /// Removes rows of `disk`. Empty `paths` means every row `disk` marks
    /// `cleanable`. `force` removes the named rows even when they hold work,
    /// and needs `paths`. A held place is never removed.
    DiskClean {
        id: u64,
        #[serde(default)]
        paths: Vec<String>,
        #[serde(default)]
        force: bool,
        #[serde(default = "yes")]
        dry_run: bool,
    },
    /// Lists the worktrees and iOS Simulators that nothing uses (ADR 0143),
    /// and removes them unless `dry_run`. `force` also takes worktrees with
    /// uncommitted or unmerged work, never one in use.
    DiskUnused {
        id: u64,
        #[serde(default)]
        worktrees: bool,
        #[serde(default)]
        simulators: bool,
        #[serde(default)]
        force: bool,
        #[serde(default = "yes")]
        dry_run: bool,
    },
    /// Approves a Review item: closes its Task (ADR 0068 §7, ADR 0043).
    InboxApprove {
        id: u64,
        item: String,
        /// Absent: `remove`.
        #[serde(default)]
        worktree: Option<WorktreeMode>,
    },
    /// Types the user's comment into the Task's agent, and resolves the
    /// Review item.
    InboxRequestChanges {
        id: u64,
        item: String,
        comment: String,
        /// Names from `message-image`, for the item of a plan: its Bot takes
        /// the answer (ADR 0134).
        #[serde(default)]
        images: Vec<String>,
    },
    /// Runs again what made a Failed item, and resolves it.
    InboxRetry {
        id: u64,
        item: String,
    },
    /// Applies an item's settings proposal with its revision, and marks the
    /// item Done (ADR 0083).
    InboxApply {
        id: u64,
        item: String,
    },
    /// Accepts or dismisses an item's suggestion (ADR 0084).
    InboxSuggestion {
        id: u64,
        item: String,
        accept: bool,
    },
    /// The host's editable settings (ADR 0074).
    Settings {
        id: u64,
    },
    /// Applies `ops` when `revision` is still the current one.
    SettingsUpdate {
        id: u64,
        revision: String,
        ops: Vec<SettingsOp>,
    },
    /// Adds one Inbox item per open v1 Task whose place is still there.
    MigrateV1 {
        id: u64,
        #[serde(default)]
        dry_run: bool,
    },
}

fn yes() -> bool {
    true
}

/// How a place is held (ADR 0102 §3).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum Hold {
    /// A live terminal works there.
    Live,
    /// A paused Task resumes there.
    Paused,
    /// Only an open Inbox item needs it, mostly of an ended agent.
    Ended,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum DiskKind {
    /// A worktree muxa made for a Task.
    TaskWorktree,
    /// A Task's folder under `<root>/tasks`.
    TaskFolder,
    /// A worktree of a Workspace repo that muxa did not make.
    Worktree,
    /// A worktree under `<repo>/.claude/worktrees`, made by Claude Code.
    ClaudeWorktree,
    /// A folder on the build disk that no place links to.
    BuildFolder,
}

/// One row of `disk`. Sizes are in bytes, None when they could not be read.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DiskRow {
    pub path: String,
    pub kind: DiskKind,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub workspace: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub branch: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub bytes: Option<u64>,
    /// The place's folders on the build disk.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub build_bytes: Option<u64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub held: Option<Hold>,
    /// No uncommitted changes. None for a row that is not a worktree.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub clean: Option<bool>,
    /// The branch is in the base. None for a row that is not a worktree.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub merged: Option<bool>,
    /// `disk-clean` without `force` removes it.
    pub cleanable: bool,
    /// Why it is not cleanable, for a row that nothing holds.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub why: Option<String>,
}

/// One worktree of `disk-unused`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct UnusedWorktree {
    #[serde(flatten)]
    pub row: DiskRow,
    /// It goes, or went when this was not a dry run.
    pub remove: bool,
    /// What removing it loses; absent when the host did not have to look.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub losses: Option<WorkLosses>,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct WorkLosses {
    /// Changed and new files that no commit has.
    pub files: u64,
    /// Files only deleted: the last commit has them.
    pub deleted: u64,
    /// Commits that no remote has. The branch keeps them.
    pub commits: u64,
}

/// One iOS Simulator of `disk-unused`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct UnusedSimulator {
    pub udid: String,
    pub name: String,
    /// `iOS 27.2`.
    pub runtime: String,
    /// Its runtime is installed.
    pub available: bool,
    pub bytes: u64,
    /// It goes, or went when this was not a dry run.
    pub remove: bool,
    /// Why it goes or stays.
    pub why: String,
}

/// A sample of the host's resources (ADR 0105). Sizes are bytes; CPU is a
/// percent of all cores together.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct HostReport {
    /// When it was sampled, in ms since the Unix epoch.
    pub sampled_ms: u64,
    pub cpu: HostCpu,
    /// The 1, 5 and 15 minute load averages.
    pub load: [f32; 3],
    pub memory: HostMemory,
    pub swap: HostSwap,
    pub disks: Vec<HostDisk>,
    /// Biggest first: Tasks and talks, then the rest.
    pub groups: Vec<UsageGroup>,
    /// Values past the host's limits: `cpu`, `memory`, `disk:<path>`.
    pub alerts: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct HostCpu {
    pub percent: f32,
    pub cores: u32,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct HostMemory {
    pub total: u64,
    pub used: u64,
    /// None where the OS keeps no compressed memory.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub compressed: Option<u64>,
    pub pressure: Pressure,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Pressure {
    Normal,
    Warn,
    Critical,
    /// A value a newer host added.
    #[serde(other)]
    Unknown,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct HostSwap {
    pub used: u64,
    pub total: u64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct HostDisk {
    /// `system` or `build`.
    pub name: String,
    pub path: String,
    pub free: u64,
    pub total: u64,
}

/// What uses the host's CPU and memory, grouped by what the user can act on.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct UsageGroup {
    pub kind: UsageKind,
    /// A Task's title, an app's bundle name, or a process name. Never a
    /// command line.
    pub name: String,
    /// The agent terminal of a Task, talk, Routine run or team member.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub terminal: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub workspace: Option<String>,
    pub cpu: f32,
    /// The memory the OS charges to the group, in bytes: the footprint
    /// (Activity Monitor's Memory) on macOS, resident memory on Linux.
    pub memory: u64,
    pub processes: u32,
    /// When the agent last reported `done` or `idle`; None while it works.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub idle_since_ms: Option<u64>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum UsageKind {
    Task,
    Routine,
    Member,
    /// Claude Code processes that no muxa terminal holds.
    ClaudeOutside,
    Simulator,
    Docker,
    /// Virtual machines, such as the one Docker runs.
    Vm,
    App,
    Other,
    /// A value a newer host added.
    #[serde(other)]
    Unknown,
}

/// A row `disk-clean` did not remove, and why.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DiskKept {
    pub path: String,
    pub why: String,
}

/// What closing a Task does with a branch worktree that holds work.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum WorktreeMode {
    /// Only a clean and merged worktree goes; else `would-lose-work`.
    #[default]
    Remove,
    /// It goes anyway, its branch with `git branch -D`.
    Force,
}

/// A subscription, a named agent login, and the plan limits its agents last
/// reported (ADR 0103). No credential and no account.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SubscriptionUsage {
    pub name: String,
    /// `claude-code` or `codex`.
    pub agent: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub plan: Option<String>,
    /// Shortest first; empty before its first report.
    #[serde(default)]
    pub windows: Vec<UsageWindow>,
    /// Unix seconds of the last report; None before the first.
    #[serde(default)]
    pub as_of: Option<u64>,
}

/// The tokens of one day on the host's clock, from the agents' transcripts
/// (ADR 0103 §6). Tokens only: no vendor tells a share of a plan.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct TokenUsage {
    /// `YYYY-MM-DD`.
    pub day: String,
    /// Most first.
    pub workspaces: Vec<WorkspaceTokens>,
    /// The folders inside a Workspace other than its root, most first: a
    /// Task's working place or a Routine's run folder. At most 50.
    pub tasks: Vec<TaskTokens>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct WorkspaceTokens {
    pub workspace: String,
    #[serde(flatten)]
    pub tokens: Tokens,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct TaskTokens {
    pub workspace: String,
    /// The working folder, as a Task agent's `muxa.dir` names it.
    pub dir: String,
    /// The folder's name.
    pub title: String,
    #[serde(flatten)]
    pub tokens: Tokens,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Tokens {
    /// Input not read from a cache.
    pub input: u64,
    /// Input read from a cache.
    pub cached: u64,
    /// Output, reasoning included.
    pub output: u64,
}

/// One plan window: 300 minutes, 10080 minutes (a week).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct UsageWindow {
    pub minutes: u32,
    /// 0 to 100, rounded.
    pub used_percent: u32,
    /// Unix seconds. A time in the past: the window reset, with no report since.
    pub resets_at: u64,
}

/// A Workspace as a client may see it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Workspace {
    pub name: String,
    pub root: String,
    /// The repos as `start-task` takes them: relative to the root, or a
    /// listed repo's folder name.
    pub repos: Vec<String>,
    /// The agent's program name, e.g. `claude`; never its arguments or
    /// environment.
    #[serde(default)]
    pub agent: Option<String>,
    /// `null` when the Workspace runs no Task Loops.
    #[serde(rename = "loop")]
    pub task_loop: Option<WorkspaceLoop>,
    pub connections: Vec<WorkspaceConnection>,
    /// The `[[workspace.mcp]]` servers every agent gets (ADR 0069, 0075).
    #[serde(default)]
    pub mcp: Vec<WorkspaceMcp>,
    /// Each repo's checked-out branch, by its name in `repos`. A repo on a
    /// detached HEAD has none.
    #[serde(default, skip_serializing_if = "std::collections::BTreeMap::is_empty")]
    pub branches: std::collections::BTreeMap<String, String>,
    /// ADR 0126.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub projects: Vec<ProjectSpec>,
    /// The agents a Task may ask for (ADR 0137). Empty from an older host,
    /// which only takes the Workspace's own.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub agents: Vec<WorkspaceAgent>,
}

/// An agent a Task of the Workspace may start on, or why it cannot.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct WorkspaceAgent {
    /// `claude-code` or `codex`.
    pub agent: String,
    /// What to do before a Task can start on it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub why: Option<String>,
}

/// An MCP server's name only; its command, URL and variables stay on the host.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct WorkspaceMcp {
    pub name: String,
    /// Always true since ADR 0075: every agent of the Workspace gets it.
    pub default: bool,
    #[serde(default)]
    pub used_by: UsedBy,
    /// Unix seconds when an agent last started with it; `null`: never.
    #[serde(default)]
    pub last_used: Option<u64>,
}

/// Who gets a connection or MCP server now (ADR 0069 §7, ADR 0075): every
/// live Task agent and every Routine of the Workspace.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct UsedBy {
    /// The names of the Routines in `routines.toml` that get it.
    #[serde(default)]
    pub routines: Vec<String>,
    /// The ids of the live Task agent terminals that got it.
    #[serde(default)]
    pub tasks: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct WorkspaceLoop {
    pub checks: LoopChecks,
}

/// The checks a Task Loop may run: `"any"` or a list.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum LoopChecks {
    Any,
    List(Vec<String>),
}

impl Serialize for LoopChecks {
    fn serialize<S: serde::Serializer>(&self, s: S) -> Result<S::Ok, S::Error> {
        match self {
            LoopChecks::Any => s.serialize_str("any"),
            LoopChecks::List(list) => list.serialize(s),
        }
    }
}

impl<'de> Deserialize<'de> for LoopChecks {
    fn deserialize<D: serde::Deserializer<'de>>(d: D) -> Result<Self, D::Error> {
        #[derive(Deserialize)]
        #[serde(untagged)]
        enum Raw {
            Word(String),
            List(Vec<String>),
        }
        match Raw::deserialize(d)? {
            Raw::Word(w) if w == "any" => Ok(LoopChecks::Any),
            Raw::Word(w) => Err(serde::de::Error::custom(format!(
                "checks is \"any\" or a list, not {w:?}"
            ))),
            Raw::List(list) => Ok(LoopChecks::List(list)),
        }
    }
}

/// A connection's name only: its secret never crosses the wire (ADR 0069).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct WorkspaceConnection {
    pub name: String,
    /// Always true since ADR 0075: every agent of the Workspace gets it.
    pub default: bool,
    #[serde(default)]
    pub used_by: UsedBy,
    /// Unix seconds when an agent last started with it; `null`: never.
    #[serde(default)]
    pub last_used: Option<u64>,
}

/// A Routine's id.
#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub struct RoutineRef {
    pub workspace: String,
    pub name: String,
}

/// What changed in a followed conversation (plan F4).
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct ChatUpdate {
    /// `entries` replace everything the client has; else each one replaces
    /// the entry with its id, or is added.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub reset: bool,
    pub entries: Vec<crate::ChatEntry>,
    /// Older entries exist than the reset carries.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub truncated: bool,
    /// What the agent waits on now; absent: nothing known. Every update
    /// carries the current one.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub prompt: Option<ChatPrompt>,
}

/// A choice the agent waits on, with the bytes that pick each option.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ChatPrompt {
    /// The tool entry the agent waits on.
    pub entry: String,
    pub kind: crate::PromptKind,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub question: Option<String>,
    pub options: Vec<ChatOption>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ChatOption {
    pub label: String,
    /// What to send as the terminal's input to pick this option.
    pub input: String,
    /// Declines or cancels, e.g. a deny.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub cancel: bool,
}

/// A Task Loop a client asks for (ADR 0019): after each finished turn the
/// host runs `check` in the working place.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct LoopSpec {
    /// Absent: the Workspace's only allowed check.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub check: Option<String>,
    /// 1 to 10, default 3.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub max_attempts: Option<u32>,
    /// Seconds one check may run: 10 to 3600, default 600.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub timeout: Option<u64>,
}

/// Where a Task Loop stands. Times are Unix seconds.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct LoopInfo {
    pub terminal: String,
    pub check: String,
    pub max_attempts: u32,
    pub timeout: u64,
    /// `armed`, `checking`, `paused`, `passed` or `stopped`.
    pub state: String,
    /// Failed checks so far.
    pub attempts: u32,
    pub armed_at: u64,
    /// When `state` last changed.
    pub since: u64,
    /// Why it is paused or stopped: `waiting`, `limit-reset`, `limit`, `error`, `no-agent`, `user`…
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub reason: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last_check: Option<LastCheck>,
    /// Paused for `limit-reset`: when the fail prompt is typed (ADR 0103 §9).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub resumes_at: Option<u64>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct LastCheck {
    pub attempt: u32,
    /// Absent when the check timed out.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub exit: Option<i32>,
    pub seconds: u64,
    pub at: u64,
}

/// What the Reader lists and opens.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum ReaderKind {
    Docs,
    Changes,
    Images,
}

/// Which diff of a changed file.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum DiffScope {
    /// Against HEAD: staged, unstaged and untracked.
    Uncommitted,
    /// The branch's commits since it left its base.
    Branch,
}

/// A file the Reader may open. Which fields are set depends on the kind.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct ReaderEntry {
    /// Relative to the folder's repo, or to the folder outside a repo.
    pub path: String,
    /// Documents: the first heading, or an HTML `<title>`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub title: Option<String>,
    /// Unix seconds of the last change.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub mtime: Option<u64>,
    /// Images: bytes.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub size: Option<u64>,
    /// Changes.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub status: Option<crate::ChangeStatus>,
    /// Changes: the path before a rename.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub old_path: Option<String>,
    /// Changes: lines added and removed; absent for a binary file.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub added: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub removed: Option<u32>,
    /// Documents: git ignores the file (ADR 0099).
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub ignored: bool,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct ReaderList {
    /// The repo's folder name; absent outside a repo.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub root: Option<String>,
    pub entries: Vec<ReaderEntry>,
    /// More files exist than were listed.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub truncated: bool,
    /// Changes: what the branch's commits changed since it left its base.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub branch: Option<ReaderBranch>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct ReaderBranch {
    /// The ref compared with, e.g. `origin/main`.
    pub base: String,
    pub commits: u32,
    pub entries: Vec<ReaderEntry>,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub truncated: bool,
}

/// An open file as it is now.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct ReaderContent {
    pub path: String,
    /// Documents and diffs.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub text: Option<String>,
    /// The bytes in base64: an image, or an output that `text` cannot carry (ADR 0139).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub data: Option<String>,
    /// A binary file, or a diff of one: no text.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub binary: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub mtime: Option<u64>,
}

/// What an Inbox item asks of the user (ADR 0066).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum ItemKind {
    Review,
    Reply,
    Decide,
    Read,
    Todo,
    Failed,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct InboxItem {
    pub id: String,
    pub kind: ItemKind,
    pub title: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub note: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub workspace: Option<String>,
    /// `YYYY-MM-DD`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub due: Option<String>,
    /// Unix seconds.
    pub created: i64,
    /// `capture`, `task`, or `routine`.
    pub source: String,
    /// The Task agent terminal that made the item.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub terminal: Option<String>,
    /// The Thread whose plan made the item (ADR 0125).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub thread: Option<String>,
    /// The Routine that made the item.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub routine: Option<RoutineRef>,
    /// Where an older Task worked: Resume Task adopts it (`existing`).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub place: Option<ItemPlace>,
    /// Pages the item is about, e.g. a PR or a Slack thread (ADR 0082).
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub links: Vec<ItemLink>,
    /// Files of the Task to look at first, relative to its working place
    /// (ADR 0120). The Reader opens the ones it lists.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub files: Vec<String>,
    /// The agent of `terminal` waits on the user now (ADR 0121). The host
    /// removes the item when it goes on.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub waiting: bool,
    /// What a Decide item proposes. Start Task takes it as the goal.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub proposal: Option<ItemProposal>,
    /// The Bot whose run made the item, in `workspace`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub bot: Option<String>,
    /// Settings a Bot proposes in a talk (ADR 0083): `inbox-apply` applies
    /// them.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub settings_proposal: Option<SettingsProposal>,
    /// What the Capture assistant suggests (ADR 0084).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub suggestion: Option<ItemSuggestion>,
    /// The label of the Routine in `routine` (ADR 0118).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub category: Option<String>,
    /// When the user protected it, Unix seconds: bulk deletes skip it
    /// (ADR 0118).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub protected: Option<i64>,
}

/// Settings changes a Bot proposed, against the settings at `revision`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SettingsProposal {
    pub revision: String,
    pub ops: Vec<SettingsOp>,
}

/// The Capture assistant's suggestion for an item. Each part is optional.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct ItemSuggestion {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub kind: Option<ItemKind>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub workspace: Option<String>,
    /// `YYYY-MM-DD`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub due: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub note: Option<String>,
    /// Titles of the items to make instead of this one.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub split: Vec<String>,
    /// A goal for Start Task.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub task_goal: Option<String>,
    /// A Bot of the suggested (or the item's) Workspace to ask.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub bot: Option<String>,
}

/// A page an item is about. `http` or `https` only.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ItemLink {
    pub url: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub title: Option<String>,
}

/// A change a Routine proposes; muxa never performs it by itself.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ItemProposal {
    pub action: String,
    pub target: String,
    /// The exact text to write.
    pub content: String,
}

/// How a Bot's items ended (ADR 0082): the apps show it beside the Bot.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct BotCount {
    pub workspace: String,
    pub bot: String,
    pub done: u32,
    pub deleted: u32,
    /// The host's local date of `added`, `YYYY-MM-DD`; empty before its first item.
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub day: String,
    /// Items the Bot's runs added on `day` (ADR 0094). Its talks' items and
    /// proposals do not count.
    #[serde(default)]
    pub added: u32,
}

/// An existing working place in a Workspace.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ItemPlace {
    pub workspace: String,
    pub path: String,
}

/// A v1 Task record as `migrate-v1` found it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct V1Task {
    pub id: String,
    pub workspace: String,
    pub title: String,
    pub path: String,
    /// The place is still there.
    pub exists: bool,
    pub status: V1Status,
}

/// What `migrate-v1` does with a v1 Task.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum V1Status {
    /// A dry run: it would be added.
    New,
    Added,
    /// An earlier run added it.
    InInbox,
    /// Its place is gone.
    Missing,
    /// Its Workspace is gone.
    NoWorkspace,
    /// Its place is no longer in its Workspace.
    Outside,
}

/// The whole Inbox: open items in the user's order, then recent done ones.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Inbox {
    pub revision: u64,
    pub items: Vec<InboxItem>,
    pub done: Vec<InboxItem>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub bots: Vec<BotCount>,
}

/// A Routine as the host defines it, with its last run. `(workspace, name)`
/// is its id.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Routine {
    pub workspace: String,
    pub name: String,
    /// Nothing runs, also not `run-routine`, while this is false.
    pub enabled: bool,
    /// `HH:MM` in `timezone`; absent for a Routine that runs only on request.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub at: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub timezone: Option<String>,
    /// The five cron fields; absent means every day.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub schedule: Option<String>,
    /// Unix seconds.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub next_due: Option<i64>,
    /// Unix seconds; a run is going on.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub running_since: Option<i64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last: Option<RoutineLast>,
    /// The Bot that owns it (ADR 0082).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub bot: Option<String>,
    /// The event that runs it, e.g. `review` (ADR 0084).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub on: Option<String>,
    /// Unix seconds: a due run waits until then, while every subscription it
    /// may use is at its limit (ADR 0103 §9).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub waiting_until: Option<i64>,
}

/// How the last run ended.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct RoutineLast {
    /// Unix seconds.
    pub at: i64,
    pub ok: bool,
    /// Why it failed: one sentence with ids only.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub reason: Option<String>,
    /// Items the run published.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub published: Option<u32>,
}

/// A Workspace whose `.muxa/routines.toml` has Routines while
/// `[workspace.routines]` turns them off: none of them run.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct RoutinesOff {
    pub workspace: String,
    pub count: u32,
}

/// A Workspace whose Routines could not be read; it lists none.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct RoutineProblem {
    pub workspace: String,
    pub reason: String,
}

/// A Capture line read into fields.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Capture {
    pub kind: ItemKind,
    pub title: String,
    pub workspace: Option<String>,
    pub due: Option<String>,
}

/// `hello.resume`: the session to continue and where each channel stopped.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Resume {
    pub token: String,
    #[serde(default)]
    pub channels: Vec<ResumeChannel>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ResumeChannel {
    pub channel: u32,
    pub terminal: String,
    /// The next output offset the client expects.
    pub offset: u64,
    /// The last input sequence number the client got an ACK for.
    #[serde(default)]
    pub input_seq: u64,
    pub cols: u16,
    pub rows: u16,
    #[serde(default)]
    pub history: u32,
}

/// Who the host is (ADR 0109): an app connects once per `id`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct HostInfo {
    /// 32 hex digits, made at the daemon's first start and kept.
    pub id: String,
    /// The computer's name.
    pub name: String,
}

/// A channel that continues after a resume.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Resumed {
    pub channel: u32,
    /// The last input the server applied; `None` when it cannot tell.
    pub input_seq: Option<u64>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum ErrorCode {
    BadRequest,
    Version,
    NotFound,
    Backend,
    Closed,
    /// The thing is busy: a Routine already runs.
    Conflict,
    /// Closing would lose uncommitted or unmerged work, or stop an agent of a
    /// Thread that still works; nothing changed.
    WouldLoseWork,
    /// The host locked its settings (`--settings-read-only`).
    ReadOnly,
    /// `muxa-bridge connect` cannot reach the daemon (ADR 0111).
    Daemon,
}

/// Server → client on channel 0.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "kebab-case")]
pub enum ServerMsg {
    Welcome {
        version: u32,
        server: String,
        /// None while the host has no herdr-core: only `host-check` and the
        /// Settings requests work (ADR 0111).
        backend: Option<String>,
        token: String,
        resumed: Vec<Resumed>,
        /// Absent from a server that has no identity (a test server).
        #[serde(default, skip_serializing_if = "Option::is_none")]
        host: Option<HostInfo>,
    },
    Reply {
        id: u64,
        #[serde(flatten)]
        body: Reply,
    },
    Error {
        #[serde(default)]
        id: Option<u64>,
        code: ErrorCode,
        message: String,
    },
    Paint {
        channel: u32,
    },
    /// A terminal started, or its state, size or liveness changed.
    Changed {
        terminal: Terminal,
    },
    Removed {
        terminal: String,
    },
    /// Changes were lost: the client lists the terminals again.
    Resync {},
    /// After `watch`: the Inbox changed.
    Inbox {
        inbox: Inbox,
    },
    /// An open Reader file changed.
    Reader {
        reader: u32,
        content: ReaderContent,
    },
    /// An open Reader file is gone, or cannot be read any more.
    ReaderEnded {
        reader: u32,
        reason: String,
    },
    /// After `watch`: a Task Loop changed. It carries every loop.
    Loops {
        loops: Vec<LoopInfo>,
    },
    /// After `host-watch`: a new sample of the host (ADR 0105).
    Host {
        host: HostReport,
    },
    /// After `watch`: a Task was paused, resumed or closed. Every paused Task.
    Paused {
        paused: Vec<Paused>,
    },
    /// After `watch`: a Thread changed. Every Thread.
    Threads {
        threads: Vec<Thread>,
    },
    /// After `watch`: a Workspace Bot acted, or a talk with one changed.
    /// Every Workspace Bot.
    WorkspaceBots {
        bots: Vec<WorkspaceBot>,
    },
    /// After `watch`: a message without a place changed. Every one.
    Filings {
        filings: Vec<Filing>,
    },
    /// A followed conversation changed.
    Chat {
        chat: u32,
        update: ChatUpdate,
    },
    /// A followed conversation ended, e.g. the agent exited.
    ChatEnded {
        chat: u32,
        reason: String,
    },
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(untagged)]
pub enum Reply {
    Terminals {
        terminals: Vec<Terminal>,
    },
    Attached {
        channel: u32,
    },
    Started {
        terminal: Terminal,
        existing: bool,
    },
    Inbox {
        inbox: Inbox,
    },
    Capture {
        capture: Capture,
    },
    Routines {
        routines: Vec<Routine>,
        problems: Vec<RoutineProblem>,
        #[serde(default, skip_serializing_if = "Vec::is_empty")]
        off: Vec<RoutinesOff>,
    },
    Listed {
        list: ReaderList,
    },
    Opened {
        reader: u32,
        content: ReaderContent,
    },
    Output {
        content: ReaderContent,
    },
    Loops {
        loops: Vec<LoopInfo>,
    },
    Loop {
        #[serde(rename = "loop")]
        info: LoopInfo,
    },
    Chat {
        chat: u32,
        update: ChatUpdate,
        /// The server answers `chat-image`; one before ADR 0151 leaves it out.
        #[serde(default, skip_serializing_if = "std::ops::Not::not")]
        images: bool,
    },
    Workspaces {
        workspaces: Vec<Workspace>,
    },
    Subscriptions {
        subscriptions: Vec<SubscriptionUsage>,
    },
    TokenUsage {
        token_usage: TokenUsage,
    },
    Disk {
        rows: Vec<DiskRow>,
    },
    Host {
        host: HostReport,
    },
    HostCheck {
        host_check: HostCheck,
    },
    DiskCleaned {
        dry_run: bool,
        removed: Vec<String>,
        kept: Vec<DiskKept>,
    },
    DiskUnused {
        dry_run: bool,
        worktrees: Vec<UnusedWorktree>,
        simulators: Vec<UnusedSimulator>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        simulators_off: Option<String>,
    },
    Settings {
        settings: Box<Settings>,
    },
    Migrated {
        tasks: Vec<V1Task>,
        added: u32,
    },
    /// Where an upload went, relative to the Task's working place.
    Uploaded {
        path: String,
    },
    /// A Reader folder as a zip, in base64.
    Zipped {
        zip: String,
    },
    ThreadList {
        threads: Vec<Thread>,
    },
    ThreadOne(ThreadRecord),
    WorkspaceBotList {
        bots: Vec<WorkspaceBot>,
        /// Messages to a Bot take images (ADR 0134). A host before it sends
        /// nothing.
        #[serde(default)]
        images: bool,
        /// `images` can be files of any type (ADR 0136). A host before it
        /// would call each one an image to the Bot.
        #[serde(default)]
        files: bool,
    },
    /// The name of a kept image, for the message.
    ImageKept {
        image: String,
    },
    FilingList {
        filings: Vec<Filing>,
    },
    FilingOne {
        filing: Filing,
    },
    /// The Workspace Bot's agent, which got the message.
    Sent {
        terminal: Terminal,
    },
    PausedList {
        paused: Vec<Paused>,
    },
    Stats {
        stats: WorkStats,
    },
    PausedOne {
        paused: Paused,
    },
    Empty {},
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn frames_decode_only_when_whole() {
        let a = Frame::output(3, 42, b"hi").encode().unwrap();
        let b = Frame::ack(3, 7).encode().unwrap();
        let mut buf = a[..5].to_vec();
        assert_eq!(Frame::decode(&mut buf), Ok(None));
        buf.extend_from_slice(&a[5..]);
        buf.extend_from_slice(&b);
        let out = Frame::decode(&mut buf).unwrap().unwrap();
        assert_eq!(out.split_u64(), Some((42, &b"hi"[..])));
        let ack = Frame::decode(&mut buf).unwrap().unwrap();
        assert_eq!((ack.kind, ack.split_u64()), (Kind::Ack, Some((7, &[][..]))));
        assert!(buf.is_empty());
    }

    #[test]
    fn welcome_names_the_host_when_it_has_one() {
        let old: ServerMsg = serde_json::from_value(json!({
            "type": "welcome", "version": 2, "server": "muxa 0.1.0",
            "backend": "fake", "token": "t", "resumed": []
        }))
        .unwrap();
        let ServerMsg::Welcome { host, .. } = &old else {
            panic!("not a welcome: {old:?}")
        };
        assert_eq!(host, &None);
        assert!(serde_json::to_value(&old).unwrap().get("host").is_none());
        let named = ServerMsg::Welcome {
            version: 2,
            server: "muxa 0.1.0".into(),
            backend: Some("fake".into()),
            token: "t".into(),
            resumed: vec![],
            host: Some(HostInfo {
                id: "0123456789abcdef0123456789abcdef".into(),
                name: "studio".into(),
            }),
        };
        assert_eq!(
            serde_json::to_value(&named).unwrap()["host"],
            json!({"id": "0123456789abcdef0123456789abcdef", "name": "studio"})
        );
    }

    #[test]
    fn terminal_times_are_optional() {
        let old: Terminal = serde_json::from_value(
            json!({"id": "t1", "name": null, "live": true, "cols": 80, "rows": 24}),
        )
        .unwrap();
        assert_eq!((old.state_since_ms, old.opened_ms), (None, None));
        assert!(
            serde_json::to_value(&old)
                .unwrap()
                .get("opened_ms")
                .is_none()
        );
        let timed = Terminal {
            state_since_ms: Some(1_700_000_000_000),
            opened_ms: Some(1_700_000_001_000),
            ..old
        };
        let v = serde_json::to_value(&timed).unwrap();
        assert_eq!(
            (&v["state_since_ms"], &v["opened_ms"]),
            (&json!(1_700_000_000_000u64), &json!(1_700_000_001_000u64))
        );
        let opened: ClientMsg =
            serde_json::from_value(json!({"type": "opened", "id": 9, "terminal": "t1"})).unwrap();
        assert_eq!(
            opened,
            ClientMsg::Opened {
                id: 9,
                terminal: "t1".into()
            }
        );
    }

    #[test]
    fn chrome_matches_the_spec() {
        let start: ClientMsg = serde_json::from_value(json!({"type": "start-task", "id": 1,
            "workspace": "w", "title": "t", "chrome": true}))
        .unwrap();
        assert!(matches!(
            start,
            ClientMsg::StartTask {
                chrome: Some(true),
                ..
            }
        ));
        let old: ClientMsg = serde_json::from_value(
            json!({"type": "start-task", "id": 1, "workspace": "w", "title": "t"}),
        )
        .unwrap();
        assert!(matches!(old, ClientMsg::StartTask { chrome: None, .. }));
        let restart: ClientMsg = serde_json::from_value(
            json!({"type": "restart-task", "id": 2, "terminal": "t1", "chrome": false}),
        )
        .unwrap();
        assert_eq!(
            restart,
            ClientMsg::RestartTask {
                id: 2,
                terminal: "t1".into(),
                chrome: false
            }
        );
    }

    #[test]
    fn bad_frames_are_errors() {
        let mut big = vec![0, 0, 0, 0, 0];
        big.extend_from_slice(&((MAX_PAYLOAD as u32) + 1).to_le_bytes());
        assert!(matches!(
            Frame::decode(&mut big),
            Err(FrameError::TooLarge(_))
        ));
        let mut unknown = vec![0, 0, 0, 0, 9, 0, 0, 0, 0];
        assert_eq!(Frame::decode(&mut unknown), Err(FrameError::UnknownKind(9)));
    }

    #[test]
    fn control_messages_match_the_spec() {
        let hello: ClientMsg = serde_json::from_value(
            json!({"type": "hello", "version": 2, "client": "muxa-cli", "resume": null}),
        )
        .unwrap();
        assert!(matches!(hello, ClientMsg::Hello { version: 2, .. }));
        let resume: ClientMsg = serde_json::from_value(json!({"type": "hello", "version": 2,
            "client": "c", "resume": {"token": "ab", "channels": [{"channel": 3,
            "terminal": "t7", "offset": 10, "input_seq": 2, "cols": 80, "rows": 24}]}}))
        .unwrap();
        let ClientMsg::Hello {
            resume: Some(resume),
            ..
        } = resume
        else {
            panic!("no resume");
        };
        assert_eq!(
            (resume.channels[0].offset, resume.channels[0].history),
            (10, 0)
        );
        assert_eq!(
            serde_json::to_value(Resumed {
                channel: 3,
                input_seq: None
            })
            .unwrap(),
            json!({"channel": 3, "input_seq": null})
        );
        let attach: ClientMsg = serde_json::from_value(
            json!({"type": "attach", "id": 4, "terminal": "t7", "cols": 80, "rows": 24}),
        )
        .unwrap();
        assert_eq!(
            attach,
            ClientMsg::Attach {
                id: 4,
                terminal: "t7".into(),
                cols: 80,
                rows: 24,
                history: 0
            }
        );
        let reply = ServerMsg::Reply {
            id: 4,
            body: Reply::Attached { channel: 1 },
        };
        assert_eq!(
            serde_json::to_value(&reply).unwrap(),
            json!({"type": "reply", "id": 4, "channel": 1})
        );
        let open: ClientMsg = serde_json::from_value(json!({"type": "reader-open", "id": 5,
            "terminal": "t7", "kind": "changes", "path": "a.rs", "scope": "branch"}))
        .unwrap();
        assert!(matches!(
            open,
            ClientMsg::ReaderOpen {
                kind: ReaderKind::Changes,
                scope: Some(DiffScope::Branch),
                html: false,
                ..
            }
        ));
        let opened = ServerMsg::Reply {
            id: 5,
            body: Reply::Opened {
                reader: 2,
                content: ReaderContent {
                    path: "a.rs".into(),
                    text: Some("diff".into()),
                    ..ReaderContent::default()
                },
            },
        };
        let wire = serde_json::to_value(&opened).unwrap();
        assert_eq!(
            wire,
            json!({"type": "reply", "id": 5, "reader": 2, "content": {"path": "a.rs", "text": "diff"}})
        );
        assert_eq!(serde_json::from_value::<ServerMsg>(wire).unwrap(), opened);
        let folder: ClientMsg = serde_json::from_value(json!({"type": "reader-folder", "id": 7,
            "terminal": "t7", "folder": "output/qa"}))
        .unwrap();
        assert!(
            matches!(folder, ClientMsg::ReaderFolder { ref folder, .. } if folder == "output/qa")
        );
        let zipped = ServerMsg::Reply {
            id: 7,
            body: Reply::Zipped { zip: "UEsF".into() },
        };
        let wire = serde_json::to_value(&zipped).unwrap();
        assert_eq!(wire, json!({"type": "reply", "id": 7, "zip": "UEsF"}));
        assert_eq!(serde_json::from_value::<ServerMsg>(wire).unwrap(), zipped);
        let listed = ServerMsg::Reply {
            id: 6,
            body: Reply::Listed {
                list: ReaderList {
                    entries: vec![
                        ReaderEntry {
                            path: "a.rs".into(),
                            status: Some(crate::ChangeStatus::Renamed),
                            old_path: Some("b.rs".into()),
                            ..ReaderEntry::default()
                        },
                        ReaderEntry {
                            path: "out/report.md".into(),
                            ignored: true,
                            ..ReaderEntry::default()
                        },
                    ],
                    ..ReaderList::default()
                },
            },
        };
        let wire = serde_json::to_value(&listed).unwrap();
        assert_eq!(
            wire["list"],
            json!({"entries": [
                {"path": "a.rs", "status": "renamed", "old_path": "b.rs"},
                {"path": "out/report.md", "ignored": true}
            ]})
        );
        assert_eq!(serde_json::from_value::<ServerMsg>(wire).unwrap(), listed);
        let err = ServerMsg::Error {
            id: Some(4),
            code: ErrorCode::NotFound,
            message: "t7".into(),
        };
        assert_eq!(
            serde_json::to_value(&err).unwrap()["code"],
            json!("not-found")
        );
    }

    #[test]
    fn task_actions_and_workspaces_match_the_spec() {
        let approve: ClientMsg = serde_json::from_value(
            json!({"type": "inbox-approve", "id": 1, "item": "i3", "worktree": "force"}),
        )
        .unwrap();
        assert!(matches!(
            approve,
            ClientMsg::InboxApprove {
                worktree: Some(WorktreeMode::Force),
                ..
            }
        ));
        let plain: ClientMsg =
            serde_json::from_value(json!({"type": "inbox-approve", "id": 1, "item": "i3"}))
                .unwrap();
        assert!(matches!(
            plain,
            ClientMsg::InboxApprove { worktree: None, .. }
        ));
        let ws = Workspace {
            name: "app".into(),
            root: "/src".into(),
            repos: vec!["app".into()],
            agent: Some("claude".into()),
            task_loop: Some(WorkspaceLoop {
                checks: LoopChecks::Any,
            }),
            connections: vec![WorkspaceConnection {
                name: "github".into(),
                default: true,
                used_by: UsedBy {
                    routines: vec!["triage".into()],
                    tasks: vec!["t7".into()],
                },
                last_used: Some(1_700_000_000),
            }],
            mcp: vec![WorkspaceMcp {
                name: "docs".into(),
                default: false,
                used_by: UsedBy::default(),
                last_used: None,
            }],
            branches: Default::default(),
            projects: Vec::new(),
            agents: vec![WorkspaceAgent {
                agent: "codex".into(),
                why: Some("no login".into()),
            }],
        };
        let wire = serde_json::to_value(&ws).unwrap();
        assert_eq!(
            wire["agents"],
            json!([{"agent": "codex", "why": "no login"}])
        );
        assert_eq!(
            wire["mcp"],
            json!([{"name": "docs", "default": false,
                "used_by": {"routines": [], "tasks": []}, "last_used": null}])
        );
        assert_eq!(
            wire["connections"][0],
            json!({"name": "github", "default": true,
                "used_by": {"routines": ["triage"], "tasks": ["t7"]}, "last_used": 1_700_000_000})
        );
        // A reply from a daemon before ADR 0069 §7 still reads.
        let old: WorkspaceMcp =
            serde_json::from_value(json!({"name": "docs", "default": true})).unwrap();
        assert_eq!((old.used_by, old.last_used), (UsedBy::default(), None));
        assert_eq!(wire["loop"], json!({"checks": "any"}));
        assert_eq!(serde_json::from_value::<Workspace>(wire).unwrap(), ws);
        let none = Workspace {
            task_loop: None,
            ..ws.clone()
        };
        assert_eq!(serde_json::to_value(&none).unwrap()["loop"], json!(null));
        let list: WorkspaceLoop = serde_json::from_value(json!({"checks": ["make test"]})).unwrap();
        assert_eq!(list.checks, LoopChecks::List(vec!["make test".into()]));
        assert!(serde_json::from_value::<WorkspaceLoop>(json!({"checks": "all"})).is_err());
        assert_eq!(
            serde_json::to_value(ErrorCode::WouldLoseWork).unwrap(),
            json!("would-lose-work")
        );
        // An item stored before items linked what made them still loads.
        let old: InboxItem = serde_json::from_value(json!({"id": "i1", "kind": "failed",
            "title": "x", "created": 1, "source": "routine"}))
        .unwrap();
        assert_eq!((old.terminal, old.routine, old.place), (None, None, None));
    }

    #[test]
    fn adopting_and_migrating_match_the_spec() {
        let place: PlaceSpec =
            serde_json::from_value(json!({"kind": "existing", "path": "/w/tasks/a-t-1"})).unwrap();
        assert_eq!(
            place,
            PlaceSpec::Existing {
                path: "/w/tasks/a-t-1".into()
            }
        );
        let migrate: ClientMsg =
            serde_json::from_value(json!({"type": "migrate-v1", "id": 4})).unwrap();
        assert_eq!(
            migrate,
            ClientMsg::MigrateV1 {
                id: 4,
                dry_run: false
            }
        );
        let item: InboxItem = serde_json::from_value(json!({"id": "i2", "kind": "todo",
            "title": "Resume: Fix", "created": 1, "source": "v1",
            "place": {"workspace": "w", "path": "/w/x"}}))
        .unwrap();
        assert_eq!(item.place.as_ref().map(|p| p.path.as_str()), Some("/w/x"));
        let reply = Reply::Migrated {
            tasks: vec![V1Task {
                id: "t-000001".into(),
                workspace: "w".into(),
                title: "Fix".into(),
                path: "/w/x".into(),
                exists: true,
                status: V1Status::InInbox,
            }],
            added: 0,
        };
        let wire = serde_json::to_value(&reply).unwrap();
        assert_eq!(
            wire,
            json!({"tasks": [{"id": "t-000001", "workspace": "w", "title": "Fix",
                "path": "/w/x", "exists": true, "status": "in-inbox"}], "added": 0})
        );
        assert_eq!(serde_json::from_value::<Reply>(wire).unwrap(), reply);
    }
}
