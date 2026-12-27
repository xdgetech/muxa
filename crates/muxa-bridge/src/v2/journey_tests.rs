//! A bug fix followed only from the Inbox (ADR 0120 to 0122): Start Task, a
//! question, a review, a change asked after the agent ended, and Approve. It
//! runs the server and the host on the fake backend and a real repo.

use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Duration;

use muxa_backend::fake::FakeBackend;
use muxa_backend::{Exit, SessionBackend, TerminalId, TerminalInfo};
use muxa_protocol::v2::{InboxItem, ItemKind};
use muxa_server::{Inbox, Sessions, watch_tasks};
use serde_json::json;

use super::super::adopt::tests::{git, repo};
use super::super::review_file;
use super::resume_tests::{Fixture, connect, request};

/// The Inbox once it has `count` items.
async fn items(inbox: &Inbox, count: usize) -> Vec<InboxItem> {
    for _ in 0..200 {
        let items = inbox.view().items;
        if items.len() == count {
            return items;
        }
        tokio::time::sleep(Duration::from_millis(25)).await;
    }
    panic!("not {count} items: {:?}", inbox.view().items);
}

async fn only(inbox: &Inbox) -> InboxItem {
    items(inbox, 1).await.remove(0)
}

async fn agent(backend: &FakeBackend, id: &str) -> TerminalInfo {
    backend.get(&TerminalId::new(id)).await.unwrap()
}

/// What the agent's instructions ask for when the work is ready.
fn ask_review(dir: &Path, summary: &str) {
    let review = json!({"summary": summary, "files": ["login.rs", "shots/after.png"]});
    std::fs::write(dir.join(".muxa/review.json"), review.to_string()).unwrap();
}

#[tokio::test]
async fn a_task_is_followed_from_start_to_approve_in_the_inbox() {
    let f = Fixture::new("journey");
    let app = f.root.join("app");
    repo(&app);
    std::fs::write(app.join(".git/info/exclude"), "shots/\n").unwrap();
    let (inbox, backend) = (Arc::new(Inbox::memory()), FakeBackend::new());
    let (i, b) = (Arc::clone(&inbox), backend.clone());
    tokio::spawn(async move { watch_tasks(&b, &i, &Sessions::new(), None).await });
    let host = f.host(None);
    let (i, t, b) = (Arc::clone(&inbox), host.all_threads(), backend.clone());
    let c = host.output_copies();
    tokio::spawn(async move { review_file::watch(&i, &t, &c, &b).await });
    let (h, i, b) = (host.clone(), Arc::clone(&inbox), backend.clone());
    tokio::spawn(async move { muxa_server::threads::watch(&b, &h, &i).await });
    let mut c = connect(host, Arc::clone(&inbox), backend.clone()).await;

    let started = request(
        &mut c,
        json!({"type": "start-task", "id": 1, "workspace": "w", "title": "Fix login",
               "goal": "The login fails after an hour.",
               "places": [{"kind": "branch", "repo": app, "branch": "fix-login"}]}),
    )
    .await;
    let first = started["terminal"]["id"]
        .as_str()
        .unwrap_or_else(|| panic!("{started}"))
        .to_owned();
    let tree = PathBuf::from(started["terminal"]["labels"]["muxa.dir"].as_str().unwrap());

    // The agent asks, the user picks, and the item goes.
    let id = TerminalId::new(first.clone());
    backend.set_status(&id, "blocked");
    let blocked = only(&inbox).await;
    assert!(blocked.waiting && blocked.terminal.as_deref() == Some(&first));
    backend.set_status(&id, "working");
    items(&inbox, 0).await;

    // The agent finishes and asks for a review, then its terminal ends.
    std::fs::write(tree.join("login.rs"), "refresh();\n").unwrap();
    ask_review(&tree, "The session is refreshed.");
    backend.set_status(&id, "done");
    let review = only(&inbox).await;
    assert_eq!(review.kind, ItemKind::Review);
    assert_eq!(review.note.as_deref(), Some("The session is refreshed."));
    assert_eq!(review.files, ["login.rs", "shots/after.png"]);
    let exit = Exit {
        reason: "exited".into(),
        code: Some(0),
        signal: None,
    };
    backend.end(&id, exit).unwrap();

    // The user asks for a change; an agent runs again in the same place.
    let changed = request(
        &mut c,
        json!({"type": "inbox-request-changes", "id": 2, "item": review.id,
               "comment": "Add a test for it."}),
    )
    .await;
    assert_eq!(changed["type"], "reply", "{changed}");
    assert!(inbox.view().items.is_empty());
    let brief = std::fs::read_to_string(tree.join(".muxa/TASK.md")).unwrap();
    assert!(brief.contains("The login fails after an hour."));
    assert!(brief.ends_with("## Reply from the user\n\nAdd a test for it.\n"));
    let live: Vec<TerminalInfo> = backend.list().await.unwrap();
    assert_eq!(live.len(), 1, "the ended terminal is gone");
    let second = live[0].id.clone();
    assert!(live[0].live && second.as_str() != first);
    assert_eq!(live[0].labels["muxa.dir"], tree.to_string_lossy());

    // The second round is a new item, and Approve closes the Task.
    std::fs::write(tree.join("test.rs"), "#[test]\n").unwrap();
    git(&tree, &["add", "."]);
    let commit = [
        "-c",
        "user.name=t",
        "-c",
        "user.email=t@t",
        "commit",
        "-qm",
        "fix",
    ];
    git(&tree, &commit);
    std::fs::create_dir(tree.join("shots")).unwrap();
    std::fs::write(tree.join("shots/after.png"), [1, 0, 2]).unwrap();
    ask_review(&tree, "Added a test.");
    backend.set_status(&second, "done");
    let again = only(&inbox).await;
    assert_eq!(again.note.as_deref(), Some("Added a test."));
    let approve = json!({"type": "inbox-approve", "id": 3, "item": again.id});
    let unmerged = request(&mut c, approve.clone()).await;
    assert_eq!(unmerged["code"], "would-lose-work", "{unmerged}");
    assert!(agent(&backend, second.as_str()).await.live);
    git(&app, &["merge", "-q", "fix-login"]);
    let approved = request(&mut c, approve).await;
    assert_eq!(approved["type"], "reply", "{approved}");
    assert!(inbox.view().items.is_empty());
    assert!(backend.list().await.unwrap().is_empty());
    assert!(!tree.exists(), "the merged worktree is removed");

    // The Thread keeps what was said, also for the next daemon.
    let mut c = connect(f.host(None), inbox, backend).await;
    let list = request(&mut c, json!({"type": "threads", "id": 4})).await;
    assert_eq!(list["threads"].as_array().unwrap().len(), 1, "{list}");
    assert_eq!(list["threads"][0]["title"], "Fix login");
    assert_eq!(list["threads"][0]["done"], true);
    let thread = &list["threads"][0]["id"];
    let one = request(&mut c, json!({"type": "thread", "id": 5, "thread": thread})).await;
    let said: Vec<_> = one["log"]
        .as_array()
        .unwrap()
        .iter()
        .map(|e| (e["kind"].as_str().unwrap(), e["text"].as_str()))
        .collect();
    assert_eq!(
        said,
        [
            ("task", Some("The login fails after an hour.")),
            ("review", Some("The session is refreshed.")),
            ("reply", Some("Add a test for it.")),
            ("review", Some("Added a test.")),
            ("approved", None),
        ]
    );

    // The image that git ignores went with the worktree; its copy opens (ADR 0138).
    let open = json!({"type": "thread-output", "id": 6, "thread": thread,
                      "terminal": second.as_str(), "path": "shots/after.png"});
    let shot = request(&mut c, open).await;
    assert_eq!(shot["content"]["data"], "AQAC", "{shot}");
}
