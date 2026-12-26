//! Projects (ADR 0126) on the fake backend: a Thread gets its repo's
//! Project, its agents get that Project's memory only, and the Workspace Bot
//! proposes a Project the user applies.

use std::path::PathBuf;

use muxa_backend::TerminalInfo;
use muxa_server::Host;
use serde_json::{Value, json};

use super::super::adopt::tests::git;
use super::resume_tests::request;
use super::workspace_journey_tests::{World, dir, text};

/// Workspace `w` with the Projects Shop (repo `app`) and Tax, and a Library.
async fn world(name: &str) -> World {
    let w = World::new(name).await;
    let base = &w.f.base;
    std::fs::create_dir_all(base.join("lib")).unwrap();
    let file = base.join("workspaces.toml");
    let text = std::fs::read_to_string(&file).unwrap();
    let text = format!(
        "[library]\npath = \"{}\"\n{text}\
         [[workspace.project]]\nname = \"Shop\"\nrepos = [\"app\"]\n\
         [[workspace.project]]\nname = \"Tax\"\ndescription = \"Invoices\"\n",
        base.join("lib").display()
    );
    std::fs::write(file, text).unwrap();
    w
}

fn memory(w: &World, project: &str) -> PathBuf {
    let ws = w.f.base.join("lib/workspaces/w");
    match project {
        "" => ws.join("memory"),
        p => ws.join("projects").join(p).join("memory"),
    }
}

/// Where the agent in `t`'s place keeps its memory.
fn told_memory(t: &TerminalInfo) -> String {
    let muxa = dir(t).join(".muxa");
    std::fs::read_dir(muxa)
        .unwrap()
        .filter_map(|e| std::fs::read(e.unwrap().path()).ok())
        .filter_map(|b| serde_json::from_slice::<Value>(&b).ok())
        .find_map(|v| Some(v.get("autoMemoryDirectory")?.as_str()?.to_owned()))
        .unwrap()
}

fn start(title: &str, place: Value) -> Value {
    json!({"type": "start-task", "id": 1, "workspace": "w", "title": title,
           "goal": "Do it.", "places": [place]})
}

fn branch(name: &str) -> Value {
    json!({"kind": "branch", "repo": "app", "branch": name})
}

#[tokio::test]
async fn a_thread_keeps_its_project_and_its_tasks_get_that_memory() {
    let mut w = world("project-memory").await;
    let one = request(&mut w.client, start("Cart", branch("cart"))).await;
    let agent = w.terminal(&one).await;
    let thread = w.host.threads().unwrap().list()[0].clone();
    assert_eq!(thread.project.as_deref(), Some("Shop"));
    assert_eq!(told_memory(&agent), memory(&w, "Shop").to_str().unwrap());

    // No repo: the request names the Project, or there is none.
    let mut tax = start("Invoices", json!({"kind": "folder"}));
    tax["project"] = json!("Tax");
    let tax = request(&mut w.client, tax).await;
    let tax = w.terminal(&tax).await;
    assert_eq!(told_memory(&tax), memory(&w, "Tax").to_str().unwrap());
    let none = request(&mut w.client, start("Note", json!({"kind": "folder"}))).await;
    let none = w.terminal(&none).await;
    assert_eq!(told_memory(&none), memory(&w, "").to_str().unwrap());
    let mut gone = start("X", json!({"kind": "folder"}));
    gone["project"] = json!("Gone");
    let gone = request(&mut w.client, gone).await;
    assert_eq!(gone["code"], "bad-request", "{gone}");

    // Moved: the next Task of the Thread follows it, and reads its past.
    let wrong = json!({"type": "thread-project", "id": 2, "thread": thread.id, "project": "Gone"});
    assert_eq!(request(&mut w.client, wrong).await["code"], "bad-request");
    let moved = json!({"type": "thread-project", "id": 3, "thread": thread.id, "project": "Tax"});
    let moved = request(&mut w.client, moved).await;
    assert_eq!(moved["type"], "reply", "{moved}");
    let mut next = start("More", branch("more"));
    next["thread"] = json!(thread.id);
    let next = request(&mut w.client, next).await;
    let next = w.terminal(&next).await;
    assert_eq!(told_memory(&next), memory(&w, "Tax").to_str().unwrap());
    let brief = text(&dir(&next), "TASK.md");
    assert!(brief.contains("## Before this Task"), "{brief}");
    assert!(brief.contains("Thread: Cart"), "{brief}");

    // The first agent runs again: it follows the Thread too.
    let exit = muxa_backend::Exit {
        reason: "exited".into(),
        code: Some(1),
        signal: None,
    };
    w.backend.end(&agent.id, exit).unwrap();
    let again = w.host.restart(&agent, None).await.unwrap();
    assert_eq!(again.dir, dir(&agent));
    assert_eq!(told_memory(&agent), memory(&w, "Tax").to_str().unwrap());
}

#[tokio::test]
async fn the_bot_knows_the_projects_and_proposes_one() {
    let mut w = world("project-bot").await;
    git(&w.f.root.join("app"), &["branch", "taken"]);
    std::fs::create_dir_all(memory(&w, "Tax")).unwrap();
    std::fs::write(memory(&w, "Tax").join("MEMORY.md"), "- SECRET OF TAX\n").unwrap();
    let sent = w.say("Start the accounting work.", None).await;
    let bot = w.terminal(&sent).await;
    let turn = text(&dir(&bot), "turn.json");
    assert!(!turn.contains("SECRET OF TAX"));
    let turn: Value = serde_json::from_str(&turn).unwrap();
    assert_eq!(turn["projects"][0]["name"], "Shop");
    assert_eq!(turn["projects"][0]["memory"], Value::Null);
    assert!(
        turn["projects"][1]["memory"]
            .as_str()
            .unwrap()
            .ends_with("projects/Tax/memory/MEMORY.md")
    );

    let propose = |op: Value| {
        json!({"proposal": {"summary": "Books", "ops": [op]}, "actions": [
        {"op": "start-task", "title": "Read", "goal": "Look.", "project": "Tax",
         "place": {"kind": "read", "repo": "app"}}]})
    };
    // Only Projects, with repos of the Workspace; a refused output runs nothing.
    let add = |repo: Value| {
        json!({"op": "project-add", "workspace": "w",
               "project": {"name": "Books", "description": "Monthly", "repos": repo}})
    };
    let bad = [
        json!({"op": "workspace-remove", "workspace": "w"}),
        add(json!(["nope"])),
        add(json!(["app"])),
    ];
    for op in bad {
        assert!(w.acts(&bot, propose(op), 0).await.is_empty());
        let check = text(&dir(&bot), "CHECK.md");
        assert!(check.contains("refused:"), "{check}");
    }
    let ran = w.acts(&bot, propose(add(json!([]))), 1).await;
    assert_eq!(ran[0].error, None, "{ran:?}");
    let threads = w.host.threads().unwrap().list();
    assert_eq!(threads[0].project.as_deref(), Some("Tax"));

    let item = w.inbox.view().items[0].clone();
    assert_eq!(item.title, "Workspace Bot proposes: Books");
    let note = item.note.unwrap();
    assert_eq!(note, "- Add Project Books: Monthly; no repo\n");
    let apply = json!({"type": "inbox-apply", "id": 4, "item": item.id});
    let applied = request(&mut w.client, apply).await;
    assert_eq!(applied["type"], "reply", "{applied}");
    let list = request(&mut w.client, json!({"type": "workspaces", "id": 5})).await;
    assert_eq!(list["workspaces"][0]["projects"][2]["name"], "Books");
}
