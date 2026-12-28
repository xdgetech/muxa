//! A Task's agent asks for review by writing `.muxa/review.json` (ADR 0120).
//! When its turn ends, the host turns the file into the Task's one open
//! Review item and takes it away, so each file asks once. Its content reaches
//! the Inbox only, never the log.

use std::collections::BTreeMap;
use std::path::{Component, Path, PathBuf};
use std::sync::Arc;

use muxa_backend::{Change, ChangeStream, Labels, SessionBackend, TerminalId, TerminalInfo};
use muxa_inbox::{Extra, Inbox, InboxError, NewItem};
use muxa_protocol::v2::{ItemKind, ItemLink};
use muxa_server::tasks::{BOT, BRANCH, DIR, KIND, ROLE, WORKSPACE};
use muxa_server::threads::Threads;
use serde::Deserialize;
use serde_json::Value;

use super::output_copies::OutputCopies;
use super::{bot_run, task_loop};

const FILE: &str = ".muxa/review.json";
/// Where a file muxa cannot read goes, so the agent can still fix it.
const UNREAD: &str = ".muxa/review-unread.json";
const MAX_BYTES: u64 = 64 << 10;
/// Bytes of an Inbox note.
pub(super) const MAX_NOTE: usize = 4096;
/// Files, and links, of one review.
const MAX_LISTED: usize = 10;
const MAX_PATH: usize = 200;

/// What `.muxa/TASK.md` tells the agent.
pub const INSTRUCTIONS: &str = r#"## When the work is ready for review

Write `.muxa/review.json`, then end your turn. The user reads it in their Inbox and approves the Task or asks for changes:

```json
{"summary": "What you did, how you checked it, and what the user should decide. Markdown.",
 "files": ["docs/plan.md"],
 "links": [{"url": "https://example.com/pull/12", "title": "PR 12"}]}
```

- `files` and `links` are optional, at most 10 each. `files` are the ones to look at first, relative to the working place. A link is `http` or `https`.
- muxa removes the file when it has read it. Write a new one after each round of changes.
- If muxa cannot read the file, it renames it to `.muxa/review-unread.json`. Fix the JSON and write `.muxa/review.json` again.
- Do not write it while work is left, or when you only have a question.

"#;

#[derive(Debug, Deserialize)]
struct Raw {
    summary: String,
    #[serde(default)]
    files: Value,
    #[serde(default)]
    links: Value,
}

/// What the agent says about its work.
#[derive(Debug, PartialEq, Eq)]
pub(super) struct Asked {
    pub note: String,
    pub links: Vec<ItemLink>,
    pub files: Vec<String>,
    /// The review named links, or may have, but muxa can use none.
    lost_links: bool,
    /// As `lost_links`, for the files.
    lost_files: bool,
    /// The file as a whole could not be read.
    unread: bool,
}

impl Asked {
    /// Copies the files the review names. A list that was lost says nothing
    /// about the Task's outputs, so the last review's list and copies stay.
    pub(super) async fn settle(
        &mut self,
        threads: &Threads,
        copies: &OutputCopies,
        terminal: &str,
    ) {
        if !self.lost_files {
            copies.replace(threads, terminal, &self.files).await;
        }
        if !self.lost_files && !self.lost_links {
            return;
        }
        let Some(last) = threads.last_outputs(terminal) else {
            return;
        };
        let mut kept = Vec::new();
        if self.lost_files && !last.files.is_empty() {
            self.files = last.files;
            kept.push("files");
        }
        if self.lost_links && !last.links.is_empty() {
            self.links = last.links;
            kept.push("links");
        }
        if !kept.is_empty() {
            let line = format!("The {} are from the last review.", kept.join(" and "));
            self.note = with_line(&self.note, &line);
        }
    }
}

/// Follows the Task agents until the subscription ends.
/// Reviews of a plan's steps go to its Workspace Bot (ADR 0125).
pub async fn watch<B: SessionBackend>(
    inbox: &Arc<Inbox>,
    threads: &Arc<Threads>,
    copies: &OutputCopies,
    backend: &B,
) -> Result<(), String> {
    let filter = Labels::from([
        (KIND.to_owned(), "task".to_owned()),
        (ROLE.to_owned(), "agent".to_owned()),
    ]);
    let (now, mut changes) = backend
        .subscribe(&filter)
        .await
        .map_err(|e| e.to_string())?;
    let mut known = BTreeMap::new();
    // Turns that ended while nobody watched.
    follow(inbox, threads, copies, &mut known, now).await;
    while let Some(change) = changes.next().await {
        match change.map_err(|e| e.to_string())? {
            Change::Created(t) => {
                known.insert(t.id.clone(), t);
            }
            Change::Status { id, status } => {
                let Some(t) = known.get_mut(&id) else {
                    continue;
                };
                t.status = status;
                turn_ended(inbox, threads, copies, t).await;
            }
            Change::Removed { id } => {
                known.remove(&id);
            }
            Change::Resync(all) => {
                known.clear();
                follow(inbox, threads, copies, &mut known, all).await;
            }
            _ => {}
        }
    }
    Ok(())
}

async fn follow(
    inbox: &Arc<Inbox>,
    threads: &Arc<Threads>,
    copies: &OutputCopies,
    known: &mut BTreeMap<TerminalId, TerminalInfo>,
    all: Vec<TerminalInfo>,
) {
    for t in all {
        turn_ended(inbox, threads, copies, &t).await;
        known.insert(t.id.clone(), t);
    }
}

/// Reads the file of an agent that reports the end of its turn. A talk with
/// a Bot has its own output file (ADR 0083).
async fn turn_ended(
    inbox: &Arc<Inbox>,
    threads: &Arc<Threads>,
    copies: &OutputCopies,
    t: &TerminalInfo,
) {
    let ended = t
        .status
        .as_ref()
        .is_some_and(|s| matches!(s.state.as_str(), "done" | "idle"));
    if !ended || t.labels.contains_key(BOT) {
        return;
    }
    let Some(dir) = t.labels.get(DIR).map(PathBuf::from) else {
        return;
    };
    let from = dir.clone();
    let mut asked = match tokio::task::spawn_blocking(move || ready(&from)).await {
        Ok(Some(asked)) => asked,
        Ok(None) => return,
        Err(e) => return tracing::warn!(error = %e, "a review file was not read"),
    };
    // Before the item: Approve may remove the worktree with the files.
    asked.settle(threads, copies, t.id.as_str()).await;
    let (inbox, threads, t) = (Arc::clone(inbox), Arc::clone(threads), t.clone());
    let put = move || handle(&inbox, &threads, &t, &dir, asked);
    if let Err(e) = tokio::task::spawn_blocking(put).await {
        tracing::warn!(error = %e, "a review file was not handled");
    }
}

/// Blocking. While a Task Loop works, its check decides when the Task is
/// ready; the loop takes the file when the check passes.
fn ready(dir: &Path) -> Option<Asked> {
    (!task_loop::is_active(dir)).then(|| read(dir)).flatten()
}

/// Blocking.
fn handle(inbox: &Inbox, threads: &Threads, t: &TerminalInfo, dir: &Path, asked: Asked) {
    let unread = asked.unread;
    if let Err(e) = put(inbox, threads, t, asked) {
        tracing::warn!(terminal = %t.id, error = %e, "a review did not reach the Inbox");
        return;
    }
    tracing::info!(terminal = %t.id, unread, "the agent asked for review");
    put_away(dir, unread);
}

fn put(inbox: &Inbox, threads: &Threads, t: &TerminalInfo, asked: Asked) -> Result<(), InboxError> {
    let name = t
        .labels
        .get(BRANCH)
        .or(t.name.as_ref())
        .map_or("a Task", String::as_str);
    let new = NewItem {
        kind: ItemKind::Review,
        title: format!("Review {name}"),
        note: Some(asked.note),
        workspace: t.labels.get(WORKSPACE).cloned(),
        due: None,
        source: "task".into(),
        key: Some(format!("review:{}", t.id)),
        once: false,
        terminal: Some(t.id.as_str().to_owned()),
        routine: None,
        place: None,
        extra: Extra {
            links: asked.links,
            files: asked.files,
            ..Extra::default()
        },
    };
    if threads.took(&new) {
        return Ok(());
    }
    inbox.change(|b, now| b.put(new, now).map(drop))
}

/// Blocking. The review the agent wrote in `dir`, for a caller that makes
/// the item itself; the file is put away.
pub(super) fn take(dir: &Path) -> Option<Asked> {
    let asked = read(dir)?;
    put_away(dir, asked.unread);
    Some(asked)
}

/// Blocking. None when the agent wrote no file. A file muxa cannot use still
/// asks for review.
fn read(dir: &Path) -> Option<Asked> {
    let path = dir.join(FILE);
    std::fs::symlink_metadata(&path).ok()?;
    let asked = bot_run::read_output(&path, MAX_BYTES).and_then(|bytes| parse(&bytes));
    Some(asked.unwrap_or_else(|why| unreadable(&why)))
}

/// Removes the file, or keeps one muxa could not read under another name, so
/// it does not ask again. A symlink is moved itself, not what it points at.
fn put_away(dir: &Path, unread: bool) {
    let path = dir.join(FILE);
    let done = if unread {
        std::fs::rename(&path, dir.join(UNREAD))
    } else {
        std::fs::remove_file(&path)
    };
    if let Err(e) = done {
        tracing::warn!(path = %path.display(), error = %e, "a review file stays");
    }
}

/// The agent said it is ready, so the user still gets the item.
fn unreadable(why: &str) -> Asked {
    let note = format!(
        "The agent asks for review, but muxa could not read its summary. The agent's file is \
         now `{UNREAD}` in the Task's folder. Request changes: ask the agent to fix that file \
         and write it to `{FILE}` again.\n\nDetails: {why}"
    );
    Asked {
        note: cut(&note, MAX_NOTE),
        links: Vec::new(),
        files: Vec::new(),
        lost_links: true,
        lost_files: true,
        unread: true,
    }
}

/// Pure. Only a file without a summary is an error: an entry muxa cannot use
/// is left out, and the note says so.
fn parse(bytes: &[u8]) -> Result<Asked, String> {
    let raw: Raw =
        serde_json::from_slice(bytes).map_err(|e| format!("review.json is not valid: {e}"))?;
    let summary = raw.summary.trim();
    if summary.is_empty() {
        return Err("review.json has an empty summary".into());
    }
    let (files, files_out) = usable(raw.files, file);
    let (links, links_out) = usable(raw.links, link);
    let note = match left_out(files_out, links_out) {
        Some(line) => with_line(summary, &line),
        None => cut(summary, MAX_NOTE),
    };
    Ok(Asked {
        note,
        lost_links: links.is_empty() && links_out > 0,
        lost_files: files.is_empty() && files_out > 0,
        links,
        files,
        unread: false,
    })
}

/// The first entries that pass `check`, and how many are left out. One entry
/// without its list counts as a list of one.
fn usable<T>(named: Value, check: impl Fn(Value) -> Option<T>) -> (Vec<T>, usize) {
    let named = match named {
        Value::Null => Vec::new(),
        Value::Array(all) => all,
        one => vec![one],
    };
    let total = named.len();
    let usable: Vec<T> = named
        .into_iter()
        .filter_map(check)
        .take(MAX_LISTED)
        .collect();
    let out = total - usable.len();
    (usable, out)
}

fn file(named: Value) -> Option<String> {
    match named {
        Value::String(path) if is_inside(&path) => Some(path),
        _ => None,
    }
}

/// `{"url", "title"}`, or the URL alone.
fn link(named: Value) -> Option<ItemLink> {
    let link = match named {
        Value::String(url) => ItemLink { url, title: None },
        other => serde_json::from_value(other).ok()?,
    };
    muxa_inbox::check_links(std::slice::from_ref(&link))
        .is_ok()
        .then_some(link)
}

fn left_out(files: usize, links: usize) -> Option<String> {
    let count = |n: usize, what: &str| match n {
        0 => None,
        1 => Some(format!("1 {what}")),
        n => Some(format!("{n} {what}s")),
    };
    let parts: Vec<String> = [count(files, "file"), count(links, "link")]
        .into_iter()
        .flatten()
        .collect();
    (!parts.is_empty()).then(|| {
        format!(
            "muxa left out {} of this review. It takes at most {MAX_LISTED} of each, only files \
             inside the Task's folder, and only `http` or `https` links.",
            parts.join(" and ")
        )
    })
}

/// `note` with `line` as its last paragraph. A long note is cut, not the line.
fn with_line(note: &str, line: &str) -> String {
    let room = MAX_NOTE.saturating_sub(line.len() + 2);
    format!("{}\n\n{line}", cut(note, room))
}

/// A relative path with no way out.
fn is_inside(path: &str) -> bool {
    !path.is_empty()
        && path.len() <= MAX_PATH
        && !path.chars().any(char::is_control)
        && Path::new(path)
            .components()
            .all(|c| matches!(c, Component::Normal(_) | Component::CurDir))
}

/// At most `max` bytes, with `…` when something was cut.
fn cut(text: &str, max: usize) -> String {
    const MARK: &str = "…";
    if text.len() <= max {
        return text.to_owned();
    }
    let end = (0..=max.saturating_sub(MARK.len()))
        .rev()
        .find(|i| text.is_char_boundary(*i))
        .unwrap_or(0);
    format!("{}{MARK}", &text[..end])
}

#[cfg(test)]
#[path = "review_file_tests.rs"]
mod tests;
