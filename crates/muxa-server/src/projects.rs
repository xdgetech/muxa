//! Which Project a Thread and its Tasks belong to (ADR 0126). A Task follows
//! its Thread; a new Thread gets the Project the request names, else the one
//! of its first repo. A Task also gets its Thread's agent (ADR 0135).

use std::path::Path;

use muxa_protocol::settings::ProjectSpec;
use muxa_protocol::v2::{ErrorCode, PlaceSpec, ThreadRecord};

use crate::session::task_code;
use crate::task_actions::Refusal;
use crate::tasks::{Host, TaskError, TaskSpec};

/// Bytes of a Thread's past a new Task gets.
const MAX_BACKGROUND: usize = 6 * 1024;

/// `spec` with its Project, its Thread's agent when it names none and, in a
/// Thread that has a past, that past. A talk with a Bot has no Thread and
/// stays as it is.
pub(crate) async fn placed<H: Host>(
    host: &H,
    mut spec: TaskSpec,
    thread: Option<&str>,
) -> Result<TaskSpec, Refusal> {
    if spec.bot.is_some() {
        spec.project = None;
        return Ok(spec);
    }
    match thread.and_then(|id| host.threads()?.get(id)) {
        Some(record) => {
            spec.background = background(&record);
            spec.project = record.thread.project;
            spec.agent = spec.agent.or(record.thread.agent);
        }
        None => {
            let named = spec.project.as_deref();
            spec.project = of_new_thread(host, &spec.workspace, named, &spec.places).await?;
        }
    }
    Ok(spec)
}

pub(crate) async fn of_new_thread<H: Host>(
    host: &H,
    workspace: &str,
    named: Option<&str>,
    places: &[PlaceSpec],
) -> Result<Option<String>, Refusal> {
    let (root, all) = projects(host, workspace).await?;
    match named {
        Some(name) => known(&all, workspace, name).map(|()| Some(name.to_owned())),
        None => Ok(of_repo(&root, &all, places)),
    }
}

/// `thread-project`. Agents that run already keep the memory they started
/// with until they start again.
pub(crate) async fn move_thread<H: Host>(
    host: &H,
    thread: &str,
    project: Option<&str>,
) -> Result<(), Refusal> {
    let missing = || (ErrorCode::NotFound, format!("no Thread {thread}"));
    let threads = host.threads().ok_or_else(missing)?;
    let record = threads.get(thread).ok_or_else(missing)?;
    if let Some(name) = project {
        let workspace = record.thread.workspace.unwrap_or_default();
        let (_, all) = projects(host, &workspace).await?;
        known(&all, &workspace, name)?;
    }
    match threads.set_project(thread, project) {
        Ok(true) => Ok(()),
        Ok(false) => Err(missing()),
        Err(e) => Err((task_code(&TaskError::Failed(String::new())), e)),
    }
}

/// The Workspace's root and Projects; none for a Workspace the host does not
/// list, which the start itself refuses.
async fn projects<H: Host>(
    host: &H,
    workspace: &str,
) -> Result<(String, Vec<ProjectSpec>), Refusal> {
    let all = host.workspace_list().await;
    let all = all.map_err(|e| (task_code(&e), e.to_string()))?;
    let found = all.into_iter().find(|w| w.name == workspace);
    Ok(found.map(|w| (w.root, w.projects)).unwrap_or_default())
}

fn known(all: &[ProjectSpec], workspace: &str, name: &str) -> Result<(), Refusal> {
    if all.iter().any(|p| p.name == name) {
        return Ok(());
    }
    let message = format!("no Project {name:?} in Workspace {workspace:?}");
    Err((ErrorCode::BadRequest, message))
}

/// Pure. The Project of the first place that names a repo.
fn of_repo(root: &str, all: &[ProjectSpec], places: &[PlaceSpec]) -> Option<String> {
    let repo = places.iter().find_map(|p| match p {
        PlaceSpec::Branch { repo, .. }
        | PlaceSpec::Read { repo }
        | PlaceSpec::Checkout { repo } => Some(repo),
        PlaceSpec::Folder | PlaceSpec::Existing { .. } | PlaceSpec::AllRead => None,
    })?;
    // A request may name a repo by its path.
    let path = Path::new(repo);
    let under = path.strip_prefix(root).unwrap_or(path);
    all.iter()
        .find(|p| p.repos.iter().any(|r| Path::new(r) == under))
        .map(|p| p.name.clone())
}

/// Pure. The Thread's goal and what the user said in it, the newest kept.
fn background(record: &ThreadRecord) -> Option<String> {
    let goal = match record.thread.plan.as_ref().and_then(|p| p.summary.as_ref()) {
        Some(summary) => Some(summary.as_str()),
        None => {
            let first = record.log.iter().find(|e| e.kind == "task");
            first.and_then(|e| e.text.as_deref())
        }
    };
    let mut left = MAX_BACKGROUND;
    let mut lines: Vec<String> = Vec::new();
    for e in record.log.iter().rev() {
        let Some(text) = e.text.as_deref().map(str::trim) else {
            continue;
        };
        if !matches!(e.kind.as_str(), "message" | "reply") || text.is_empty() {
            continue;
        }
        let line = format!("- {}\n", text.replace('\n', "\n  "));
        if line.len() > left {
            break;
        }
        left -= line.len();
        lines.push(line);
    }
    lines.reverse();
    if goal.is_none() && lines.is_empty() {
        return None;
    }
    let mut out = format!("Thread: {}\n", record.thread.title);
    if let Some(goal) = goal {
        let goal = crate::threads::cut_to(goal, MAX_BACKGROUND);
        out.push_str(&format!("\nIts goal:\n\n{}\n", goal.trim()));
    }
    if !lines.is_empty() {
        out.push_str(&format!(
            "\nWhat the user said, the oldest first:\n\n{}",
            lines.concat()
        ));
    }
    Some(out)
}

#[cfg(test)]
#[path = "projects_tests.rs"]
mod tests;
