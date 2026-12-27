//! The agent of a Task (ADR 0137): what the Task names, else its Thread's,
//! else the Workspace's with its fallback. From the app and from the
//! Workspace Bot, on the fake backend and a real repo.

use muxa_backend::TerminalInfo;
use muxa_server::Host;
use serde_json::{Value, json};

use super::super::agent_choice::tests::program;
use super::resume_tests::request;
use super::workspace_journey_tests::{World, dir, text};

const BOTH: &str = "\"work\", \"gpt\"";

/// A Workspace with a login of each agent on the host; `names` are its own.
async fn world(name: &str, names: &str, agent: &str) -> World {
    let w = World::new(name).await;
    let base = w.f.base.display();
    let config = format!(
        "[[subscription]]\nname = \"work\"\nagent = \"claude-code\"\nhome = \"{base}/c\"\n\
         [[subscription]]\nname = \"gpt\"\nagent = \"codex\"\nhome = \"{base}/x\"\n\
         [[workspace]]\nname = \"w\"\nroot = \"{}\"\nsubscriptions = [{names}]\n{agent}",
        w.f.root.display()
    );
    std::fs::write(w.f.base.join("workspaces.toml"), config).unwrap();
    program(&w.f.base.join("bin"), "claude");
    program(&w.f.base.join("bin"), "codex");
    w
}

fn full(w: &World, login: &str) {
    let now = crate::records::now();
    let window = crate::limits::Window {
        minutes: 300,
        used_percent: 97.0,
        resets_at: now + 3600,
    };
    crate::limits::record(&w.f.base.join("state"), login, &[window], now).unwrap();
}

/// Starts a Task of the app with `extra` in the request.
async fn start(w: &mut World, branch: &str, extra: Value) -> Value {
    let mut msg = json!({"type": "start-task", "id": 1, "workspace": "w", "title": branch,
        "places": [{"kind": "branch", "repo": "app", "branch": branch}]});
    for (k, v) in extra.as_object().unwrap() {
        msg[k] = v.clone();
    }
    request(&mut w.client, msg).await
}

async fn started(w: &mut World, branch: &str, extra: Value) -> TerminalInfo {
    let reply = start(w, branch, extra).await;
    w.terminal(&reply).await
}

fn agent(t: &TerminalInfo) -> (&str, &str) {
    let label = |k: &str| t.labels.get(k).map_or("", String::as_str);
    (label("muxa.agent"), label("muxa.subscription"))
}

const CLAUDE: (&str, &str) = ("claude-code", "work");
const CODEX: (&str, &str) = ("codex", "gpt");

#[tokio::test]
async fn a_thread_keeps_the_agent_it_began_with_and_a_task_can_name_another() {
    let mut w = world("agent-thread", BOTH, "").await;
    let one = started(&mut w, "one", json!({"agent": "codex"})).await;
    assert_eq!(agent(&one), CODEX);
    let thread = w.host.threads().unwrap().list()[0].clone();
    assert_eq!(thread.agent.as_deref(), Some("codex"));

    let two = started(&mut w, "two", json!({"thread": thread.id})).await;
    assert_eq!(agent(&two), CODEX, "the Thread's");
    let named = json!({"thread": thread.id, "agent": "claude-code"});
    let three = started(&mut w, "three", named).await;
    assert_eq!(agent(&three), CLAUDE, "the Task's own");
    let four = started(&mut w, "four", json!({"thread": thread.id})).await;
    assert_eq!(agent(&four), CODEX, "one Task does not change the Thread");
    let plain = started(&mut w, "plain", json!({})).await;
    assert_eq!(agent(&plain), CLAUDE, "a new Thread: the Workspace's");
    assert_eq!(w.host.threads().unwrap().list()[0].agent, None);

    // Each runs again on the agent it started with, whatever its Thread says.
    for t in [&one, &three] {
        let exit = muxa_backend::Exit {
            reason: "exited".into(),
            code: Some(1),
            signal: None,
        };
        w.backend.end(&t.id, exit).unwrap();
        let again = w.host.restart(t, None).await.unwrap();
        assert_eq!(
            (again.agent.as_deref(), again.subscription.as_deref()),
            (Some(agent(t).0), Some(agent(t).1))
        );
    }
}

#[tokio::test]
async fn a_pick_stays_when_its_login_is_full_and_no_pick_falls_back() {
    let fallback = "[workspace.agent]\nfallback = \"codex\"\nfallback_command = \"codex -m big\"\n";
    let mut w = world("agent-full", BOTH, fallback).await;
    full(&w, "work");
    let plain = started(&mut w, "plain", json!({})).await;
    assert_eq!(agent(&plain), CODEX);
    assert!(plain.labels.contains_key("muxa.fallback"));
    let stays = started(&mut w, "stays", json!({"agent": "claude-code"})).await;
    assert_eq!(agent(&stays), CLAUDE);

    full(&w, "gpt");
    let codex = started(&mut w, "codex", json!({"agent": "codex"})).await;
    assert_eq!(agent(&codex), CODEX);
    assert!(!codex.labels.contains_key("muxa.fallback"), "a choice");
    let spec = muxa_server::TaskSpec {
        agent: Some("codex".into()),
        ..super::resume_tests::existing(&dir(&codex))
    };
    let line = w.host.prepare(&spec).await.unwrap().argv.remove(2);
    assert!(line.starts_with("codex -m big "), "its command: {line}");
}

#[tokio::test]
async fn a_codex_workspace_starts_a_task_on_claude() {
    let codex = "[workspace.agent]\ncommand = \"codex\"\n";
    let mut w = world("agent-reverse", BOTH, codex).await;
    let plain = started(&mut w, "plain", json!({})).await;
    assert_eq!(agent(&plain), CODEX);
    let chrome = json!({"agent": "claude-code", "chrome": true, "plan": true});
    let claude = started(&mut w, "claude", chrome).await;
    assert_eq!(agent(&claude), CLAUDE);
    assert_eq!(claude.labels["muxa.chrome"], "on");
}

#[tokio::test]
async fn an_agent_that_cannot_start_is_refused_before_anything_is_made() {
    let mut w = world("agent-refused", "\"work\"", "").await;
    let refused = start(&mut w, "no-login", json!({"agent": "codex"})).await;
    assert_eq!(refused["code"], "bad-request", "{refused}");
    let why = refused["message"].as_str().unwrap().to_owned();
    assert!(why.contains("has no Codex login"), "{why}");
    let unknown = start(&mut w, "unknown", json!({"agent": "aider"})).await;
    assert_eq!(unknown["code"], "bad-request");
    let list = json!({"type": "workspaces", "id": 2});
    let list = request(&mut w.client, list).await;
    assert_eq!(
        list["workspaces"][0]["agents"],
        json!([{"agent": "claude-code"}, {"agent": "codex", "why": why}]),
        "the picker says the same"
    );

    let config = w.f.base.join("workspaces.toml");
    let text = std::fs::read_to_string(&config).unwrap();
    std::fs::write(&config, text.replace("[\"work\"]", "[\"work\", \"gpt\"]")).unwrap();
    let chrome = json!({"agent": "codex", "chrome": true});
    let chrome = start(&mut w, "chrome", chrome).await;
    assert!(
        chrome["message"]
            .as_str()
            .unwrap()
            .contains("Claude Code only"),
        "{chrome}"
    );

    assert!(w.host.threads().unwrap().list().is_empty());
    let branches = std::process::Command::new("git")
        .arg("-C")
        .arg(w.f.root.join("app"))
        .args(["branch", "--format=%(refname:short)"])
        .output()
        .unwrap();
    let branches = String::from_utf8(branches.stdout).unwrap();
    assert_eq!(branches.lines().count(), 1, "no place was made: {branches}");
}

fn step(id: &str, agent: Option<&str>) -> Value {
    let mut s = json!({"id": id, "title": format!("Step {id}"), "goal": "Do it.",
        "place": {"kind": "branch", "repo": "app", "branch": format!("feat/{id}")}});
    if let Some(a) = agent {
        s["agent"] = json!(a);
    }
    s
}

/// Runs the approved plans until `count` steps have a Task.
async fn steps(w: &World, count: usize) -> Vec<TerminalInfo> {
    let (b, h, i) = (w.backend.clone(), w.host.clone(), w.inbox.clone());
    let pace = muxa_server::plan_runner::Pace::default();
    tokio::spawn(async move { muxa_server::plan_runner::watch(&b, &h, &i, pace).await });
    for _ in 0..400 {
        let mut all = muxa_backend::SessionBackend::list(&w.backend)
            .await
            .unwrap();
        all.retain(|t| t.labels["muxa.title"].starts_with("Step"));
        if all.len() == count {
            return all;
        }
        tokio::time::sleep(std::time::Duration::from_millis(25)).await;
    }
    panic!("not {count} steps started");
}

/// ADR 0136 and 0137 together, in `start-task` and in a step of a plan.
#[tokio::test]
async fn a_task_gets_its_files_and_its_agent_together() {
    let mut w = world("agent-files", BOTH, "").await;
    let spec = w.image("spec.pdf", b"%PDF").await;
    let sent = json!({"type": "workspace-message", "id": 1, "workspace": "w",
        "text": "Build this with Codex.", "images": [&spec]});
    let sent = request(&mut w.client, sent).await;
    let bot = w.terminal(&sent).await;
    let file = format!(".muxa/uploads/{spec}");
    let mut planned = step("api", Some("codex"));
    planned["images"] = json!([&file]);
    let out = json!({"actions": [
        {"op": "start-task", "title": "Fix", "goal": "Do it.", "agent": "codex", "images": [&file],
         "place": {"kind": "branch", "repo": "app", "branch": "fix"}},
        {"op": "plan", "title": "Passkeys", "steps": [planned]}]});
    let ran = w.acts(&bot, out, 2).await;
    assert!(ran.iter().all(|a| a.error.is_none()), "{ran:?}");
    let id = muxa_backend::TerminalId::new(ran[0].terminal.clone().unwrap());
    let task = muxa_backend::SessionBackend::get(&w.backend, &id)
        .await
        .unwrap();

    let threads = w.host.threads().unwrap().list();
    let plan = threads.iter().find(|t| t.plan.is_some()).unwrap();
    let approve = json!({"type": "plan-approve", "id": 5, "thread": plan.id, "revision": 1});
    assert_eq!(request(&mut w.client, approve).await["type"], "reply");
    let started = steps(&w, 1).await.remove(0);
    for t in [&task, &started] {
        assert_eq!(agent(t), CODEX);
        assert_eq!(std::fs::read(dir(t).join(&file)).unwrap(), b"%PDF");
        assert!(text(&dir(t), "TASK.md").contains(&format!("File: {file}")));
    }
}

#[tokio::test]
async fn the_workspace_bot_names_the_agent_of_a_task_and_of_a_plans_steps() {
    let mut w = world("agent-bot", BOTH, "").await;
    let sent = w.say("Fix the login with Codex.", None).await;
    let bot = w.terminal(&sent).await;
    assert!(text(&dir(&bot), "TASK.md").contains("\"agent\": \"codex\""));
    let out = json!({"actions": [{"op": "start-task", "title": "Fix", "goal": "Do it.",
        "place": {"kind": "branch", "repo": "app", "branch": "fix"}, "agent": "codex"}]});
    let ran = w.acts(&bot, out, 1).await;
    assert_eq!(ran[0].error, None, "{ran:?}");
    let id = muxa_backend::TerminalId::new(ran[0].terminal.clone().unwrap());
    let task = muxa_backend::SessionBackend::get(&w.backend, &id)
        .await
        .unwrap();
    assert_eq!(agent(&task), CODEX);

    w.say("Now the passkeys, the button with Claude.", None)
        .await;
    let turn: Value = serde_json::from_str(&text(&dir(&bot), "turn.json")).unwrap();
    assert_eq!(turn["threads"][0]["agent"], "codex");
    assert_eq!(turn["threads"][0]["tasks"][0]["agent"], "codex");
    assert_eq!(turn["agents"][1], json!({"agent": "codex"}));
    assert!(turn["agent_rule"].as_str().unwrap().contains("plan"));

    let out = json!({"actions": [{"op": "plan", "title": "Passkeys", "agent": "codex",
        "steps": [step("api", None), step("ui", Some("claude-code"))]}]});
    let ran = w.acts(&bot, out, 2).await;
    assert_eq!(ran[1].error, None, "{ran:?}");
    let thread = w.host.threads().unwrap().list().remove(0);
    assert_eq!(thread.agent.as_deref(), Some("codex"));
    let approve = json!({"type": "plan-approve", "id": 5, "thread": thread.id, "revision": 1});
    assert_eq!(request(&mut w.client, approve).await["type"], "reply");
    let tasks = steps(&w, 2).await;
    let mut on: Vec<_> = tasks.iter().map(|t| agent(t).0).collect();
    on.sort_unstable();
    assert_eq!(on, ["claude-code", "codex"]);
}

#[tokio::test]
async fn a_plan_with_an_agent_that_cannot_start_never_reaches_the_user() {
    let mut w = world("agent-bot-refused", "\"work\"", "").await;
    let sent = w.say("Do it with Codex.", None).await;
    let bot = w.terminal(&sent).await;
    let out = json!({"actions": [
        {"op": "plan", "title": "P", "steps": [step("api", Some("codex"))]}]});
    let ran = w.acts(&bot, out, 1).await;
    let why = ran[0].error.clone().unwrap();
    assert!(why.starts_with("step api: ") && why.contains("no Codex login"));
    assert!(w.host.threads().unwrap().list().is_empty());
}
