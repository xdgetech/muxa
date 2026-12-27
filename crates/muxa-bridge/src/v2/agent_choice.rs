//! The agent the user picked for a Task (ADR 0135): how the Workspace starts
//! it, and why it cannot. Start Task, the Workspace Bot and the apps' picker
//! all ask here.

use std::ffi::OsStr;
use std::path::{Path, PathBuf};

use muxa_protocol::v2::WorkspaceAgent;

use super::mcp;
use crate::agents::{claude, codex};
use crate::doctor::tools;
use crate::launch;
use crate::records::Workspace;
use crate::records::subscriptions::{self, Subscription};
use crate::records::workers::{LaunchCommand, WorkerAgent};

/// What the host has for its agents.
pub struct OnHost<'a> {
    pub subscriptions: &'a [Subscription],
    /// The `PATH` agents start with.
    pub path: Option<&'a OsStr>,
    pub home: Option<&'a Path>,
}

/// Pure. The command that starts `kind` where it is not the Workspace's own
/// agent: the fallback's when that is `kind` (ADR 0115), else its program.
pub fn command(ws: &Workspace, kind: WorkerAgent) -> String {
    ws.fallback
        .clone()
        .filter(|c| subscriptions::agent_of(&LaunchCommand::Shell(c.clone())) == Some(kind))
        .unwrap_or_else(|| kind.program().to_owned())
}

/// Blocking. Both agents, for the clients. `own` is the Workspace's command:
/// that agent always starts as it did before a user could pick.
pub fn list(ws: &Workspace, own: &LaunchCommand, host: &OnHost<'_>) -> Vec<WorkspaceAgent> {
    let own = subscriptions::agent_of(own);
    [WorkerAgent::ClaudeCode, WorkerAgent::Codex]
        .into_iter()
        .map(|kind| WorkspaceAgent {
            agent: kind.id().to_owned(),
            why: (own != Some(kind))
                .then(|| why_not(ws, kind, host))
                .flatten(),
        })
        .collect()
}

/// Blocking. Why a Task of `ws` cannot start on `kind`, which is not its own
/// agent, and what to do about it. A login at its limit is no reason.
pub fn why_not(ws: &Workspace, kind: WorkerAgent, host: &OnHost<'_>) -> Option<String> {
    let (name, other) = (kind.title(), kind.other().title());
    let env = |key: &str| ws.agent.as_ref().and_then(|a| a.env(key));
    let line = command(ws, kind);
    let program = launch::shell_program(&line).unwrap_or(kind.program());
    let path = env("PATH").map(OsStr::new).or(host.path);
    // The shell expands such a path; muxa cannot say whether it is there.
    let expands = program.contains(['$', '~', '\'', '"', '`']);
    if !expands && tools::find(program, path).is_none() {
        return Some(format!(
            "{name} is not installed on this host. Install it, or start on {other}."
        ));
    }
    if ws.subscriptions.is_empty() {
        let (key, default) = match kind {
            WorkerAgent::ClaudeCode => (claude::DIR_ENV, ".claude"),
            WorkerAgent::Codex => (codex::DIR_ENV, ".codex"),
        };
        let login = env(key)
            .map(PathBuf::from)
            .or_else(|| host.home.map(|h| h.join(default)));
        if !login.is_some_and(|l| l.is_dir()) {
            return Some(format!(
                "{name} has no login on this host. Run `{}` there and log in, or start on {other}.",
                kind.program()
            ));
        }
    } else if !has_login(ws, kind, host.subscriptions) {
        return Some(format!(
            "Workspace {:?} has no {name} login. Add a {name} subscription to it in Settings, or start on {other}.",
            ws.name
        ));
    }
    mcp::supported(Some(kind.program()), &mcp::chosen(ws)).err()
}

fn has_login(ws: &Workspace, kind: WorkerAgent, all: &[Subscription]) -> bool {
    ws.subscriptions
        .iter()
        .any(|n| all.iter().any(|s| &s.name == n && s.agent == kind))
}

#[cfg(test)]
#[path = "agent_choice_tests.rs"]
pub(crate) mod tests;
