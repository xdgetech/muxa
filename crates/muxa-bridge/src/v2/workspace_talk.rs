//! The Workspace Bot's side of ADR 0124 on the host: its brief, the turn
//! file it reads, and the actions in its `.muxa/bot.json`. Each file runs
//! once: it is removed before its actions run. Its content never reaches a
//! log.

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::sync::Arc;

use muxa_backend::{Change, ChangeStream, Labels, SessionBackend, TerminalId, TerminalInfo};
use muxa_inbox::Inbox;
use muxa_protocol::settings::SettingsOp;
use muxa_protocol::v2::{BotAction, PlaceSpec, SettingsProposal};
use muxa_server::Host;
use muxa_server::plans::NewStep;
use muxa_server::tasks::{BOT, KIND, ROLE};
use muxa_server::workspace_bot::{Action, WORKSPACE_BOT, is_workspace_bot, run_actions};
use serde::Deserialize;

use super::talk::{CHECK, MAX_OUTPUT, Talk, hash};
use super::talk_check::{self, OUTPUT};
use crate::library::{Library, MEMORY_INDEX, Part};
use crate::records::Workspace;
use crate::records::bots::{BOTS_DIR, SoulFiles};
use crate::settings::SettingsStore;

/// What the host tells the Bot before each turn, in `.muxa/`.
const TURN: &str = "turn.json";
const MAX_ACTIONS: usize = 5;
/// Starts the name of a step's diff in `.muxa/`.
const STEP: &str = "step-";
const MAX_DIFF: usize = 256 << 10;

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
        #[serde(default)]
        project: Option<String>,
        #[serde(default)]
        images: Vec<String>,
        #[serde(default)]
        agent: Option<String>,
    },
    Reply {
        task: String,
        text: String,
        #[serde(default)]
        images: Vec<String>,
    },
    Plan {
        title: String,
        #[serde(default)]
        summary: Option<String>,
        #[serde(default)]
        thread: Option<String>,
        #[serde(default)]
        project: Option<String>,
        #[serde(default)]
        agent: Option<String>,
        steps: Vec<RawStep>,
    },
    Accept {
        thread: String,
        step: String,
        text: String,
    },
    Change {
        thread: String,
        step: String,
        text: String,
    },
    Ask {
        thread: String,
        text: String,
    },
    Report {
        thread: String,
        text: String,
    },
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
struct RawStep {
    id: String,
    title: String,
    goal: String,
    place: PlaceSpec,
    #[serde(default)]
    after: Vec<String>,
    #[serde(default)]
    images: Vec<String>,
    #[serde(default)]
    agent: Option<String>,
}

impl From<RawStep> for NewStep {
    fn from(s: RawStep) -> Self {
        NewStep {
            id: s.id,
            title: s.title,
            goal: s.goal,
            place: s.place,
            after: s.after,
            images: s.images,
            agent: s.agent,
        }
    }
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
                    project,
                    images,
                    agent,
                } => Action::StartTask {
                    title,
                    goal,
                    place,
                    thread,
                    project,
                    images,
                    agent,
                },
                RawAction::Reply { task, text, images } => Action::Reply { task, text, images },
                RawAction::Plan {
                    title,
                    summary,
                    thread,
                    project,
                    agent,
                    steps,
                } => Action::Plan {
                    title,
                    summary,
                    thread,
                    project,
                    agent,
                    steps: steps.into_iter().map(NewStep::from).collect(),
                },
                RawAction::Accept { thread, step, text } => Action::Accept { thread, step, text },
                RawAction::Change { thread, step, text } => Action::Change { thread, step, text },
                RawAction::Ask { thread, text } => Action::Ask { thread, text },
                RawAction::Report { thread, text } => Action::Report { thread, text },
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
    settings: &Arc<SettingsStore>,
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
        turn_ended(backend, host, inbox, records, settings, &t).await;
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
                    turn_ended(backend, host, inbox, records, settings, t).await;
                }
            }
            Change::Removed { id } => {
                known.remove(&id);
            }
            Change::Resync(all) => {
                known.clear();
                for t in all {
                    turn_ended(backend, host, inbox, records, settings, &t).await;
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
    settings: &Arc<SettingsStore>,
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
    let (i, r, s) = (Arc::clone(inbox), Arc::clone(records), Arc::clone(settings));
    let taken = tokio::task::spawn_blocking(move || take(&talk, &i, &r, &s)).await;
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
fn take(
    talk: &Talk,
    inbox: &Inbox,
    records: &crate::config::Config,
    settings: &SettingsStore,
) -> Option<Taken> {
    let path = talk.dir.join(".muxa").join(OUTPUT);
    std::fs::symlink_metadata(&path).ok()?;
    let read = super::bot_run::read_output(&path, MAX_OUTPUT);
    if let Err(e) = std::fs::remove_file(&path) {
        tracing::warn!(terminal = %talk.terminal, error = %e, "cannot take the Workspace Bot's output");
        return None;
    }
    Some(read.and_then(|bytes| {
        let out = talk_check::parse(&bytes)?;
        // Everything is checked before anything is written.
        let proposal = match out.proposal {
            Some(p) => Some((
                p.summary,
                checked_projects(&talk.workspace, p.ops, records, settings)?,
            )),
            None => None,
        };
        let actions = checked(out.actions)?;
        let items = crate::routines::output::talk_items(out.items).map_err(|why| why.join(" "))?;
        let memory = talk.keep_memory(out.memory.as_deref(), records)?;
        let added = talk.add_items(items, inbox)?;
        let proposed = match proposal {
            Some((summary, p)) => Some(talk.propose(&summary, p, &hash(&bytes), inbox)?),
            None => None,
        };
        let lines = memory.into_iter().chain(added).chain(proposed);
        Ok((lines.collect(), actions))
    }))
}

/// Blocking. The Projects the Bot proposes, against the settings as they are.
fn checked_projects(
    workspace: &str,
    ops: Vec<SettingsOp>,
    records: &crate::config::Config,
    settings: &SettingsStore,
) -> Result<SettingsProposal, String> {
    let gone = "the talk's Workspace is gone";
    let view = settings.view().map_err(|e| e.to_string())?;
    let ws = view.workspaces.iter().find(|w| w.name == workspace);
    let all = records.load_workspaces()?;
    let repos = super::workspaces::repo_names(all.get(workspace).ok_or(gone)?);
    talk_check::check_projects(ws.ok_or(gone)?, &repos, &ops)?;
    settings
        .check_ops(ops.clone())
        .map_err(|e| format!("the settings would not load: {e}"))?;
    Ok(SettingsProposal {
        revision: view.revision,
        ops,
    })
}

/// Blocking. Tells the Bot the Workspace's Projects, each with the file its
/// memory starts in, when it has one.
pub fn add_projects(records: &crate::config::Config, turn: &mut serde_json::Value) {
    let Ok(all) = records.load_workspaces() else {
        return;
    };
    let Some(ws) = turn["workspace"].as_str().and_then(|w| all.get(w)) else {
        return;
    };
    let library = Library::open(all.library()).zip(Library::part(ws));
    let projects: Vec<serde_json::Value> = ws
        .projects
        .iter()
        .map(|p| {
            let memory = library.clone().and_then(|(library, part)| {
                let own = Part {
                    project: Some(p.clone()),
                    ..part
                };
                let index = library.memory_path(&own).join(MEMORY_INDEX);
                index.is_file().then_some(index)
            });
            serde_json::json!({
                "name": p.name, "description": p.description, "repos": p.repos, "memory": memory,
            })
        })
        .collect();
    turn["projects"] = projects.into();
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
    let mut turn = turn.clone();
    for step in steps_of(&mut turn) {
        let Some(work) = step.remove("work") else {
            continue;
        };
        // Without a diff the Bot still has the report.
        match write_diff(dir, step, &work).await {
            Ok(file) => step.insert("diff".into(), file.into()),
            Err(e) => {
                tracing::warn!(error = %e, "no diff of a step for the Workspace Bot");
                step.insert("diff_error".into(), e.into())
            }
        };
    }
    let text = serde_json::to_string_pretty(&turn).map_err(|e| e.to_string())?;
    write(dir.to_owned(), TURN, text).await
}

fn steps_of(
    turn: &mut serde_json::Value,
) -> impl Iterator<Item = &mut serde_json::Map<String, serde_json::Value>> {
    turn["threads"]
        .as_array_mut()
        .into_iter()
        .flatten()
        .filter_map(|t| t.get_mut("plan")?.get_mut("steps")?.as_array_mut())
        .flatten()
        .filter_map(|s| s.as_object_mut())
}

/// The step's changes as a file the Bot can read without a command.
async fn write_diff(
    dir: &Path,
    step: &serde_json::Map<String, serde_json::Value>,
    work: &serde_json::Value,
) -> Result<String, String> {
    let (Some(place), Some(id)) = (work["dir"].as_str(), step["step"].as_str()) else {
        return Err("the step has no place".into());
    };
    let diff = super::git::changes_since(Path::new(place), work["base"].as_str(), MAX_DIFF)
        .await
        .map_err(|e| e.to_string())?;
    // Terminal ids are the host's, but a file name must stay in the folder.
    let task: String = step["task"]
        .as_str()
        .unwrap_or_default()
        .chars()
        .map(|c| if c.is_ascii_alphanumeric() { c } else { '-' })
        .collect();
    let (folder, name) = (dir.to_owned(), format!("{STEP}{id}-{task}.diff"));
    let file = format!(".muxa/{name}");
    tokio::task::spawn_blocking(move || super::git::write_file(&folder, &name, &diff).map(drop))
        .await
        .map_err(|e| e.to_string())??;
    Ok(file)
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

A **Thread** is one piece of the user's work, with one or more Tasks. A **Project** groups Threads that share facts, such as one product or one client. Before you answer each message, read these again:

- `.muxa/turn.json`: the open Threads with their open Tasks. `picked_thread` is the Thread the user chose for this message; use only that one. `picked_project` is the Project the user wrote in; a new Thread for this message goes there. `projects` lists the Projects.
- `.muxa/CHECK.md`: what muxa did with your last actions. It is not there before the first.

### How you act

Write `.muxa/{OUTPUT}`, say in one or two sentences what you asked for, then end your turn. muxa runs it once and removes it.

```json
{{
  "actions": [
    {{"op": "start-task", "title": "Fix the login error", "goal": "What to do, what the user said, and how to know it is done. Markdown.",
      "place": {{"kind": "branch", "repo": "app", "branch": "fix/login-error"}}, "thread": "th-…"}},
    {{"op": "reply", "task": "<task id>", "text": "What the Task's agent must do next", "images": [".muxa/uploads/login-3f9a2c1b.png"]}}
  ],
  "memory": "your whole memory, replaced (at most 16 KiB)",
  "items": []
}}
```

Every key is optional.

- When the message is about work that has an open Task, use `reply`. It goes on with that Task, also when its agent is paused or ended.
- Otherwise use `start-task`. Give `thread` when the work belongs to an open Thread. Leave it out for new work: a new Thread starts.
- A new Thread gets the Project of its repo. Give `"project": "<name>"` when the work has no repo, or belongs to another Project. A Task gets the memory of its own Project only.
- A Task starts on its Thread's agent, else on the Workspace's. When the user names an agent, such as "with Codex" or "Codexで", give `"agent": "codex"` or `"agent": "claude-code"` in `start-task`. A new Thread keeps it for its next Tasks. Give no `agent` when the user names none. In `.muxa/turn.json`, `threads[].agent` is what the user picked for a Thread, and `agents` lists the agents with `why` one cannot start. Never use another agent than the one the user named: tell the user why it cannot start.
- `place` is `branch` with a new branch name (`base` is optional), or `{{"kind": "read", "repo": "…"}}` or `{{"kind": "all-read"}}` for a question that changes no file.
- One small request is one Task: use `start-task`. For larger work, or work with parts that must wait for each other, write a plan (below).
- The Task's agent sees only `title` and `goal`, not this talk. Write everything it needs there.
- A line `Image: .muxa/uploads/…` in the user's message is an image the user added, and a line `File: .muxa/uploads/…` another file, such as a PDF or a log. Open each and look at it before you act. Of a large file, read the parts that matter.
- The Task's agent cannot see your files. Give the images and files it needs with `"images": [".muxa/uploads/…"]`, which takes any type of file, in `start-task`, `reply` or a step of a `plan`, at most 10. muxa copies them to the Task and adds their paths to your text. Leave out the ones the Task does not need. Only files in your `.muxa/uploads/` can go.
- When you are not sure what the user wants, ask, and write no file. A question you can answer from `.muxa/turn.json` needs no Task.
- muxa refuses `start-task` and `reply` when the user sent no message since your last ones, and `start-task` when 3 Tasks you started still work.
- You cannot approve, close or remove a Task, or mark a Thread done. The user does that in the Inbox.
- `items` are Inbox items the user asks you for: {{"kind": "todo", "key": "unique-key", "title": "…", "body": "…", "due": "YYYY-MM-DD"}}.
- Keep in `memory` what helps later: the user's preferences and what each repo is for. Not the state of the work: the Threads have it. No facts about one Project: its Tasks keep those.

### Plans

```json
{{"actions": [{{"op": "plan", "title": "Log in with a passkey", "thread": "th-…", "summary": "How you split it and why. Markdown.",
  "steps": [
    {{"id": "api", "title": "Passkey API", "goal": "…", "place": {{"kind": "branch", "repo": "app", "branch": "feat/passkey-api"}}}},
    {{"id": "ui", "title": "Passkey button", "goal": "…", "place": {{"kind": "branch", "repo": "app", "branch": "feat/passkey-ui"}}, "after": ["api"]}}
  ]}}]}}
```

- The user approves the whole plan in the Inbox. Then muxa starts each step when the steps in its `after` are accepted, at most 3 at a time. You start nothing yourself.
- At most 8 steps. Steps without `after` run at the same time, so they must not change the same files. A step starts from the branch of the step it waits for, in the same repo. When it waits for several, name one as `base`.
- When the user names an agent for the whole work, give `agent` beside `title`: every step and a new Thread get it. Give it in a step for that step only.
- Say in each `goal` that the agent must commit its work: the next step sees only commits.
- To change a plan, write `plan` again with its `thread` and the steps that have not started. The started ones stay. The user approves it again.

muxa wakes you with a line that starts with `muxa:` when a step needs you. Read `.muxa/turn.json`: `threads[].plan.steps[]` has each step's `state`, `report`, `diff` (a file to read) and `user_replied` (what the user told that Task). You review before the user does:

- `{{"op": "accept", "thread": "th-…", "step": "api", "text": "Why it meets the goal"}}` for a step in `review`. The steps that wait for it start. The user still reviews everything at the end.
- `{{"op": "change", "thread": "th-…", "step": "api", "text": "What is wrong and what to do"}}` for a step in `review` or `failed`. You have 2 changes for each step. After that, `change` gives the step to the user with your text.
- `{{"op": "ask", "thread": "th-…", "text": "Your question"}}` stops the plan until the user answers. Use it when the goal is not clear or you need the user to decide.
- `{{"op": "report", "thread": "th-…", "text": "What changed, how it was checked, and what the user should look at"}}` when the plan's `state` is `done`. It goes into the user's last review.
- Act on every step in `review` or `failed` before you end the turn. Read the diff and compare it with the goal. Do not accept what the diff does not show.

### Projects

Each entry of `projects` has `memory`, the file where its memory starts. Read it only when you work on a Thread of that Project. Never carry facts from one Project into the Tasks of another.

When work has no Project and more of it will come, you may propose one. The user applies it in the Inbox. Say so in your answer.

```json
{{"proposal": {{"summary": "A Project for the accounting work", "ops": [
  {{"op": "project-add", "workspace": {ws:?}, "project": {{"name": "Accounting", "description": "Invoices and tax", "repos": []}}}}
]}}}}
```

`project-update` replaces a Project's description and repos. A repo is in one Project at most.

### Your memory

{memory}
"#
    )
}

#[cfg(test)]
#[path = "workspace_talk_tests.rs"]
mod tests;
