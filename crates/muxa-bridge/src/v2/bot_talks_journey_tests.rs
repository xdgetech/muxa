//! Where the user's messages to the Workspace Bot stand (ADR 0141), from the
//! message to the answer the user opened, on the fake backend.

use std::sync::Arc;
use std::time::Duration;

use muxa_backend::{Exit, TerminalInfo};
use muxa_server::Host;
use serde_json::{Value, json};

use super::super::agent_choice::tests::program;
use super::resume_tests::{connect, request};
use super::workspace_journey_tests::World;

/// Workspace `w` with the Projects Shop and Tax, and no Thread. `agent` goes
/// into its settings.
async fn world(name: &str, agent: &str) -> World {
    let w = World::new(name).await;
    let file = w.f.base.join("workspaces.toml");
    let text = std::fs::read_to_string(&file).unwrap();
    let projects = "[[workspace.project]]\nname = \"Shop\"\nrepos = [\"app\"]\n\
                    [[workspace.project]]\nname = \"Tax\"\n";
    std::fs::write(&file, format!("{text}{agent}{projects}")).unwrap();
    w
}

async fn say(w: &mut World, project: Option<&str>, thread: Option<&str>) -> TerminalInfo {
    let msg = json!({"type": "workspace-message", "id": 1, "workspace": "w",
                     "text": "What is next?", "project": project, "thread": thread});
    let sent = request(&mut w.client, msg).await;
    w.terminal(&sent).await
}

async fn talks(w: &mut World) -> Vec<Value> {
    let reply = request(&mut w.client, json!({"type": "workspace-bots", "id": 2})).await;
    let bots = reply["bots"].as_array().unwrap();
    let talks = |b: &Value| b["talks"].as_array().cloned().unwrap_or_default();
    bots.iter().flat_map(talks).collect()
}

/// Waits until the clients see exactly `want`.
async fn shows(w: &mut World, want: Value) {
    let want = want.as_array().unwrap();
    for _ in 0..400 {
        if talks(w).await == *want {
            return;
        }
        tokio::time::sleep(Duration::from_millis(25)).await;
    }
    panic!("not {want:?}: {:?}", talks(w).await);
}

/// The whole way of one message, whichever agent the Bot runs on. Its callers
/// box it: unboxed, a debug build needs more than a test's stack.
async fn answered_and_read(w: &mut World, app: &str) {
    let bot = say(w, Some("Shop"), None).await;
    assert_eq!(bot.labels["muxa.agent"], app);
    assert!(w.host.threads().unwrap().list().is_empty(), "no Thread");
    shows(w, json!([{"project": "Shop", "state": "working"}])).await;
    // Codex reports `idle` before its first turn.
    for state in ["idle", "working"] {
        w.backend.report(&bot.id, state, app);
        shows(w, json!([{"project": "Shop", "state": "working"}])).await;
    }
    w.backend.report(&bot.id, "blocked", app);
    shows(w, json!([{"project": "Shop", "state": "waiting"}])).await;
    w.backend.report(&bot.id, "working", app);
    w.backend.report(&bot.id, "done", app);
    shows(w, json!([{"project": "Shop", "state": "unread"}])).await;

    let read =
        |project| json!({"type": "workspace-read", "id": 3, "workspace": "w", "project": project});
    request(&mut w.client, read("Tax")).await;
    shows(w, json!([{"project": "Shop", "state": "unread"}])).await;
    request(&mut w.client, read("Shop")).await;
    shows(w, json!([])).await;
}

#[tokio::test]
async fn a_message_marks_its_project_until_the_answer_is_read() {
    let mut w = world("talks-claude", "").await;
    Box::pin(answered_and_read(&mut w, "claude-code")).await;
}

#[tokio::test]
async fn a_bot_on_codex_marks_the_same() {
    let mut w = world("talks-codex", "[workspace.agent]\ncommand = \"codex\"\n").await;
    program(&w.f.base.join("bin"), "codex");
    Box::pin(answered_and_read(&mut w, "codex")).await;
}

#[tokio::test]
async fn each_message_keeps_its_own_place() {
    let mut w = world("talks-places", "").await;
    let bot = say(&mut w, Some("Shop"), None).await;
    w.backend.set_status(&bot.id, "working");
    shows(&mut w, json!([{"project": "Shop", "state": "working"}])).await;
    say(&mut w, Some("Tax"), None).await;
    say(&mut w, None, None).await;
    let three = json!([{"project": "Shop", "state": "working"},
                       {"project": "Tax", "state": "queued"}, {"state": "queued"}]);
    shows(&mut w, three).await;
    w.backend.set_status(&bot.id, "done");
    w.backend.set_status(&bot.id, "working");
    let next = json!([{"project": "Tax", "state": "working"}, {"state": "queued"},
                      {"project": "Shop", "state": "unread"}]);
    shows(&mut w, next).await;

    // The agent ends: what it did not answer has no mark.
    let exit = Exit {
        reason: "exited".into(),
        code: Some(1),
        signal: None,
    };
    w.backend.end(&bot.id, exit).unwrap();
    shows(&mut w, json!([{"project": "Shop", "state": "unread"}])).await;
    say(&mut w, Some("Tax"), None).await;
    let again = json!([{"project": "Tax", "state": "working"},
                       {"project": "Shop", "state": "unread"}]);
    shows(&mut w, again).await;
}

#[tokio::test]
async fn a_message_about_a_thread_marks_the_thread() {
    let mut w = world("talks-thread", "").await;
    let start = json!({"type": "start-task", "id": 1, "workspace": "w", "title": "Cart",
        "goal": "Do it.", "places": [{"kind": "branch", "repo": "app", "branch": "cart"}]});
    request(&mut w.client, start).await;
    let thread = w.host.threads().unwrap().list()[0].id.clone();
    say(&mut w, Some("Tax"), Some(&thread)).await;
    shows(&mut w, json!([{"thread": thread, "state": "working"}])).await;
}

/// The apps show an action in the Project it belongs to, a refused one too.
#[tokio::test]
async fn a_refused_action_says_where_the_user_wrote() {
    let mut w = world("talks-actions", "").await;
    let start = |repo: &str, thread: Option<&str>| {
        let branch = format!("cart-{}", thread.unwrap_or("new"));
        json!({"actions": [{"op": "start-task", "title": "Cart", "goal": "Do it.",
            "place": {"kind": "branch", "repo": repo, "branch": branch}, "thread": thread}]})
    };
    let bot = say(&mut w, Some("Tax"), None).await;
    let ran = w.acts(&bot, start("gone", None), 1).await;
    assert!(ran[0].error.is_some());
    assert_eq!(
        (ran[0].thread.as_deref(), ran[0].project.as_deref()),
        (None, Some("Tax"))
    );

    // The same turn: the Bot corrects it. The Thread says the rest.
    let ran = w.acts(&bot, start("app", None), 2).await;
    let thread = ran[1].thread.clone();
    assert!(thread.is_some() && ran[1].error.is_none(), "{ran:?}");
    assert_eq!(ran[1].project, None);

    say(&mut w, None, thread.as_deref()).await;
    let ran = w.acts(&bot, start("gone", None), 3).await;
    assert!(ran[2].error.is_some());
    assert_eq!(ran[2].thread, thread, "the one the user picked");
    let ran = w.acts(&bot, start("gone", Some("th-none")), 4).await;
    assert_eq!(ran[3].thread, thread, "not one that does not exist");

    // No message to answer: nobody knows the place.
    let ran = w.acts(&bot, start("app", thread.as_deref()), 5).await;
    assert_eq!(ran[4].error, None);
    let ran = w.acts(&bot, start("app", None), 6).await;
    assert!(ran[5].error.is_some());
    assert_eq!((&ran[5].thread, &ran[5].project), (&None, &None));
}

#[tokio::test]
async fn a_refused_message_leaves_no_mark() {
    let mut w = world("talks-refused", "").await;
    let bot = say(&mut w, None, None).await;
    w.backend.set_status(&bot.id, "working");
    w.backend.set_status(&bot.id, "done");
    shows(&mut w, json!([{"state": "unread"}])).await;
    w.backend.set_status(&bot.id, "blocked");
    let msg = json!({"type": "workspace-message", "id": 1, "workspace": "w",
                     "text": "And?", "project": "Shop"});
    let refused = request(&mut w.client, msg).await;
    assert_eq!(refused["code"], "conflict", "{refused}");
    shows(&mut w, json!([{"state": "unread"}])).await;
}

/// The new host does not know whose turn runs, so it marks no Project.
#[tokio::test]
async fn a_restarted_host_marks_only_what_it_saw() {
    let mut w = world("talks-restart", "").await;
    let bot = say(&mut w, Some("Shop"), None).await;
    w.backend.set_status(&bot.id, "working");

    w.host = w.f.host(None);
    let (h, b) = (w.host.clone(), w.backend.clone());
    tokio::spawn(async move { muxa_server::bot_talks::watch(&b, &h).await });
    w.client = connect(w.host.clone(), Arc::clone(&w.inbox), w.backend.clone()).await;
    shows(&mut w, json!([])).await;
    say(&mut w, Some("Tax"), None).await;
    shows(&mut w, json!([{"project": "Tax", "state": "queued"}])).await;
    // Shop's turn ends, and Tax's begins.
    w.backend.set_status(&bot.id, "done");
    w.backend.set_status(&bot.id, "working");
    shows(&mut w, json!([{"project": "Tax", "state": "working"}])).await;
}
