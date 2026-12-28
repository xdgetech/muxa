use std::time::{Duration, Instant};

use muxa_backend::Launch;
use muxa_backend::fake::FakeBackend;
use muxa_protocol::v2::{InboxItem, TaskOutputs};
use muxa_server::threads::Started;
use serde_json::json;

use super::*;

struct Host {
    dir: PathBuf,
    inbox: Arc<Inbox>,
    backend: FakeBackend,
    threads: Arc<Threads>,
    copies: Arc<OutputCopies>,
}

impl Host {
    fn new(name: &str) -> Host {
        let dir = std::env::temp_dir().join(format!("muxa-review-{}-{name}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(dir.join(".muxa")).unwrap();
        let copies = Arc::new(OutputCopies::new(Some(&dir.join("state"))));
        Host {
            dir,
            threads: Arc::new(Threads::memory()),
            copies,
            inbox: Arc::new(Inbox::memory()),
            backend: FakeBackend::new(),
        }
    }

    async fn watch(&self) {
        let (inbox, backend) = (Arc::clone(&self.inbox), self.backend.clone());
        let (threads, copies) = (Arc::clone(&self.threads), Arc::clone(&self.copies));
        tokio::spawn(async move { watch(&inbox, &threads, &copies, &backend).await });
        tokio::time::sleep(Duration::from_millis(50)).await;
    }

    async fn agent(&self, bot: Option<&str>) -> TerminalId {
        let mut labels = Labels::from([
            (KIND.to_owned(), "task".to_owned()),
            (ROLE.to_owned(), "agent".to_owned()),
            (DIR.to_owned(), self.dir.display().to_string()),
            (WORKSPACE.to_owned(), "w".to_owned()),
        ]);
        if let Some(bot) = bot {
            labels.insert(BOT.to_owned(), bot.to_owned());
        }
        let launch = Launch {
            name: Some("fix".into()),
            labels,
            ..Launch::default()
        };
        let id = self.backend.run(&launch).await.unwrap().id;
        tokio::time::sleep(Duration::from_millis(50)).await;
        id
    }

    fn file(&self) -> PathBuf {
        self.dir.join(FILE)
    }

    fn unread(&self) -> PathBuf {
        self.dir.join(".muxa/review-unread.json")
    }

    fn write(&self, v: serde_json::Value) {
        std::fs::write(self.file(), v.to_string()).unwrap();
    }

    /// The agent ends a turn; the open items once the host took the file.
    async fn turn(&self, id: &TerminalId) -> Vec<InboxItem> {
        self.backend.set_status(id, "working");
        self.backend.set_status(id, "done");
        self.taken().await
    }

    /// The one item a turn with the review `v` leaves.
    async fn review(&self, id: &TerminalId, v: serde_json::Value) -> InboxItem {
        self.write(v);
        let mut items = self.turn(id).await;
        assert_eq!(items.len(), 1);
        items.remove(0)
    }

    /// A Task in a Thread whose first review named `a.md` and a page.
    async fn reviewed_task(&self) -> TerminalId {
        let id = self.agent(None).await;
        let terminal = self.backend.get(&id).await.unwrap();
        let started = Started {
            terminal: &terminal,
            thread: None,
            title: "Fix",
            goal: None,
            by_bot: false,
            step: None,
            project: None,
            agent: None,
            opened: None,
        };
        self.threads.started(&started).unwrap();
        std::fs::write(self.dir.join("a.md"), "first").unwrap();
        let first = json!({"summary": "First.", "files": ["a.md"],
            "links": ["https://example.com/1"]});
        self.record(&id, &self.review(&id, first).await);
        id
    }

    /// What `threads::watch` does with an open Review item.
    fn record(&self, id: &TerminalId, item: &InboxItem) {
        self.threads
            .reviewed(id.as_str(), &item.files, &item.links)
            .unwrap();
    }

    fn outputs(&self, id: &TerminalId) -> Option<TaskOutputs> {
        let thread = self.threads.of(id.as_str()).unwrap();
        let outputs = self.threads.get(&thread).unwrap().outputs;
        outputs.into_iter().find(|o| o.terminal == id.as_str())
    }

    async fn copy(&self, id: &TerminalId, rel: &str) -> Option<Vec<u8>> {
        let at = self.threads.output_place(id.as_str()).unwrap();
        self.copies.read(&at, rel).await.map(|f| f.bytes)
    }

    /// Waits until the host took the file, then returns the open items.
    async fn taken(&self) -> Vec<InboxItem> {
        let deadline = Instant::now() + Duration::from_secs(10);
        while std::fs::symlink_metadata(self.file()).is_ok() {
            assert!(Instant::now() < deadline, "the file stayed");
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
        self.inbox.view().items
    }

    /// The host leaves the file and the Inbox alone.
    async fn untouched(&self) {
        tokio::time::sleep(Duration::from_millis(200)).await;
        assert!(self.file().exists());
        assert!(self.inbox.view().items.is_empty());
    }
}

impl Drop for Host {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.dir);
    }
}

#[tokio::test]
async fn a_finished_turn_with_a_file_makes_one_review_item() {
    let h = Host::new("one");
    h.watch().await;
    let id = h.agent(None).await;
    h.write(json!({"summary": "Fixed the crash.", "files": ["src/a.rs"],
        "links": [{"url": "https://example.com/1", "title": "PR 1"}]}));
    h.backend.set_status(&id, "working");
    h.untouched().await;

    h.backend.set_status(&id, "done");
    let items = h.taken().await;
    assert_eq!(items.len(), 1);
    assert_eq!(items[0].kind, ItemKind::Review);
    assert_eq!(items[0].title, "Review fix");
    assert_eq!(items[0].workspace.as_deref(), Some("w"));
    assert_eq!(items[0].terminal.as_deref(), Some(id.as_str()));
    assert_eq!(items[0].links[0].url, "https://example.com/1");
    assert_eq!(items[0].note.as_deref(), Some("Fixed the crash."));
    assert_eq!(items[0].files, ["src/a.rs"]);
}

#[tokio::test]
async fn a_new_file_updates_the_open_item_and_reopens_after_done() {
    let h = Host::new("again");
    h.watch().await;
    let id = h.agent(None).await;
    h.write(json!({"summary": "First."}));
    h.backend.set_status(&id, "done");
    let first = h.taken().await[0].id.clone();

    h.write(json!({"summary": "Second."}));
    h.backend.set_status(&id, "working");
    h.backend.set_status(&id, "done");
    let items = h.taken().await;
    assert_eq!(items.len(), 1);
    assert_eq!(items[0].id, first);
    assert_eq!(items[0].note.as_deref(), Some("Second."));

    // The user asked for changes: the same summary is a new review.
    h.inbox.change(|b, _| b.done(&first)).unwrap();
    h.write(json!({"summary": "Second."}));
    h.backend.set_status(&id, "working");
    h.backend.set_status(&id, "done");
    let items = h.taken().await;
    assert_eq!(items.len(), 1);
    assert_ne!(items[0].id, first);
}

#[tokio::test]
async fn a_turn_that_ended_while_the_host_was_away_is_read_on_start() {
    let h = Host::new("away");
    let id = h.agent(None).await;
    h.write(json!({"summary": "Ready."}));
    h.backend.set_status(&id, "done");
    h.watch().await;
    assert_eq!(h.taken().await.len(), 1);
}

#[tokio::test]
async fn a_link_may_be_a_plain_url() {
    let h = Host::new("plain");
    h.watch().await;
    let id = h.agent(None).await;
    let item = h
        .review(
            &id,
            json!({"summary": "Fixed.", "links": ["https://example.com/pull/33",
                {"url": "https://example.com/2", "title": "PR 2"}]}),
        )
        .await;
    assert_eq!(item.note.as_deref(), Some("Fixed."));
    let links: Vec<_> = item
        .links
        .iter()
        .map(|l| (l.url.as_str(), l.title.as_deref()))
        .collect();
    assert_eq!(
        links,
        [
            ("https://example.com/pull/33", None),
            ("https://example.com/2", Some("PR 2"))
        ]
    );
}

#[tokio::test]
async fn what_muxa_cannot_use_is_left_out_and_the_summary_stays() {
    let h = Host::new("part");
    h.watch().await;
    let id = h.agent(None).await;
    let item = h
        .review(
            &id,
            json!({"summary": "Fixed.",
                "files": ["../secret", "src/a.rs", "/etc/passwd", 7],
                "links": ["file:///etc/passwd", "https://example.com/1", "https://a b", {"title": "x"}]}),
        )
        .await;
    assert_eq!(item.files, ["src/a.rs"]);
    assert_eq!(item.links.len(), 1);
    assert_eq!(item.links[0].url, "https://example.com/1");
    let note = item.note.unwrap();
    assert!(note.starts_with("Fixed.\n\n"), "{note}");
    assert!(note.contains("3 files and 3 links"), "{note}");
    assert!(!note.contains("passwd"), "{note}");
    assert!(!h.unread().exists());

    let many: Vec<_> = (0..11).map(|n| format!("https://e.com/{n}")).collect();
    let files: Vec<_> = (0..12).map(|n| format!("{n}.md")).collect();
    let long = "あ".repeat(3000);
    let item = h
        .review(&id, json!({"summary": long, "files": files, "links": many}))
        .await;
    assert_eq!((item.files.len(), item.links.len()), (10, 10));
    assert_eq!(item.files[9], "9.md");
    let note = item.note.unwrap();
    assert!(note.len() <= MAX_NOTE, "{}", note.len());
    assert!(note.contains("2 files and 1 link"), "the cut keeps it");
}

#[tokio::test]
async fn a_file_muxa_cannot_read_asks_once_and_is_kept_for_the_agent() {
    let h = Host::new("bad");
    h.watch().await;
    let id = h.agent(None).await;
    for bad in [
        r#"{"text": "no summary"}"#,
        r#"{"summary": " "}"#,
        r#"{"summary": "Fixed the crash.", "files": ["#,
    ] {
        std::fs::write(h.file(), bad).unwrap();
        let items = h.turn(&id).await;
        assert_eq!(items.len(), 1, "{bad}");
        let note = items[0].note.as_deref().unwrap();
        assert!(note.contains("could not read"), "{note}");
        assert!(note.contains(".muxa/review-unread.json"), "{note}");
        assert_eq!(std::fs::read_to_string(h.unread()).unwrap(), bad);

        // The kept file does not ask again.
        h.inbox.change(|b, _| b.done(&items[0].id)).unwrap();
        h.backend.set_status(&id, "working");
        h.backend.set_status(&id, "done");
        tokio::time::sleep(Duration::from_millis(200)).await;
        assert!(h.inbox.view().items.is_empty());
    }
    let item = h.review(&id, json!({"summary": "Fixed."})).await;
    assert_eq!(item.note.as_deref(), Some("Fixed."));
}

#[tokio::test]
async fn a_review_without_usable_files_keeps_the_last_outputs() {
    let h = Host::new("outputs");
    h.watch().await;
    let id = h.reviewed_task().await;
    let first = h.outputs(&id).unwrap();
    assert_eq!(first.files, ["a.md"]);
    std::fs::write(h.dir.join("a.md"), "later").unwrap();

    std::fs::write(h.file(), "{").unwrap();
    let item = h.turn(&id).await.remove(0);
    h.record(&id, &item);
    assert_eq!(h.outputs(&id).unwrap(), first);
    assert_eq!(h.copy(&id, "a.md").await.unwrap(), b"first");
    assert!(item.note.unwrap().contains("last review"));

    let bad = json!({"summary": "Second.", "files": ["../b.md"]});
    let item = h.review(&id, bad).await;
    h.record(&id, &item);
    assert_eq!(item.files, ["a.md"]);
    assert!(item.links.is_empty(), "this review names no links");
    assert_eq!(h.copy(&id, "a.md").await.unwrap(), b"first");

    // A review that names no files replaces them, as before.
    let item = h.review(&id, json!({"summary": "Third."})).await;
    h.record(&id, &item);
    assert!(h.outputs(&id).is_none());
    assert!(h.copy(&id, "a.md").await.is_none());
}

#[tokio::test]
async fn a_symlink_is_not_followed() {
    let h = Host::new("link");
    h.watch().await;
    let id = h.agent(None).await;
    let elsewhere = h.dir.join("elsewhere.json");
    std::fs::write(&elsewhere, r#"{"summary": "private"}"#).unwrap();
    std::os::unix::fs::symlink(&elsewhere, h.file()).unwrap();
    h.backend.set_status(&id, "done");
    let note = h.taken().await[0].note.clone().unwrap();
    assert!(
        note.contains("symlink") && !note.contains("private"),
        "{note}"
    );
    assert!(elsewhere.exists());
    // Kept as the link itself.
    assert_eq!(std::fs::read_link(h.unread()).unwrap(), elsewhere);
}

#[tokio::test]
async fn a_working_loop_and_a_talk_keep_the_file() {
    let h = Host::new("loop");
    h.watch().await;
    let id = h.agent(None).await;
    h.write(json!({"summary": "Ready."}));
    let lp = json!({"check": "true", "maxAttempts": 3, "timeout": 60, "state": "armed",
        "attempts": 0, "since": 1, "armedAt": 1});
    std::fs::write(h.dir.join(".muxa/loop.json"), lp.to_string()).unwrap();
    assert!(task_loop::is_active(&h.dir), "the loop file must load");
    h.backend.set_status(&id, "done");
    h.untouched().await;

    std::fs::remove_file(h.dir.join(".muxa/loop.json")).unwrap();
    let talk = h.agent(Some("b")).await;
    h.backend.set_status(&talk, "done");
    h.untouched().await;
}

#[test]
fn a_long_summary_is_cut_to_a_note() {
    let long = json!({"summary": "あ".repeat(3000), "files": ["a.rs"]}).to_string();
    let note = parse(long.as_bytes()).unwrap().note;
    assert!(note.len() <= MAX_NOTE, "{}", note.len());
    assert!(note.ends_with('…'));
}

#[test]
fn the_instructions_show_a_file_that_parses() {
    let example = INSTRUCTIONS
        .split("```json\n")
        .nth(1)
        .and_then(|s| s.split("```").next())
        .unwrap();
    let asked = parse(example.as_bytes()).unwrap();
    assert_eq!(asked.links.len(), 1);
}
