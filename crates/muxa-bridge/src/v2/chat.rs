//! Chat on protocol v2 (plan F4): the conversation of the agent working in a
//! Task's folder, from the agent's own records through the adapters of
//! `agents/` (`docs/agents.md`). The server polls each open chat; the
//! approval card's keys become terminal input here, and only keys an adapter
//! checked against the agent's menu are offered (ADR 0009). Conversation text
//! never reaches the log.

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};

use muxa_protocol::v2::{ChatOption, ChatPrompt, ChatUpdate, ReaderContent};
use muxa_protocol::{ChatEntry, ChatKind};
use muxa_server::TaskError;

use super::chat_images;
use crate::agents::{ChatEvent, ChatSource, Error, Registry};

/// One open chat. The source is out of the map while a poll runs.
struct Slot {
    source: Option<Box<dyn ChatSource>>,
    /// The prompt last sent, so an unchanged one is not sent again.
    prompt: Option<ChatPrompt>,
    /// The client shows the notice of an empty conversation.
    empty: bool,
    /// The Task's folder.
    dir: PathBuf,
    /// Where the agent keeps the images it generated in this conversation.
    made: Option<PathBuf>,
}

/// The id of the notice that stands in for an empty conversation.
const EMPTY_ID: &str = "muxa:empty";
/// The record exists and holds no message.
const NO_MESSAGES: &str = "No messages yet.";
/// No record, or none of it readable: a new conversation, or one not found.
const NO_RECORD: &str = "No messages found. If you already talked with this agent, \
     muxa did not find its record of the conversation. The terminal shows it.";

pub struct Chats {
    registry: Arc<Registry>,
    open: Mutex<HashMap<u64, Slot>>,
    next: AtomicU64,
}

impl Chats {
    pub fn new(registry: Arc<Registry>) -> Self {
        Chats {
            registry,
            open: Mutex::new(HashMap::new()),
            next: AtomicU64::new(1),
        }
    }

    /// Reads the adapters' folders again after a settings change (ADR 0103).
    pub async fn reload_agents(&self) {
        let registry = Arc::clone(&self.registry);
        if let Err(e) = tokio::task::spawn_blocking(move || registry.reload()).await {
            tracing::warn!(error = %e, "agent folders not read again");
        }
    }

    pub async fn open(&self, dir: &Path) -> Result<(u64, ChatUpdate), TaskError> {
        let folder = dir.to_path_buf();
        let (registry, dir) = (Arc::clone(&self.registry), folder.clone());
        let (source, update, empty) = tokio::task::spawn_blocking(move || {
            let (agent, mut source) =
                registry.open_folder(&dir).map_err(failed)?.ok_or_else(|| {
                    TaskError::Invalid(
                        "no Claude Code or Codex runs in this Task's folder, so it has no Chat"
                            .into(),
                    )
                })?;
            let events = source.poll().map_err(failed)?;
            let mut update = update_of(events, source.as_ref());
            if !update.reset {
                update = ChatUpdate {
                    reset: true,
                    entries: source.entries(),
                    ..update
                };
            }
            let empty = say_empty(&mut update, source.as_ref(), false);
            tracing::info!(
                dir = %dir.display(), agent, record = source.has_record(), "v2 chat opened"
            );
            Ok::<_, TaskError>((source, update, empty))
        })
        .await
        .map_err(|e| TaskError::Failed(format!("the chat stopped: {e}")))??;
        let handle = self.next.fetch_add(1, Ordering::Relaxed);
        let slot = Slot {
            dir: folder,
            made: source.made_images(),
            source: Some(source),
            prompt: update.prompt.clone(),
            empty,
        };
        self.lock().insert(handle, slot);
        Ok((handle, update))
    }

    /// What changed; None when nothing did. An error ends the chat.
    pub async fn poll(&self, handle: u64) -> Result<Option<ChatUpdate>, TaskError> {
        let (mut source, was_empty) = {
            let mut open = self.lock();
            let slot = open
                .get_mut(&handle)
                .ok_or_else(|| TaskError::Invalid(format!("no chat {handle}")))?;
            match slot.source.take() {
                Some(s) => (s, slot.empty),
                // A poll still runs.
                None => return Ok(None),
            }
        };
        let (source, polled) = tokio::task::spawn_blocking(move || {
            let polled = source.poll();
            let update = polled.map(|events| {
                let mut update = update_of(events, source.as_ref());
                let empty = say_empty(&mut update, source.as_ref(), was_empty);
                (update, empty)
            });
            (source, update)
        })
        .await
        .map_err(|e| TaskError::Failed(format!("the chat stopped: {e}")))?;
        let mut open = self.lock();
        let Some(slot) = open.get_mut(&handle) else {
            return Ok(None);
        };
        slot.made = source.made_images();
        slot.source = Some(source);
        match polled {
            Ok((update, now_empty)) => {
                slot.empty = now_empty;
                let prompt_changed = update.prompt != slot.prompt;
                slot.prompt = update.prompt.clone();
                let nothing = !update.reset && update.entries.is_empty();
                Ok((!nothing || prompt_changed).then_some(update))
            }
            Err(Error::Gone(why)) => Err(TaskError::Failed(why)),
            Err(e) => {
                tracing::warn!(error = %e, "a v2 chat cannot be read now");
                Ok(None)
            }
        }
    }

    /// An image that the conversation names (ADR 0151).
    pub async fn image(&self, handle: u64, path: &str) -> Result<ReaderContent, TaskError> {
        let (dir, made) = {
            let open = self.lock();
            let slot = open
                .get(&handle)
                .ok_or_else(|| TaskError::Invalid(format!("no chat {handle}")))?;
            (slot.dir.clone(), slot.made.clone())
        };
        chat_images::read(dir, made, path.to_owned()).await
    }

    pub fn close(&self, handle: u64) {
        self.lock().remove(&handle);
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, HashMap<u64, Slot>> {
        self.open
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }
}

fn failed(e: Error) -> TaskError {
    match e {
        Error::Gone(why) => TaskError::Invalid(why),
        e => TaskError::Failed(e.to_string()),
    }
}

/// The events as one update: a reset replaces what came before it.
fn update_of(events: Vec<ChatEvent>, source: &dyn ChatSource) -> ChatUpdate {
    let mut update = ChatUpdate {
        prompt: source.prompt().and_then(prompt),
        ..ChatUpdate::default()
    };
    for event in events {
        match event {
            ChatEvent::Reset { entries, truncated } => {
                update.reset = true;
                update.truncated = truncated;
                update.entries = entries;
            }
            // In place: a later change to an entry must not move it below
            // entries the agent wrote after it.
            ChatEvent::Upsert(entry) => {
                match update.entries.iter_mut().find(|e| e.id == entry.id) {
                    Some(e) => *e = entry,
                    None => update.entries.push(entry),
                }
            }
        }
    }
    update
}

/// Puts a notice in a reset without entries, and takes it away with the first
/// entry. Returns whether the client shows the notice after `update`.
fn say_empty(update: &mut ChatUpdate, source: &dyn ChatSource, was_empty: bool) -> bool {
    if update.reset && update.entries.is_empty() {
        let text = if source.has_record() && !update.truncated {
            NO_MESSAGES
        } else {
            NO_RECORD
        };
        update.entries.push(ChatEntry {
            id: EMPTY_ID.to_owned(),
            kind: ChatKind::Notice,
            text: text.to_owned(),
            tool: None,
        });
        return true;
    }
    if was_empty && !update.entries.is_empty() {
        // Entries are only added or replaced, so a reset removes the notice.
        update.reset = true;
    }
    was_empty && !update.reset
}

/// The prompt with each option's keys as terminal input. A key this does
/// not know drops the whole prompt: muxa never guesses a menu's keys.
fn prompt(p: muxa_protocol::ChatPrompt) -> Option<ChatPrompt> {
    let options = p
        .options
        .into_iter()
        .map(|o| {
            let input: Option<String> = o.keys.iter().map(|k| key_input(k)).collect();
            Some(ChatOption {
                label: o.label,
                input: input?,
                cancel: o.cancel,
            })
        })
        .collect::<Option<Vec<_>>>()?;
    Some(ChatPrompt {
        entry: p.entry,
        kind: p.kind,
        question: p.question,
        options,
    })
}

/// The bytes of a tmux key name the adapters use.
fn key_input(key: &str) -> Option<&'static str> {
    const DIGITS: [&str; 10] = ["0", "1", "2", "3", "4", "5", "6", "7", "8", "9"];
    match key {
        "Escape" => Some("\x1b"),
        "Enter" => Some("\r"),
        k => DIGITS.iter().find(|d| **d == k).copied(),
    }
}

#[cfg(test)]
#[path = "chat_tests.rs"]
mod tests;
