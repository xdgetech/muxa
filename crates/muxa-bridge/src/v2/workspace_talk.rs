//! The Workspace Bot's side of ADR 0124 on the host: its brief, the turn
//! file it reads, and the actions in its `.muxa/bot.json`. Each file runs
//! once: it is removed before its actions run. Its content never reaches a
//! log.

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::sync::Arc;

use muxa_backend::{Change, ChangeStream, Labels, SessionBackend, TerminalId, TerminalInfo};
use muxa_inbox::Inbox;
use muxa_protocol::v2::{BotAction, PlaceSpec};
use muxa_server::Host;
use muxa_server::tasks::{BOT, KIND, ROLE};
use muxa_server::workspace_bot::{Action, WORKSPACE_BOT, is_workspace_bot, run_actions};
use serde::Deserialize;

use super::talk::{CHECK, MAX_OUTPUT, Talk};
use super::talk_check::{self, OUTPUT};
use crate::records::Workspace;
use crate::records::bots::{BOTS_DIR, SoulFiles};

/// What the host tells the Bot before each turn, in `.muxa/`.
const TURN: &str = "turn.json";
const MAX_ACTIONS: usize = 5;

/// Claude Code's `--append-system-prompt` for the Workspace Bot.
pub const START_PROMPT: &str = "You are the muxa Workspace Bot in a lasting talk with the user. \
     Read .muxa/TASK.md first: it says who you are and how you act (.muxa/bot.json). Before you \
     answer each message, read .muxa/turn.json and .muxa/CHECK.md again: they changed.";

#[derive(Debug, Deserialize)]
#[serde(tag = "op", rename_all = "kebab-case", deny_unknown_fields)]
enum RawAction {
    StartTask {
        title: String,
        goal: String,
        place: PlaceSpec,
        #[serde(default)]
        thread: Option<String>,
    },
    Reply {
        task: String,
        text: String,
    },
}

/// Pure. The reasons go to the Bot.
fn checked(actions: Vec<serde_json::Value>) -> Result<Vec<Action>, String> {
    if actions.len() > MAX_ACTIONS {
        return Err(format!("at most {MAX_ACTIONS} actions at a time"));
    }
    actions
        .into_iter()
        .enumerate()
        .map(|(i, a)| {
            let raw = serde_json::from_value(a).map_err(|e| format!("actions[{i}]: {e}"))?;
            Ok(match raw {
                RawAction::StartTask {
                    title,
                    goal,
                    place,
                    thread,
                } => Action::StartTask {
                    title,
                    goal,
                    place,
                    thread,
                },
                RawAction::Reply { task, text } => Action::Reply { task, text },
            })
        })
        .collect()
}

/// Follows the Workspace Bots until the subscription ends.
pub async fn watch<B: SessionBackend, H: Host>(
    backend: &B,
    host: &H,
    inbox: &Arc<Inbox>,
    records: &Arc<crate::config::Config>,
) -> Result<(), String> {
    let filter = Labels::from([
        (KIND.to_owned(), "task".to_owned()),
        (ROLE.to_owned(), "agent".to_owned()),
        (BOT.to_owned(), WORKSPACE_BOT.to_owned()),
    ]);
    let (now, mut changes) = backend
        .subscribe(&filter)
        .await
        .map_err(|e| e.to_string())?;
    let mut known: BTreeMap<TerminalId, TerminalInfo> = BTreeMap::new();
    // Turns that ended while nobody watched.
    for t in now {
        turn_ended(backend, host, inbox, records, &t).await;
        known.insert(t.id.clone(), t);
    }
    while let Some(change) = changes.next().await {
        match change.map_err(|e| e.to_string())? {
            Change::Created(t) => {
                known.insert(t.id.clone(), t);
            }
            Change::Status { id, status } => {
                if let Some(t) = known.get_mut(&id) {
                    t.status = status;
                    turn_ended(backend, host, inbox, records, t).await;
                }
            }
            Change::Removed { id } => {
                known.remove(&id);
            }
            Change::Resync(all) => {
                known.clear();
                for t in all {
                    turn_ended(backend, host, inbox, records, &t).await;
                    known.insert(t.id.clone(), t);
                }
            }
            _ => {}
        }
    }
    Ok(())
}

async fn turn_ended<B: SessionBackend, H: Host>(
    backend: &B,
    host: &H,
    inbox: &Arc<Inbox>,
    records: &Arc<crate::config::Config>,
    t: &TerminalInfo,
) {
    let ended = t
        .status
        .as_ref()
        .is_some_and(|s| matches!(s.state.as_str(), "done" | "idle"));
    let Some(talk) = Talk::of(t).filter(|_| ended && is_workspace_bot(t)) else {
        return;
    };
    let (dir, workspace) = (talk.dir.clone(), talk.workspace.clone());
    let (i, r) = (Arc::clone(inbox), Arc::clone(records));
    let taken = tokio::task::spawn_blocking(move || take(&talk, &i, &r)).await;
    let lines = match taken {
        Ok(None) => return,
        Ok(Some(Ok((mut lines, actions)))) => {
            let ran = run_actions(backend, host, inbox, &workspace, actions).await;
            lines.extend(ran.iter().map(line));
            if lines.is_empty() {
                lines.push("passed: nothing to do.".into());
            }
            lines
        }
        Ok(Some(Err(why))) => {
            tracing::info!(terminal = %t.id, "the Workspace Bot's output was refused");
            vec![
                format!("refused: {why}"),
                format!("Write .muxa/{OUTPUT} again."),
            ]
        }
        Err(e) => {
            tracing::warn!(error = %e, "the Workspace Bot's output was not handled");
            return;
        }
    };
    let report = format!(
        "# Check of your last .muxa/{OUTPUT}\n\n{}\n",
        lines.join("\n")
    );
    if let Err(e) = write(dir, CHECK, report).await {
        tracing::warn!(terminal = %t.id, error = %e, "cannot keep the Workspace Bot's check");
    }
}

/// The lines for `CHECK.md` and the actions to run.
type Taken = Result<(Vec<String>, Vec<Action>), String>;

/// Blocking. Reads the output, removes it, and keeps its memory and items.
/// None when there is no output, or it would run again.
fn take(talk: &Talk, inbox: &Inbox, records: &crate::config::Config) -> Option<Taken> {
    let path = talk.dir.join(".muxa").join(OUTPUT);
    std::fs::symlink_metadata(&path).ok()?;
    let read = super::bot_run::read_output(&path, MAX_OUTPUT);
    if let Err(e) = std::fs::remove_file(&path) {
        tracing::warn!(terminal = %talk.terminal, error = %e, "cannot take the Workspace Bot's output");
        return None;
    }
    Some(read.and_then(|bytes| {
        let out = talk_check::parse(&bytes)?;
        if out.proposal.is_some() {
            return Err("the Workspace Bot proposes no settings".into());
        }
        // Everything is checked before anything is written.
        let actions = checked(out.actions)?;
        let items = crate::routines::output::talk_items(out.items).map_err(|why| why.join(" "))?;
        let memory = talk.keep_memory(out.memory.as_deref(), records)?;
        let added = talk.add_items(items, inbox)?;
        Ok((memory.into_iter().chain(added).collect(), actions))
    }))
}

fn line(a: &BotAction) -> String {
    let what = format!("{} {:?}", a.kind, a.title);
    match (&a.error, &a.terminal) {
        (Some(why), _) => format!("refused: {what}: {why}"),
        (None, Some(t)) => format!("passed: {what}: task {t}"),
        (None, None) => format!("passed: {what}"),
    }
}

/// Writes `.muxa/turn.json` in the Bot's folder.
pub async fn write_turn(dir: &Path, turn: &serde_json::Value) -> Result<(), String> {
    let text = serde_json::to_string_pretty(turn).map_err(|e| e.to_string())?;
    write(dir.to_owned(), TURN, text).await
}

async fn write(dir: PathBuf, name: &'static str, text: String) -> Result<(), String> {
    tokio::task::spawn_blocking(move || super::git::write_file(&dir, name, &text).map(drop))
        .await
        .map_err(|e| e.to_string())?
}

/// Blocking. The Bot's memory: `.muxa/bots/@workspace/` of the Workspace.
pub fn memory_files(ws: &Workspace) -> Result<SoulFiles, String> {
    use crate::records::routines::{WORKSPACE_DIR, routines_dir};
    let dir = match routines_dir(ws)? {
        Some(dir) => dir,
        None => {
            std::fs::create_dir_all(ws.root.join(WORKSPACE_DIR))
                .map_err(|e| format!("cannot make the Workspace's {WORKSPACE_DIR}/: {e}"))?;
            routines_dir(ws)?.ok_or("the Workspace has no .muxa/ folder")?
        }
    };
    Ok(files_in(dir))
}

fn files_in(dir: PathBuf) -> SoulFiles {
    SoulFiles {
        folder: dir.join(BOTS_DIR).join(WORKSPACE_BOT),
        bound: dir,
    }
}

/// Blocking. What the Bot remembers; empty before it wrote anything.
pub fn memory(ws: &Workspace) -> String {
    let dir = match crate::records::routines::routines_dir(ws) {
        Ok(Some(dir)) => dir,
        Ok(None) => return String::new(),
        Err(e) => {
            tracing::warn!(workspace = %ws.name, error = %e, "no Workspace Bot memory");
            return String::new();
        }
    };
    files_in(dir).read_memory().unwrap_or_else(|e| {
        tracing::warn!(workspace = %ws.name, error = %e, "cannot read the Workspace Bot's memory");
        String::new()
    })
}

/// Pure. The Bot's part of `.muxa/TASK.md`.
pub fn brief(ws: &str, repos: &[String], memory: &str) -> String {
    let repos = if repos.is_empty() {
        "none".to_owned()
    } else {
        repos.join(", ")
    };
    let memory = match memory.trim() {
        "" => "(nothing yet)",
        m => m,
    };
    format!(
        r#"
## You are the Workspace Bot

muxa is the user's app for running coding agents and following their work in one Inbox. You are the built-in Bot of the muxa Workspace {ws:?}. The user writes to you as to a colleague. You take the request and give the work to a Task: an agent with its own place. You do not do the work yourself.

Repos of this Workspace: {repos}

A **Thread** is one piece of the user's work, with one or more Tasks. Before you answer each message, read these again:

- `.muxa/turn.json`: the open Threads with their open Tasks. `picked_thread` is the Thread the user chose for this message; use only that one.
- `.muxa/CHECK.md`: what muxa did with your last actions. It is not there before the first.

### How you act

Write `.muxa/{OUTPUT}`, say in one or two sentences what you asked for, then end your turn. muxa runs it once and removes it.

```json
{{
  "actions": [
    {{"op": "start-task", "title": "Fix the login error", "goal": "What to do, what the user said, and how to know it is done. Markdown.",
      "place": {{"kind": "branch", "repo": "app", "branch": "fix/login-error"}}, "thread": "th-…"}},
    {{"op": "reply", "task": "<task id>", "text": "What the Task's agent must do next"}}
  ],
  "memory": "your whole memory, replaced (at most 16 KiB)",
  "items": []
}}
```

Every key is optional.

- When the message is about work that has an open Task, use `reply`. It goes on with that Task, also when its agent is paused or ended.
- Otherwise use `start-task`. Give `thread` when the work belongs to an open Thread. Leave it out for new work: a new Thread starts.
- `place` is `branch` with a new branch name (`base` is optional), or `{{"kind": "read", "repo": "…"}}` or `{{"kind": "all-read"}}` for a question that changes no file.
- One request is one Task. Do not split it.
- The Task's agent sees only `title` and `goal`, not this talk. Write everything it needs there.
- When you are not sure what the user wants, ask, and write no file. A question you can answer from `.muxa/turn.json` needs no Task.
- muxa refuses an action when the user sent no message since your last ones, and when 3 Tasks you started still work.
- You cannot approve, close or remove a Task, or mark a Thread done. The user does that in the Inbox.
- `items` are Inbox items the user asks you for: {{"kind": "todo", "key": "unique-key", "title": "…", "body": "…", "due": "YYYY-MM-DD"}}.
- Keep in `memory` what helps later: the user's preferences and what each repo is for. Not the state of the work: the Threads have it.

### Your memory

{memory}
"#
    )
}

#[cfg(test)]
#[path = "workspace_talk_tests.rs"]
mod tests;
