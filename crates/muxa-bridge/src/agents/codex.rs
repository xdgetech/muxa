//! Codex CLI. Each conversation is appended to
//! `<dir>/sessions/YYYY/MM/DD/rollout-<time>-<id>.jsonl`, whose first line
//! (`session_meta`) names its cwd. Codex records no process id, so a folder's
//! agent is a `codex` process whose cwd is the folder, and its conversation is
//! the rollout for that folder written last, since the process started.
//! Rollouts of Codex's own subagents (an approval reviewer, a spawned thread)
//! share the folder and are skipped.
//! The format is private to Codex; anything unexpected is skipped, never guessed.

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::SystemTime;

use muxa_protocol::{Agent, AgentState, ChatEntry, ChatKind, ChatPrompt, ChatTool, PromptKind};
use serde_json::Value;

use super::log::{EntryLog, INITIAL_ENTRIES, MAX_RESULT, MAX_SUMMARY, MAX_TEXT, cap};
use super::tail::{JsonlTail, Poll};
use super::{AgentAdapter, ChatEvent, ChatSource, CwdsFn, Error, Processes};
use super::{images, question};

pub mod rollouts;

use rollouts::Rollouts;

pub const ID: &str = "codex";
/// Moves Codex's state, and with it the rollouts (ADR 0016).
pub const DIR_ENV: &str = "CODEX_HOME";
/// The process name, the same for the Homebrew and the npm install.
pub const PROCESS: &str = "codex";
/// How often, in polls, the source checks the process and looks for a newer rollout.
const CHECK_EVERY: u32 = 8;
/// The tool Codex asks the user a question with.
const ASK: &str = "request_user_input";
/// The tool Codex opens an image with, also from a script of `exec`.
const VIEW: &str = "view_image";
/// Where Codex keeps the images it generates, by conversation.
const MADE: &str = "generated_images";

type ListProcesses = Box<dyn Fn() -> Result<Processes, Error> + Send>;
type Cwds = Arc<CwdsFn>;

pub struct CodexAdapter {
    rollouts: Arc<Rollouts>,
    /// What a source lists to check that Codex still runs.
    list: fn() -> Result<Processes, Error>,
    cwds: Cwds,
}

impl CodexAdapter {
    pub fn new(dirs: Vec<PathBuf>) -> Self {
        Self {
            rollouts: Arc::new(Rollouts::new(dirs)),
            list: Processes::list,
            cwds: Arc::new(super::process_cwds),
        }
    }
}

impl AgentAdapter for CodexAdapter {
    fn id(&self) -> &'static str {
        ID
    }

    fn open_folder(
        &self,
        dir: &Path,
        procs: &Processes,
    ) -> Result<Option<Box<dyn ChatSource>>, Error> {
        let dir = canonical(dir);
        let Some(started) = started_in(&dir, procs, self.cwds.as_ref())? else {
            return Ok(None);
        };
        // None until Codex writes the rollout with the first prompt.
        let rollout = self.rollouts.find(&dir, started)?;
        Ok(Some(Box::new(CodexSource::new(
            Arc::clone(&self.rollouts),
            dir,
            started,
            rollout,
            Box::new(self.list),
            Arc::clone(&self.cwds),
        ))))
    }
}

fn canonical(path: &Path) -> PathBuf {
    path.canonicalize().unwrap_or_else(|_| path.to_owned())
}

/// When the first `codex` process whose cwd is `dir` started, or None when
/// none runs there.
fn started_in(dir: &Path, procs: &Processes, cwds: &CwdsFn) -> Result<Option<SystemTime>, Error> {
    let pids = procs.named(PROCESS);
    let cwd = cwds(&pids)?;
    Ok(pids
        .into_iter()
        .filter(|pid| cwd.get(pid).is_some_and(|c| canonical(c) == dir))
        .filter_map(|pid| procs.started(pid))
        .min())
}

/// Codex records when a turn starts and ends; it records no approval wait.
fn turn_event(v: &Value) -> Option<Agent> {
    if v.get("type")?.as_str()? != "event_msg" {
        return None;
    }
    let p = &v["payload"];
    let (state, at) = match p.get("type")?.as_str()? {
        "task_started" => (AgentState::Running, "started_at"),
        "task_complete" => (AgentState::Idle, "completed_at"),
        "turn_aborted" => (AgentState::Idle, ""),
        _ => return None,
    };
    Some(Agent {
        state,
        since: p.get(at).and_then(Value::as_u64),
    })
}

pub struct CodexSource {
    rollouts: Arc<Rollouts>,
    /// The folder, canonical.
    dir: PathBuf,
    started: SystemTime,
    path: Option<PathBuf>,
    tail: Option<JsonlTail>,
    conv: Conversation,
    status: Option<Agent>,
    /// The rollout a reset was sent for; None before the first.
    reset_for: Option<Option<PathBuf>>,
    list: ListProcesses,
    cwds: Cwds,
    polls: u32,
}

impl CodexSource {
    fn new(
        rollouts: Arc<Rollouts>,
        dir: PathBuf,
        started: SystemTime,
        path: Option<PathBuf>,
        list: ListProcesses,
        cwds: Cwds,
    ) -> Self {
        Self {
            rollouts,
            dir,
            started,
            path,
            tail: None,
            conv: Conversation::default(),
            status: None,
            reset_for: None,
            list,
            cwds,
            polls: 0,
        }
    }

    /// Ends the chat when Codex left the folder; follows a newer rollout
    /// (`/new`) or the first one, which Codex writes with the first prompt.
    fn check(&mut self) -> Result<(), Error> {
        let procs = (self.list)()?;
        if started_in(&self.dir, &procs, self.cwds.as_ref())?.is_none() {
            return Err(Error::Gone("Codex exited".into()));
        }
        let newest = self.rollouts.find(&self.dir, self.started)?;
        if newest.is_some() && newest != self.path {
            self.path = newest;
            self.tail = None;
        }
        Ok(())
    }

    fn reset(&mut self) -> Result<Option<ChatEvent>, Error> {
        self.conv = Conversation::default();
        let Some(path) = self.path.clone() else {
            return Ok(self.mark_reset(Vec::new(), false));
        };
        let (tail, conv, cut) = JsonlTail::open_far_enough(
            &path,
            |lines| {
                let mut conv = Conversation::of(&path);
                for line in lines {
                    conv.apply(line);
                }
                conv
            },
            |conv| conv.log.has_message(),
        )?;
        self.tail = Some(tail);
        self.conv = conv;
        let all = self.conv.log.len();
        Ok(self.mark_reset(self.conv.log.recent(), cut || all > INITIAL_ENTRIES))
    }

    fn mark_reset(&mut self, entries: Vec<ChatEntry>, truncated: bool) -> Option<ChatEvent> {
        if self.reset_for.as_ref() == Some(&self.path) && entries.is_empty() {
            return None;
        }
        self.reset_for = Some(self.path.clone());
        Some(ChatEvent::Reset { entries, truncated })
    }
}

impl ChatSource for CodexSource {
    fn poll(&mut self) -> Result<Vec<ChatEvent>, Error> {
        if self.polls % CHECK_EVERY == 0 {
            self.check()?;
        }
        self.polls = self.polls.wrapping_add(1);
        let mut events = Vec::new();
        let replaced = match self.tail.as_mut() {
            None => true,
            Some(tail) => match tail.poll()? {
                Poll::Replaced => true,
                Poll::Lines(lines) => {
                    for line in &lines {
                        events.extend(self.conv.apply(line).into_iter().map(ChatEvent::Upsert));
                    }
                    false
                }
            },
        };
        if replaced {
            self.tail = None;
            events.extend(self.reset()?);
        }
        self.status = self.conv.turn.clone();
        Ok(events)
    }

    fn entries(&self) -> Vec<ChatEntry> {
        self.conv.log.recent()
    }

    fn status(&self) -> Option<Agent> {
        self.status.clone()
    }

    fn has_record(&self) -> bool {
        self.tail.is_some()
    }

    fn made_images(&self) -> Option<PathBuf> {
        self.conv.made.clone()
    }

    /// A question Codex asked and got no answer to yet. Its menu's keys are
    /// not checked, so it has no options: it is answered in the terminal.
    fn prompt(&self) -> Option<ChatPrompt> {
        let (entry, text) = self.conv.asking.as_ref()?;
        Some(ChatPrompt {
            entry: entry.clone(),
            kind: PromptKind::Question,
            question: Some(text.clone()),
            options: Vec::new(),
        })
    }
}

/// The normalized conversation so far. A call's output arrives in a later line
/// with the same `call_id`.
#[derive(Default)]
struct Conversation {
    log: EntryLog,
    /// By call_id.
    calls: HashMap<String, Call>,
    /// Codex's folder for the images this conversation generated.
    made: Option<PathBuf>,
    turn: Option<Agent>,
    /// The open `request_user_input` call: its entry id and the questions.
    asking: Option<(String, String)>,
}

struct Call {
    entry: String,
    /// The files its `view_image` calls open.
    opened: Vec<String>,
}

impl Conversation {
    fn of(rollout: &Path) -> Self {
        Self {
            made: made_images(rollout),
            ..Self::default()
        }
    }

    /// Applies one rollout line and returns the entries it added or changed.
    fn apply(&mut self, line: &[u8]) -> Vec<ChatEntry> {
        let Ok(v) = serde_json::from_slice::<Value>(line) else {
            return Vec::new();
        };
        if let Some(turn) = turn_event(&v) {
            if turn.state == AgentState::Idle {
                self.asking = None;
            }
            self.turn = Some(turn);
            return Vec::new();
        }
        if v.get("type").and_then(Value::as_str) != Some("response_item") {
            return Vec::new();
        }
        let p = &v["payload"];
        let changed = match p.get("type").and_then(Value::as_str) {
            Some("message") => self.message(p),
            Some("function_call" | "custom_tool_call") => self.call(p),
            Some("function_call_output" | "custom_tool_call_output") => self.output(p),
            // Reasoning and anything new stay out of the chat.
            _ => None,
        };
        changed.into_iter().collect()
    }

    fn message(&mut self, p: &Value) -> Option<ChatEntry> {
        let id = p.get("id")?.as_str()?;
        let kind = match p.get("role")?.as_str()? {
            "user" => ChatKind::User,
            "assistant" => ChatKind::Assistant,
            // Developer and system messages are Codex's own instructions.
            _ => return None,
        };
        let text = p
            .get("content")?
            .as_array()?
            .iter()
            .filter_map(|c| c.get("text").and_then(Value::as_str))
            .collect::<Vec<_>>()
            .join("\n\n");
        if text.is_empty() || (kind == ChatKind::User && injected(&text)) {
            return None;
        }
        Some(self.upsert(ChatEntry {
            id: format!("m:{id}"),
            kind,
            text: cap(&text, MAX_TEXT),
            tool: None,
        }))
    }

    fn call(&mut self, p: &Value) -> Option<ChatEntry> {
        let call_id = p.get("call_id")?.as_str()?;
        let name = p.get("name").and_then(Value::as_str).unwrap_or("tool");
        let input = p
            .get("arguments")
            .or_else(|| p.get("input"))
            .and_then(Value::as_str)
            .unwrap_or("");
        let id = format!("t:{call_id}");
        let call = Call {
            entry: id.clone(),
            opened: opened(name, input),
        };
        self.calls.insert(call_id.to_owned(), call);
        let args = serde_json::from_str::<Value>(input).unwrap_or(Value::Null);
        let asked = (name == ASK).then(|| question::text(&args)).flatten();
        let summary = match &asked {
            Some(_) => question::first(&args).unwrap_or_default(),
            None => summary(input),
        };
        if let Some(text) = asked {
            self.asking = Some((id.clone(), text));
        }
        Some(self.upsert(ChatEntry {
            id,
            kind: ChatKind::Tool,
            text: String::new(),
            tool: Some(ChatTool {
                name: name.to_owned(),
                summary,
                result: None,
                error: false,
                images: Vec::new(),
            }),
        }))
    }

    fn output(&mut self, p: &Value) -> Option<ChatEntry> {
        let call_id = p.get("call_id")?.as_str()?;
        // An output whose call was before the initial cut has nothing to attach to.
        let call = self.calls.get(call_id)?;
        let entry_id = &call.entry;
        if self.asking.as_ref().is_some_and(|(id, _)| id == entry_id) {
            self.asking = None;
        }
        let mut entry = self.log.get(entry_id)?.clone();
        let text = output_text(p.get("output"));
        let tool = entry.tool.as_mut()?;
        let shown = images::count(p.get("output"), "input_image");
        let made = match &self.made {
            Some(dir) if shown > 0 => made_in(&text, dir),
            _ => Vec::new(),
        };
        tool.images = images::list(shown, made, &call.opened);
        tool.result = Some(cap(&text, MAX_RESULT));
        Some(self.upsert(entry))
    }

    fn upsert(&mut self, entry: ChatEntry) -> ChatEntry {
        let (entry, trimmed) = self.log.upsert(entry);
        if trimmed {
            let log = &self.log;
            self.calls.retain(|_, call| log.contains(&call.entry));
        }
        entry
    }
}

/// Context Codex adds as user messages: AGENTS.md, and whole tagged blocks such
/// as `<environment_context>…</environment_context>`.
fn injected(text: &str) -> bool {
    let t = text.trim();
    if t.starts_with("# AGENTS.md") {
        return true;
    }
    let Some(tag) = t
        .strip_prefix('<')
        .and_then(|r| r.split_once('>'))
        .map(|(tag, _)| tag)
    else {
        return false;
    };
    !tag.is_empty()
        && tag.bytes().all(|b| b.is_ascii_lowercase() || b == b'_')
        && t.ends_with(&format!("</{tag}>"))
}

/// One line about a call: its command, or the first line of its input.
fn summary(input: &str) -> String {
    let line = match serde_json::from_str::<Value>(input) {
        Ok(Value::Object(args)) => match args.get("command").or_else(|| args.get("cmd")) {
            // `["bash", "-lc", "<script>"]`: the script is what was run.
            Some(Value::Array(parts)) => parts
                .last()
                .and_then(Value::as_str)
                .unwrap_or("")
                .to_owned(),
            Some(Value::String(s)) => s.clone(),
            _ => args
                .values()
                .find_map(Value::as_str)
                .unwrap_or("")
                .to_owned(),
        },
        _ => input.to_owned(),
    };
    let first = line
        .lines()
        .map(str::trim)
        .find(|l| !l.is_empty())
        .unwrap_or("");
    cap(first, MAX_SUMMARY)
}

/// `<CODEX_HOME>/generated_images/<conversation id>`; the id ends the
/// rollout's name.
fn made_images(rollout: &Path) -> Option<PathBuf> {
    const ID_LEN: usize = 36;
    let stem = rollout.file_stem()?.to_str()?;
    let id = stem.get(stem.len().checked_sub(ID_LEN)?..)?;
    let is_id = id.bytes().all(|b| b.is_ascii_hexdigit() || b == b'-');
    let home = rollout
        .ancestors()
        .find(|p| p.file_name().is_some_and(|n| n == "sessions"))?
        .parent()?;
    is_id.then(|| home.join(MADE).join(id))
}

/// The images under `dir` that an output says Codex saved, each once.
fn made_in(text: &str, dir: &Path) -> Vec<String> {
    let Some(id) = dir.file_name().and_then(|n| n.to_str()) else {
        return Vec::new();
    };
    let mut found = Vec::new();
    // By its end: Codex may spell its home another way, through a symlink.
    for rest in text.split(&format!("{MADE}/{id}/")).skip(1) {
        let in_name = |c: char| c.is_ascii_alphanumeric() || "-_.".contains(c);
        let name = rest.split(|c| !in_name(c)).next().unwrap_or("");
        let path = dir.join(name.trim_end_matches('.')).display().to_string();
        if crate::docs::images::is_image(&path) && !found.contains(&path) {
            found.push(path);
        }
    }
    found
}

/// The files that `view_image` calls name. `exec`'s input is a script, so only
/// a path written as a plain string is known.
fn opened(name: &str, input: &str) -> Vec<String> {
    if name == VIEW {
        let args = serde_json::from_str::<Value>(input).unwrap_or(Value::Null);
        return args["path"]
            .as_str()
            .map(str::to_owned)
            .into_iter()
            .collect();
    }
    input
        .split(VIEW)
        .skip(1)
        .filter_map(|rest| {
            let rest = after(after(rest, "(")?, "{")?;
            let rest = after(rest.trim_start().trim_start_matches(['"', '\'']), "path")?;
            let rest = after(rest.trim_start_matches(['"', '\'']), ":")?.trim_start();
            let quote = rest.chars().next().filter(|c| "\"'`".contains(*c))?;
            let path = rest[1..].split(quote).next()?;
            (!path.contains(['\\', '$', '\n'])).then(|| path.to_owned())
        })
        .collect()
}

fn after<'a>(text: &'a str, token: &str) -> Option<&'a str> {
    text.trim_start().strip_prefix(token)
}

/// An output is a string or a list of text items; `images` counts the rest.
fn output_text(output: Option<&Value>) -> String {
    match output {
        Some(Value::String(s)) => s.clone(),
        Some(Value::Array(items)) => items
            .iter()
            .filter_map(|i| i.get("text").and_then(Value::as_str))
            .collect::<Vec<_>>()
            .join("\n"),
        _ => String::new(),
    }
}

#[cfg(test)]
mod tests;
