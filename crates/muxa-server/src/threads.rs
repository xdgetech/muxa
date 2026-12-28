//! Threads (ADR 0123): the user's pieces of work, each with its Tasks and a
//! log of what the user and the work said. A Task is named by its agent's
//! terminal id, which moves on a restart. The host gives the place to save;
//! the text never reaches a log.

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{SystemTime, UNIX_EPOCH};

use muxa_backend::{SessionBackend, TerminalInfo};
use muxa_inbox::Inbox;
use muxa_protocol::v2::{
    ItemKind, ItemLink, TaskOutputs, Thread, ThreadEntry, ThreadRecord, ThreadTask, WorkStats,
};
use tokio::sync::watch;

use crate::plans;
use crate::task_items::is_agent;
use crate::tasks::{BOT, BRANCH, DIR, Host, TITLE, WORKSPACE};

/// Log entries a Thread keeps; the oldest go first.
const MAX_LOG: usize = 200;
/// One entry's text, in bytes.
const MAX_TEXT: usize = 8 * 1024;
/// Done Threads the host keeps.
const MAX_DONE: usize = 200;
/// All log text together; past it, the oldest done Threads go.
const MAX_TOTAL: usize = 16 << 20;

type Save = Box<dyn Fn(&[ThreadRecord]) -> Result<(), String> + Send + Sync>;
/// Gets the Thread, and the Task's old and new terminal.
type Moved = Box<dyn Fn(&str, &str, &str) + Send + Sync>;

/// A Task whose review named files, and where they come from (ADR 0132).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OutputPlace {
    pub thread: String,
    pub terminal: String,
    /// The Task's working place, which may be gone.
    pub dir: PathBuf,
    pub branch: Option<String>,
}

/// What starts a Task in a Thread.
pub struct Started<'a> {
    pub terminal: &'a TerminalInfo,
    /// An open or done Thread; none makes a new one.
    pub thread: Option<&'a str>,
    pub title: &'a str,
    pub goal: Option<&'a str>,
    /// The Workspace Bot starts it (ADR 0124).
    pub by_bot: bool,
    /// The step of the Thread's plan it does (ADR 0125).
    pub step: Option<&'a str>,
    /// The Project of a new Thread (ADR 0126).
    pub project: Option<&'a str>,
    /// The agent of a new Thread's Tasks (ADR 0137).
    pub agent: Option<&'a str>,
    /// `None`: a Task from before, which the stats leave out (ADR 0127).
    pub opened: Option<bool>,
}

/// The Threads in memory, oldest first. Memory changes only after `save`
/// accepted the new list.
pub struct Threads {
    list: Mutex<Vec<ThreadRecord>>,
    changes: watch::Sender<u64>,
    save: Save,
    moved: Moved,
    /// One per Thread whose Tasks started or closed.
    holds: Mutex<HashMap<String, Arc<tokio::sync::Mutex<()>>>>,
}

impl Threads {
    pub fn new(list: Vec<ThreadRecord>, save: Save) -> Self {
        Threads {
            list: Mutex::new(list),
            changes: watch::Sender::new(0),
            save,
            moved: Box::new(|_, _, _| ()),
            holds: Mutex::default(),
        }
    }

    /// `moved` runs after a Task's agent runs again as another terminal, for
    /// what the host keeps by terminal.
    pub fn with_moved(self, moved: Moved) -> Self {
        Threads { moved, ..self }
    }

    pub fn memory() -> Self {
        Self::new(Vec::new(), Box::new(|_| Ok(())))
    }

    /// Every Thread without its log, the newest first.
    pub fn list(&self) -> Vec<Thread> {
        self.lock().iter().rev().map(|r| r.thread.clone()).collect()
    }

    pub fn get(&self, id: &str) -> Option<ThreadRecord> {
        self.lock().iter().find(|r| r.thread.id == id).cloned()
    }

    pub fn changes(&self) -> watch::Receiver<u64> {
        self.changes.subscribe()
    }

    /// Puts a started Task into its Thread. A Task that is already in one
    /// stays there.
    pub fn started(&self, s: &Started<'_>) -> Result<(), String> {
        let terminal = s.terminal.id.as_str();
        let task = ThreadTask {
            terminal: terminal.to_owned(),
            title: s.title.to_owned(),
            dir: s.terminal.labels.get(DIR).cloned(),
            branch: s.terminal.labels.get(BRANCH).cloned(),
            closed: false,
            by_bot: s.by_bot,
            opened: s.opened,
        };
        self.change(|list, now| {
            if let Some((r, t)) = find_task(list, terminal) {
                // A Task from before the host kept its branch.
                let known = &mut list[r].thread.tasks[t].branch;
                return known.is_none() && task.branch.is_some() && {
                    *known = task.branch;
                    true
                };
            }
            let at = s
                .thread
                .and_then(|id| list.iter().position(|r| r.thread.id == id));
            let at = at.unwrap_or_else(|| {
                let id = next_id(list);
                list.push(ThreadRecord {
                    thread: Thread {
                        id,
                        workspace: s.terminal.labels.get(WORKSPACE).cloned(),
                        project: s.project.map(str::to_owned),
                        agent: s.agent.map(str::to_owned),
                        title: s.title.to_owned(),
                        created: now,
                        done: false,
                        tasks: Vec::new(),
                        plan: None,
                    },
                    log: Vec::new(),
                    outputs: Vec::new(),
                });
                list.len() - 1
            });
            let r = &mut list[at];
            r.thread.done = false;
            r.thread.tasks.push(task);
            if let Some(step) = s.step {
                plans::step_started(&mut r.thread, step, terminal);
            }
            push(r, now, "task", s.goal.or(Some(s.title)), Some(terminal));
            true
        })
    }

    /// The Task's agent runs again as `new`.
    pub fn retarget(&self, old: &str, new: &str) -> Result<(), String> {
        let mut thread = None;
        self.change(|list, _| {
            let Some((r, t)) = find_task(list, old) else {
                return false;
            };
            thread = Some(list[r].thread.id.clone());
            // The new agent may already have made its own entry here.
            if list[r].thread.tasks.iter().any(|t| t.terminal == new) {
                list[r].thread.tasks.remove(t);
            } else {
                list[r].thread.tasks[t].terminal = new.to_owned();
            }
            plans::step_moved(&mut list[r].thread, old, new);
            for e in &mut list[r].log {
                if e.terminal.as_deref() == Some(old) {
                    e.terminal = Some(new.to_owned());
                }
            }
            for o in &mut list[r].outputs {
                if o.terminal == old {
                    o.terminal = new.to_owned();
                }
            }
            true
        })?;
        if let Some(thread) = thread {
            (self.moved)(&thread, old, new);
        }
        Ok(())
    }

    /// The user opened the Task of `terminal` in Focus.
    pub fn opened(&self, terminal: &str) -> Result<(), String> {
        self.change(|list, _| {
            let Some((r, t)) = find_task(list, terminal) else {
                return false;
            };
            let opened = &mut list[r].thread.tasks[t].opened;
            opened.is_some_and(|o| !o) && opened.replace(true).is_some()
        })
    }

    /// ADR 0127.
    pub fn stats(&self, days: u32) -> WorkStats {
        crate::stats::count(&self.lock(), days, now())
    }

    /// Adds what was said to the Thread itself.
    pub fn note(&self, id: &str, kind: &str, text: &str) -> Result<(), String> {
        self.change(|list, now| {
            let Some(r) = list.iter_mut().find(|r| r.thread.id == id) else {
                return false;
            };
            push(r, now, kind, Some(text), None);
            true
        })
    }

    /// The Thread of the Task of `terminal`.
    pub fn of(&self, terminal: &str) -> Option<String> {
        let list = self.lock();
        find_task(&list, terminal).map(|(r, _)| list[r].thread.id.clone())
    }

    /// Adds what was said about the Task of `terminal`. The same review text
    /// twice in a row is one entry.
    pub fn said(&self, terminal: &str, kind: &str, text: Option<&str>) -> Result<(), String> {
        self.change(|list, now| {
            let Some((r, _)) = find_task(list, terminal) else {
                return false;
            };
            let last = list[r]
                .log
                .iter()
                .rev()
                .find(|e| e.terminal.as_deref() == Some(terminal));
            let text = text.map(cut);
            if kind == "review" && last.is_some_and(|e| e.kind == kind && e.text == text) {
                return false;
            }
            push(&mut list[r], now, kind, text.as_deref(), Some(terminal));
            true
        })
    }

    /// What a review of the Task of `terminal` names to look at. It replaces
    /// what the Task's last one named (ADR 0132).
    pub fn reviewed(
        &self,
        terminal: &str,
        files: &[String],
        links: &[ItemLink],
    ) -> Result<(), String> {
        self.change(|list, now| {
            let Some((r, _)) = find_task(list, terminal) else {
                return false;
            };
            let outputs = &mut list[r].outputs;
            let old = outputs.iter().position(|o| o.terminal == terminal);
            if old.is_some_and(|i| outputs[i].files == files && outputs[i].links == links) {
                return false;
            }
            let old = old.map(|i| outputs.remove(i));
            if files.is_empty() && links.is_empty() {
                return old.is_some();
            }
            outputs.push(TaskOutputs {
                terminal: terminal.to_owned(),
                at: now,
                files: files.to_vec(),
                links: links.to_vec(),
            });
            true
        })
    }

    /// What the last review of the Task of `terminal` named.
    pub fn last_outputs(&self, terminal: &str) -> Option<TaskOutputs> {
        let list = self.lock();
        let (r, _) = find_task(&list, terminal)?;
        let mut outputs = list[r].outputs.iter();
        outputs.find(|o| o.terminal == terminal).cloned()
    }

    /// Where a file of the Thread's outputs is. None for a path no review named.
    pub fn output(&self, id: &str, terminal: &str, path: &str) -> Option<OutputPlace> {
        let record = self.get(id)?;
        let outputs = record.outputs.iter().find(|o| o.terminal == terminal)?;
        let named = outputs.files.iter().any(|f| f == path);
        named.then(|| place_in(&record, terminal)).flatten()
    }

    /// The place of the Task of `terminal`; None without a Thread.
    pub fn output_place(&self, terminal: &str) -> Option<OutputPlace> {
        let list = self.lock();
        let (r, _) = find_task(&list, terminal)?;
        place_in(&list[r], terminal)
    }

    /// The files each Task's last review named, for every Thread.
    pub fn output_files(&self) -> Vec<(OutputPlace, TaskOutputs)> {
        let list = self.lock();
        let all = list
            .iter()
            .flat_map(|r| r.outputs.iter().map(move |o| (r, o)));
        all.filter(|(_, o)| !o.files.is_empty())
            .filter_map(|(r, o)| Some((place_in(r, &o.terminal)?, o.clone())))
            .collect()
    }

    /// The Task is approved or closed. The Thread is done with its last one.
    pub fn closed(&self, terminal: &str, kind: &str) -> Result<(), String> {
        self.change(|list, now| {
            let Some((r, t)) = find_task(list, terminal) else {
                return false;
            };
            let r = &mut list[r];
            r.thread.tasks[t].closed = true;
            r.thread.done = r.thread.tasks.iter().all(|t| t.closed);
            plans::step_closed(&mut r.thread, terminal);
            push(r, now, kind, None, Some(terminal));
            true
        })
    }

    /// Moves a Thread to `project`. False when there is no such Thread.
    pub fn set_project(&self, id: &str, project: Option<&str>) -> Result<bool, String> {
        let mut found = false;
        self.change(|list, _| {
            let Some(r) = list.iter_mut().find(|r| r.thread.id == id) else {
                return false;
            };
            found = true;
            let old = std::mem::replace(&mut r.thread.project, project.map(str::to_owned));
            old != r.thread.project
        })?;
        Ok(found)
    }

    /// Waits until no other Task start or `thread-done` works on `id`.
    pub(crate) async fn hold(&self, id: &str) -> tokio::sync::OwnedMutexGuard<()> {
        let hold = {
            let mut all = self.holds.lock().unwrap_or_else(|e| e.into_inner());
            Arc::clone(all.entry(id.to_owned()).or_default())
        };
        hold.lock_owned().await
    }

    /// Marks a Thread done. False while it has an open Task.
    pub(crate) fn mark_done(&self, id: &str) -> Result<bool, String> {
        let mut done = false;
        self.change(|list, _| {
            let Some(r) = list.iter_mut().find(|r| r.thread.id == id) else {
                return false;
            };
            done = r.thread.tasks.iter().all(|t| t.closed);
            done && !std::mem::replace(&mut r.thread.done, true)
        })?;
        Ok(done)
    }

    /// Opens a Thread again; its closed Tasks stay closed. False when there
    /// is none.
    pub(crate) fn reopen(&self, id: &str) -> Result<bool, String> {
        let mut found = false;
        self.change(|list, _| {
            let Some(r) = list.iter_mut().find(|r| r.thread.id == id) else {
                return false;
            };
            found = true;
            std::mem::replace(&mut r.thread.done, false)
        })?;
        Ok(found)
    }

    pub(crate) fn is_closed(&self, terminal: &str) -> bool {
        let list = self.lock();
        find_task(&list, terminal).is_some_and(|(r, t)| list[r].thread.tasks[t].closed)
    }

    pub(crate) fn change(
        &self,
        f: impl FnOnce(&mut Vec<ThreadRecord>, u64) -> bool,
    ) -> Result<(), String> {
        let mut list = self.lock();
        let mut next = list.clone();
        if !f(&mut next, now()) {
            return Ok(());
        }
        prune(&mut next);
        (self.save)(&next)?;
        *list = next;
        drop(list);
        self.changes.send_modify(|r| *r += 1);
        Ok(())
    }

    fn lock(&self) -> MutexGuard<'_, Vec<ThreadRecord>> {
        // A panic while holding the lock left a whole list; it stays usable.
        self.list.lock().unwrap_or_else(|e| e.into_inner())
    }
}

/// Gives every live or paused Task without a Thread one of its own (the
/// migration of ADR 0123), then logs each review that reaches the Inbox
/// until the Inbox goes away. Talks with a Bot have no Thread.
pub async fn watch<B: SessionBackend, H: Host>(
    backend: &B,
    host: &H,
    inbox: &Inbox,
) -> Result<(), muxa_backend::BackendError> {
    let Some(threads) = host.threads() else {
        return Ok(());
    };
    let live = backend.list().await?.into_iter().filter(|t| t.live);
    let paused = host.paused().await;
    let paused = paused.iter().map(crate::paused::info_of);
    for t in live.chain(paused) {
        adopt(threads, &t);
    }
    let mut revisions = inbox.subscribe();
    loop {
        for i in inbox.view().items {
            if i.kind == ItemKind::Review
                && let Some(terminal) = &i.terminal
            {
                kept(
                    terminal,
                    threads.said(terminal, "review", i.note.as_deref()),
                );
                kept(terminal, threads.reviewed(terminal, &i.files, &i.links));
            }
        }
        if revisions.changed().await.is_err() {
            return Ok(());
        }
    }
}

/// A Task that runs already gets a Thread with its title.
pub(crate) fn adopt(threads: &Threads, t: &TerminalInfo) {
    if !is_agent(t) || t.labels.contains_key(BOT) {
        return;
    }
    let started = Started {
        terminal: t,
        thread: None,
        title: title(t),
        goal: None,
        by_bot: false,
        step: None,
        project: None,
        agent: None,
        opened: None,
    };
    kept(t.id.as_str(), threads.started(&started));
}

fn title(t: &TerminalInfo) -> &str {
    let dir = || {
        let dir = Path::new(t.labels.get(DIR)?);
        dir.file_name()?.to_str()
    };
    t.labels
        .get(TITLE)
        .or(t.name.as_ref())
        .map(String::as_str)
        .or_else(dir)
        .unwrap_or("Task")
}

/// The Task itself went on, so a Thread that was not saved is only logged.
pub(crate) fn kept(terminal: &str, saved: Result<(), String>) {
    if let Err(e) = saved {
        tracing::warn!(terminal, error = %e, "a Thread was not updated");
    }
}

fn place_in(r: &ThreadRecord, terminal: &str) -> Option<OutputPlace> {
    let task = r.thread.tasks.iter().find(|t| t.terminal == terminal)?;
    Some(OutputPlace {
        thread: r.thread.id.clone(),
        terminal: terminal.to_owned(),
        dir: PathBuf::from(task.dir.as_ref()?),
        branch: task.branch.clone(),
    })
}

pub(crate) fn find_task(list: &[ThreadRecord], terminal: &str) -> Option<(usize, usize)> {
    list.iter().enumerate().find_map(|(r, record)| {
        let tasks = &record.thread.tasks;
        tasks
            .iter()
            .position(|t| t.terminal == terminal)
            .map(|t| (r, t))
    })
}

pub(crate) fn next_id(list: &[ThreadRecord]) -> String {
    let last = list
        .iter()
        .filter_map(|r| r.thread.id.strip_prefix("th").and_then(|n| n.parse().ok()))
        .max()
        .unwrap_or(0u64);
    format!("th{}", last + 1)
}

pub(crate) fn push(
    r: &mut ThreadRecord,
    at: u64,
    kind: &str,
    text: Option<&str>,
    terminal: Option<&str>,
) {
    r.log.push(ThreadEntry {
        at,
        kind: kind.to_owned(),
        text: text.map(cut),
        terminal: terminal.map(str::to_owned),
    });
    let over = r.log.len().saturating_sub(MAX_LOG);
    r.log.drain(..over);
}

/// At most [`MAX_TEXT`] bytes, cut between characters.
pub(crate) fn cut(text: &str) -> String {
    cut_to(text, MAX_TEXT).to_owned()
}

/// At most `max` bytes, cut between characters.
pub(crate) fn cut_to(text: &str, max: usize) -> &str {
    let mut end = text.len().min(max);
    while !text.is_char_boundary(end) {
        end -= 1;
    }
    &text[..end]
}

/// Drops the oldest done Threads past the limits. An open one always stays.
fn prune(list: &mut Vec<ThreadRecord>) {
    let size = |r: &ThreadRecord| -> usize {
        r.log
            .iter()
            .filter_map(|e| e.text.as_ref())
            .map(String::len)
            .sum()
    };
    let mut total: usize = list.iter().map(size).sum();
    let mut done = list.iter().filter(|r| r.thread.done).count();
    while (done > MAX_DONE || total > MAX_TOTAL)
        && let Some(at) = list.iter().position(|r| r.thread.done)
    {
        total -= size(&list.remove(at));
        done -= 1;
    }
}

pub(crate) fn now() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| d.as_secs())
}

#[cfg(test)]
#[path = "threads_tests.rs"]
mod tests;
