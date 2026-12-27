//! `thread-done` (ADR 0131) on the fake backend and a real repo: the agents
//! end, the merged worktrees go, and nothing changes before the user agrees.

use std::path::PathBuf;
use std::sync::Arc;

use muxa_backend::fake::FakeBackend;
use muxa_backend::{SessionBackend, TerminalId};
use muxa_server::{Host, Inbox};
use serde_json::{Value, json};
use tokio::io::DuplexStream;

use super::super::adopt::tests::{git, repo};
use super::BridgeHost;
use super::resume_tests::{Fixture, connect, request};

struct World {
    /// Removed when it drops.
    _f: Fixture,
    app: PathBuf,
    host: BridgeHost,
    backend: FakeBackend,
    client: DuplexStream,
}

impl World {
    async fn new(name: &str) -> Self {
        let f = Fixture::new(name);
        let app = f.root.join("app");
        repo(&app);
        let (backend, host) = (FakeBackend::new(), f.host(None));
        let client = connect(host.clone(), Arc::new(Inbox::memory()), backend.clone()).await;
        World {
            _f: f,
            app,
            host,
            backend,
            client,
        }
    }

    /// A Task in the Thread `th1` whose agent ended its turn; its working place.
    async fn task(&mut self, title: &str, place: Value) -> PathBuf {
        let thread = self.host.threads().unwrap().get("th1").map(|_| "th1");
        let msg = json!({"type": "start-task", "id": 1, "workspace": "w", "title": title,
                         "places": [place], "thread": thread});
        let started = request(&mut self.client, msg).await;
        let id = started["terminal"]["id"]
            .as_str()
            .unwrap_or_else(|| panic!("{started}"));
        self.backend.set_status(&TerminalId::new(id), "done");
        PathBuf::from(started["terminal"]["labels"]["muxa.dir"].as_str().unwrap())
    }

    async fn branch(&mut self, name: &str) -> PathBuf {
        let place = json!({"kind": "branch", "repo": self.app, "branch": name});
        self.task(name, place).await
    }

    async fn done(&mut self, worktree: &str) -> Value {
        let msg = json!({"type": "thread-done", "id": 2, "thread": "th1", "done": true,
                         "worktree": worktree});
        request(&mut self.client, msg).await
    }

    fn is_done(&self) -> bool {
        self.host.threads().unwrap().list()[0].done
    }
}

#[tokio::test]
async fn a_done_thread_removes_merged_worktrees_and_keeps_folders_and_checkouts() {
    let mut w = World::new("done-clean").await;
    let (one, two) = (w.branch("one").await, w.branch("two").await);
    std::fs::write(two.join("two.rs"), "new\n").unwrap();
    git(&two, &["add", "."]);
    git(&two, &["commit", "-q", "-m", "two"]);
    let app = w.app.clone();
    git(&app, &["merge", "-q", "two"]);
    let folder = w.task("notes", json!({"kind": "folder"})).await;
    std::fs::write(folder.join("notes.md"), "keep\n").unwrap();
    let read = w.task("audit", json!({"kind": "read", "repo": app})).await;
    let checkout = w
        .task("direct", json!({"kind": "checkout", "repo": app}))
        .await;
    std::fs::write(app.join("draft.md"), "keep\n").unwrap();

    let done = w.done("remove").await;
    assert_eq!(done["type"], "reply", "{done}");
    assert!(w.is_done());
    assert!(w.backend.list().await.unwrap().is_empty(), "agents ended");
    assert!(!one.exists() && !two.exists(), "merged worktrees go");
    assert!(folder.join("notes.md").is_file() && read.is_dir());
    assert_eq!(checkout, app);
    assert!(app.join("draft.md").is_file() && app.join("two.rs").is_file());
}

#[tokio::test]
async fn a_thread_with_uncommitted_and_unmerged_work_closes_only_with_force() {
    let mut w = World::new("done-dirty").await;
    let clean = w.branch("clean").await;
    let dirty = w.branch("dirty").await;
    std::fs::write(dirty.join("draft.rs"), "new\n").unwrap();
    let ahead = w.branch("ahead").await;
    std::fs::write(ahead.join("ahead.rs"), "new\n").unwrap();
    git(&ahead, &["add", "."]);
    git(&ahead, &["commit", "-q", "-m", "ahead"]);

    let refused = w.done("remove").await;
    assert_eq!(refused["code"], "would-lose-work", "{refused}");
    let message = refused["message"].as_str().unwrap();
    let lines: Vec<&str> = message.lines().collect();
    assert_eq!(lines.len(), 2, "{message}");
    assert!(lines[0].starts_with("\"dirty\": dirty has uncommitted changes in "));
    assert_eq!(
        lines[1],
        "\"ahead\": ahead has commits that are not in main"
    );
    assert!(clean.is_dir() && dirty.join("draft.rs").is_file() && ahead.is_dir());
    assert_eq!(w.backend.list().await.unwrap().len(), 3, "nothing ended");
    assert!(!w.is_done());

    let forced = w.done("force").await;
    assert_eq!(forced["type"], "reply", "{forced}");
    assert!(!clean.exists() && !dirty.exists() && !ahead.exists());
    assert!(w.backend.list().await.unwrap().is_empty());
    assert!(w.is_done());
}
