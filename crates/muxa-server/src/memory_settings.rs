//! Settings kept in memory (ADR 0074), for the fake server and tests. Ops
//! follow the daemon's rules for names and revisions, but check nothing of
//! the files: no paths, schedules or loading rules. A secret only turns a
//! connection's state to `set`; neither it nor an env value is kept.

use std::sync::Mutex;

use muxa_protocol::settings::{
    EnvKey, LibraryWorkspace, McpSpec, RoutineSpec, SecretState, Settings, SettingsAgent,
    SettingsBot, SettingsConnection, SettingsLoop, SettingsOp, SettingsRoutine, SettingsWorkspace,
};

use crate::TaskError;

const DEFAULT_LIBRARY: &str = "~/.config/muxa/library";

pub struct MemorySettings {
    current: Mutex<Settings>,
}

impl MemorySettings {
    /// `start.revision` should be a number; each update adds 1.
    pub fn new(start: Settings) -> Self {
        MemorySettings {
            current: Mutex::new(start),
        }
    }

    pub fn view(&self) -> Settings {
        self.current
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone()
    }

    pub fn update(&self, revision: &str, ops: Vec<SettingsOp>) -> Result<Settings, TaskError> {
        let mut current = self
            .current
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        if current.read_only {
            return Err(TaskError::ReadOnly(
                "the host locked its settings; change them on the host".into(),
            ));
        }
        if current.revision != revision {
            return Err(TaskError::Stale(
                "the settings changed since they were read; read them again".into(),
            ));
        }
        let mut next = current.clone();
        for (i, op) in ops.into_iter().enumerate() {
            let name = op.name();
            apply(&mut next, op)
                .map_err(|why| TaskError::Invalid(format!("ops[{i}] {name}: {why}")))?;
        }
        let n: u64 = next.revision.parse().unwrap_or(0);
        next.revision = (n + 1).to_string();
        *current = next.clone();
        Ok(next)
    }
}

fn workspace<'a>(s: &'a mut Settings, name: &str) -> Result<&'a mut SettingsWorkspace, String> {
    s.workspaces
        .iter_mut()
        .find(|w| w.name == name)
        .ok_or_else(|| format!("no Workspace named {name:?}"))
}

/// Adds `item` when no other has its name, or replaces the one that has.
fn put<T>(list: &mut Vec<T>, item: T, add: bool, name: impl Fn(&T) -> &str) -> Result<(), String> {
    let key = name(&item).to_owned();
    match (list.iter().position(|x| name(x) == key), add) {
        (None, true) => list.push(item),
        (Some(i), false) => list[i] = item,
        (Some(_), true) => return Err(format!("{key:?} exists already")),
        (None, false) => return Err(format!("there is no {key:?}")),
    }
    Ok(())
}

/// As the host's view: `enabled` only when the server is off (ADR 0117).
fn off_only(mcp: McpSpec) -> McpSpec {
    McpSpec {
        enabled: (!mcp.is_on()).then_some(false),
        ..mcp
    }
}

fn remove<T>(list: &mut Vec<T>, key: &str, name: impl Fn(&T) -> &str) -> Result<(), String> {
    let before = list.len();
    list.retain(|x| name(x) != key);
    if list.len() == before {
        return Err(format!("there is no {key:?}"));
    }
    Ok(())
}

fn apply(s: &mut Settings, op: SettingsOp) -> Result<(), String> {
    match op {
        SettingsOp::WorkspaceAdd { name, root, repos } => {
            let fresh = SettingsWorkspace {
                name,
                root,
                repos,
                found_repos: Vec::new(),
                hidden_repos: Vec::new(),
                park_after: None,
                agent: SettingsAgent::default(),
                task_loop: None,
                routines_enabled: false,
                direct_writes: false,
                claude_connectors: false,
                bot_rules: Default::default(),
                subscriptions: Vec::new(),
                switch_subscriptions: true,
                connections: Vec::new(),
                mcp: Vec::new(),
                routines: Vec::new(),
                bots: Vec::new(),
                routines_problem: None,
                library: None,
                shared_memory: true,
                bots_on_codex: None,
                projects: Vec::new(),
            };
            put(&mut s.workspaces, fresh, true, |w| &w.name)
        }
        SettingsOp::WorkspaceUpdate {
            workspace: name,
            root,
            repos,
            hidden_repos,
            agent_command,
            park_after,
            claude_connectors,
            bot_rules,
            subscriptions,
            switch_subscriptions,
            library,
            shared_memory,
            fallback,
            fallback_command,
        } => {
            if let Some(Some(f)) = &fallback
                && f != "codex"
            {
                return Err("fallback must be \"codex\"".into());
            }
            if let Some(names) = &subscriptions {
                known_subscriptions(s, names)?;
            }
            let w = workspace(s, &name)?;
            if let Some(folder) = library {
                w.library = folder;
            }
            if let Some(on) = shared_memory {
                w.shared_memory = on;
            }
            if let Some(f) = fallback {
                w.agent.fallback = f;
            }
            if let Some(c) = fallback_command {
                w.agent.fallback_command = c;
            }
            if let Some(names) = subscriptions {
                w.subscriptions = names;
            }
            if let Some(on) = claude_connectors {
                w.claude_connectors = on;
            }
            if let Some(on) = switch_subscriptions {
                w.switch_subscriptions = on;
            }
            if let Some(rules) = bot_rules {
                w.bot_rules = rules;
            }
            if let Some(hidden) = hidden_repos {
                w.hidden_repos = hidden;
            }
            if let Some(root) = root {
                w.root = root;
            }
            if let Some(repos) = repos {
                w.repos = repos;
            }
            if let Some(command) = agent_command {
                w.agent.command = command;
            }
            if let Some(park) = park_after {
                w.park_after = park;
            }
            Ok(())
        }
        SettingsOp::WorkspaceRemove { workspace } => {
            remove(&mut s.workspaces, &workspace, |w| &w.name)
        }
        SettingsOp::EnvSet {
            workspace: w, key, ..
        } => {
            let env = &mut workspace(s, &w)?.agent.env;
            if !env.iter().any(|e| e.key == key) {
                env.push(EnvKey { key, set: true });
                env.sort_by(|a, b| a.key.cmp(&b.key));
            }
            Ok(())
        }
        SettingsOp::EnvUnset { workspace: w, key } => {
            remove(&mut workspace(s, &w)?.agent.env, &key, |e| &e.key)
        }
        SettingsOp::LoopChecks {
            workspace: w,
            checks,
        } => {
            workspace(s, &w)?.task_loop = checks.map(|checks| SettingsLoop { checks });
            Ok(())
        }
        SettingsOp::RoutinesGate {
            workspace: w,
            enabled,
            direct_writes,
        } => {
            let w = workspace(s, &w)?;
            w.routines_enabled = enabled;
            w.direct_writes = direct_writes;
            Ok(())
        }
        SettingsOp::ProjectAdd {
            workspace: w,
            project,
        } => put(&mut workspace(s, &w)?.projects, project, true, |p| &p.name),
        SettingsOp::ProjectUpdate {
            workspace: w,
            project,
        } => put(&mut workspace(s, &w)?.projects, project, false, |p| &p.name),
        SettingsOp::ProjectRemove { workspace: w, name } => {
            remove(&mut workspace(s, &w)?.projects, &name, |p| &p.name)
        }
        SettingsOp::ConnectionAdd {
            workspace: w,
            connection,
            secret,
        } => {
            let state = secret.map_or(SecretState::Missing, |_| SecretState::Set);
            let item = SettingsConnection {
                spec: connection,
                secret: state,
            };
            put(&mut workspace(s, &w)?.connections, item, true, |c| {
                &c.spec.name
            })
        }
        SettingsOp::ConnectionUpdate {
            workspace: w,
            connection,
            secret,
        } => {
            let list = &mut workspace(s, &w)?.connections;
            let old = list
                .iter()
                .find(|c| c.spec.name == connection.name)
                .map_or(SecretState::Missing, |c| c.secret);
            let state = secret.map_or(old, |_| SecretState::Set);
            let item = SettingsConnection {
                spec: connection,
                secret: state,
            };
            put(list, item, false, |c| &c.spec.name)
        }
        SettingsOp::ConnectionSecret {
            workspace: w, name, ..
        } => {
            let c = workspace(s, &w)?
                .connections
                .iter_mut()
                .find(|c| c.spec.name == name)
                .ok_or_else(|| format!("there is no {name:?}"))?;
            c.secret = SecretState::Set;
            Ok(())
        }
        SettingsOp::ConnectionRemove { workspace: w, name } => {
            remove(&mut workspace(s, &w)?.connections, &name, |c| &c.spec.name)
        }
        SettingsOp::McpAdd { workspace: w, mcp } => {
            put(&mut workspace(s, &w)?.mcp, off_only(mcp), true, |m| &m.name)
        }
        SettingsOp::McpUpdate {
            workspace: w,
            mut mcp,
        } => {
            let list = &mut workspace(s, &w)?.mcp;
            if mcp.enabled.is_none() {
                mcp.enabled = list
                    .iter()
                    .find(|m| m.name == mcp.name)
                    .and_then(|m| m.enabled);
            }
            put(list, off_only(mcp), false, |m| &m.name)
        }
        SettingsOp::McpRemove { workspace: w, name } => {
            remove(&mut workspace(s, &w)?.mcp, &name, |m| &m.name)
        }
        SettingsOp::RoutineAdd {
            workspace: w,
            routine,
            instructions_text,
        } => {
            let item = SettingsRoutine {
                spec: routine,
                instructions_text,
            };
            put(&mut workspace(s, &w)?.routines, item, true, |r| {
                &r.spec.name
            })
        }
        SettingsOp::RoutineUpdate {
            workspace: w,
            routine,
            instructions_text,
        } => {
            let list = &mut workspace(s, &w)?.routines;
            let old = list.iter().find(|r| r.spec.name == routine.name);
            let kept = old.and_then(|r| r.instructions_text.clone());
            let category = routine.category_after(old.and_then(|r| r.spec.category.as_deref()));
            let item = SettingsRoutine {
                spec: RoutineSpec {
                    category,
                    ..routine
                },
                instructions_text: instructions_text.or(kept),
            };
            put(list, item, false, |r| &r.spec.name)
        }
        SettingsOp::RoutineRemove { workspace: w, name } => {
            remove(&mut workspace(s, &w)?.routines, &name, |r| &r.spec.name)
        }
        SettingsOp::BotAdd {
            workspace: w,
            bot,
            soul_text,
        } => {
            let item = SettingsBot {
                spec: bot,
                soul_text: Some(soul_text.unwrap_or_default()),
                memory_text: Some(String::new()),
                memory_versions: 0,
                memory_history: Vec::new(),
            };
            put(&mut workspace(s, &w)?.bots, item, true, |b| &b.spec.name)
        }
        SettingsOp::BotUpdate {
            workspace: w,
            bot,
            soul_text,
        } => {
            let list = &mut workspace(s, &w)?.bots;
            let old = list
                .iter()
                .find(|b| b.spec.name == bot.name)
                .cloned()
                .ok_or_else(|| format!("there is no {:?}", bot.name))?;
            let item = SettingsBot {
                spec: bot,
                soul_text: soul_text.or(old.soul_text),
                ..old
            };
            put(list, item, false, |b| &b.spec.name)
        }
        SettingsOp::BotRemove { workspace: w, name } => {
            let ws = workspace(s, &w)?;
            if ws
                .routines
                .iter()
                .any(|r| r.spec.bot.as_deref() == Some(&name))
            {
                return Err(format!(
                    "bot {name:?} still owns Routines; remove them first"
                ));
            }
            remove(&mut ws.bots, &name, |b| &b.spec.name)
        }
        SettingsOp::BotRename {
            workspace: w,
            from,
            to,
        } => {
            let ws = workspace(s, &w)?;
            if ws.bots.iter().any(|b| b.spec.name == to) {
                return Err(format!("bot {to:?} exists already"));
            }
            let bot = ws
                .bots
                .iter_mut()
                .find(|b| b.spec.name == from)
                .ok_or_else(|| format!("there is no bot {from:?}"))?;
            bot.spec.name = to.clone();
            for r in ws
                .routines
                .iter_mut()
                .filter(|r| r.spec.bot.as_deref() == Some(&from))
            {
                r.spec.bot = Some(to.clone());
            }
            for b in ws.bots.iter_mut() {
                for m in b.spec.members.iter_mut().filter(|m| **m == from) {
                    *m = to.clone();
                }
            }
            Ok(())
        }
        SettingsOp::BotMemoryRestore {
            workspace: w,
            name,
            version,
        } => {
            let bot = workspace(s, &w)?
                .bots
                .iter_mut()
                .find(|b| b.spec.name == name)
                .ok_or_else(|| format!("there is no {name:?}"))?;
            if version == 0 || version > bot.memory_versions {
                return Err(format!("bot {name:?} has no kept memory {version}"));
            }
            Ok(())
        }
        SettingsOp::AssistantUpdate {
            enabled,
            worker,
            soul_text,
            subscriptions,
        } => {
            let a = s.assistant.get_or_insert_with(Default::default);
            a.enabled = enabled;
            a.worker = worker;
            if let Some(text) = soul_text {
                a.soul_text = Some(text);
            }
            if let Some(names) = subscriptions {
                a.subscriptions = names;
            }
            Ok(())
        }
        SettingsOp::SubscriptionAdd { subscription } => {
            subscription_shape(&subscription)?;
            put(&mut s.subscriptions, subscription, true, |x| &x.name)
        }
        SettingsOp::SubscriptionUpdate { subscription } => {
            subscription_shape(&subscription)?;
            put(&mut s.subscriptions, subscription, false, |x| &x.name)
        }
        // In memory the env value is not kept, so the folder is a stand-in.
        SettingsOp::SubscriptionAdopt {
            workspace: ws,
            agent,
            name,
            plan,
        } => {
            let key = match agent.as_str() {
                "claude-code" => "CLAUDE_CONFIG_DIR",
                "codex" => "CODEX_HOME",
                _ => return Err("agent must be \"claude-code\" or \"codex\"".into()),
            };
            let w = workspace(s, &ws)?;
            if !w.agent.env.iter().any(|e| e.key == key) {
                return Err(format!("workspace {ws:?} has no env {key}"));
            }
            w.agent.env.retain(|e| e.key != key);
            w.subscriptions.retain(|n| n != &name);
            w.subscriptions.insert(0, name.clone());
            s.found_logins
                .retain(|f| f.workspace.as_deref() != Some(ws.as_str()));
            if !s.subscriptions.iter().any(|x| x.name == name) {
                s.subscriptions
                    .push(muxa_protocol::settings::SubscriptionSpec {
                        name,
                        agent,
                        home: format!("~/.{key}-{ws}").to_lowercase(),
                        plan,
                    });
            }
            Ok(())
        }
        SettingsOp::SubscriptionRemove { name } => {
            if let Some(w) = s
                .workspaces
                .iter()
                .find(|w| w.subscriptions.contains(&name))
            {
                return Err(format!(
                    "workspace {:?}: subscriptions: {name:?} is not a [[subscription]]",
                    w.name
                ));
            }
            remove(&mut s.subscriptions, &name, |x| &x.name)
        }
        SettingsOp::BuildUpdate {
            dir,
            drop_after,
            extra_paths,
        } => {
            let b = s.build.get_or_insert_with(Default::default);
            if let Some(dir) = dir {
                b.dir_found = dir.is_some();
                b.dir = dir;
            }
            if let Some(after) = drop_after {
                b.drop_after = after;
            }
            if let Some(paths) = extra_paths {
                b.extra_paths = paths;
            }
            Ok(())
        }
        SettingsOp::WorkerAdd { worker } => put(&mut s.workers, worker, true, |w| &w.name),
        SettingsOp::WorkerUpdate { worker } => put(&mut s.workers, worker, false, |w| &w.name),
        SettingsOp::WorkerRemove { name } => remove(&mut s.workers, &name, |w| &w.name),
        SettingsOp::LibraryUpdate {
            path,
            remote_sync,
            create,
        } => {
            let lib = s.library.get_or_insert_with(Default::default);
            if let Some(path) = path {
                lib.path = path.unwrap_or_else(|| DEFAULT_LIBRARY.to_owned());
            }
            if let Some(on) = remote_sync {
                lib.remote_sync = on;
            }
            lib.exists |= create;
            Ok(())
        }
        SettingsOp::LibraryInstructionsSet { workspace, text } => {
            let lib = s
                .library
                .as_mut()
                .filter(|l| l.exists)
                .ok_or("this host has no Library folder; create it first")?;
            match workspace {
                None => lib.instructions = Some(text),
                Some(name) => match lib.workspaces.iter_mut().find(|w| w.workspace == name) {
                    Some(w) => w.instructions = Some(text),
                    None => lib.workspaces.push(LibraryWorkspace {
                        workspace: name,
                        instructions: Some(text),
                        ..Default::default()
                    }),
                },
            }
            Ok(())
        }
        SettingsOp::LibraryImport { subscription } => {
            if !s.subscriptions.iter().any(|x| x.name == subscription) {
                return Err(format!("no subscription named {subscription:?}"));
            }
            Ok(())
        }
        SettingsOp::LibrarySync {} => {
            let lib = s.library.as_mut().ok_or("this host has no Library")?;
            lib.ahead = 0;
            lib.behind = 0;
            lib.problems.clear();
            Ok(())
        }
    }
}

/// What the host's loader checks first, so the demo answers alike: the agent.
fn subscription_shape(sub: &muxa_protocol::settings::SubscriptionSpec) -> Result<(), String> {
    if sub.agent != "claude-code" && sub.agent != "codex" {
        return Err(format!(
            "subscription {:?}: agent must be \"claude-code\" or \"codex\"",
            sub.name
        ));
    }
    Ok(())
}

/// A Workspace may list only subscriptions that exist (ADR 0103).
fn known_subscriptions(s: &Settings, names: &[String]) -> Result<(), String> {
    match names
        .iter()
        .find(|n| !s.subscriptions.iter().any(|x| &x.name == *n))
    {
        Some(n) => Err(format!("subscriptions: {n:?} is not a [[subscription]]")),
        None => Ok(()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn op(v: serde_json::Value) -> SettingsOp {
        serde_json::from_value(v).unwrap()
    }

    /// ADR 0117, as the host does it: an update without `enabled` keeps it.
    #[test]
    fn an_mcp_server_stays_off_through_an_older_clients_edit() {
        let start: Settings = serde_json::from_value(serde_json::json!({
            "revision": "1", "read_only": false, "problem": null,
            "workspaces": [], "workers": []}))
        .unwrap();
        let s = MemorySettings::new(start);
        let mcp = |extra: serde_json::Value| {
            let mut m = serde_json::json!({"name": "docs", "url": "https://d/mcp"});
            m.as_object_mut()
                .unwrap()
                .extend(extra.as_object().unwrap().clone());
            m
        };
        let v = s
            .update(
                "1",
                vec![
                    op(serde_json::json!({"op": "workspace-add", "name": "w", "root": "/w"})),
                    op(serde_json::json!({"op": "mcp-add", "workspace": "w", "mcp": mcp(serde_json::json!({"enabled": false}))})),
                ],
            )
            .unwrap();
        assert_eq!(v.workspaces[0].mcp[0].enabled, Some(false));
        let v = s
            .update(
                &v.revision,
                vec![op(serde_json::json!({"op": "mcp-update", "workspace": "w", "mcp": mcp(serde_json::json!({}))}))],
            )
            .unwrap();
        assert_eq!(v.workspaces[0].mcp[0].enabled, Some(false));
        let v = s
            .update(
                &v.revision,
                vec![op(serde_json::json!({"op": "mcp-update", "workspace": "w", "mcp": mcp(serde_json::json!({"enabled": true}))}))],
            )
            .unwrap();
        assert_eq!(v.workspaces[0].mcp[0].enabled, None);
    }
}
