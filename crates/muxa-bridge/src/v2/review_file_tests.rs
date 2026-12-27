use std::time::{Duration, Instant};

use muxa_backend::Launch;
use muxa_backend::fake::FakeBackend;
use muxa_protocol::v2::InboxItem;
use serde_json::json;

use super::*;

struct Host {
    dir: PathBuf,
    inbox: Arc<Inbox>,
    backend: FakeBackend,
}

impl Host {
    fn new(name: &str) -> Host {
        let dir = std::env::temp_dir().join(format!("muxa-review-{}-{name}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(dir.join(".muxa")).unwrap();
        Host {
            dir,
            inbox: Arc::new(Inbox::memory()),
            backend: FakeBackend::new(),
        }
    }

    async fn watch(&self) {
        let (inbox, backend) = (Arc::clone(&self.inbox), self.backend.clone());
        let threads = Arc::new(muxa_server::threads::Threads::memory());
        let copies = OutputCopies::new(None);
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

    fn write(&self, v: serde_json::Value) {
        std::fs::write(self.file(), v.to_string()).unwrap();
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
async fn a_file_muxa_cannot_use_still_reaches_the_user() {
    let h = Host::new("bad");
    h.watch().await;
    let id = h.agent(None).await;
    for bad in [
        json!({"text": "no summary"}),
        json!({"summary": " "}),
        json!({"summary": "x", "files": ["../secret"]}),
        json!({"summary": "x", "links": [{"url": "file:///etc/passwd"}]}),
    ] {
        h.write(bad.clone());
        h.backend.set_status(&id, "working");
        h.backend.set_status(&id, "done");
        let items = h.taken().await;
        assert_eq!(items.len(), 1, "{bad}");
        let note = items[0].note.as_deref().unwrap();
        assert!(note.contains("could not use its summary"), "{note}");
        assert!(items[0].links.is_empty());
        h.inbox.change(|b, _| b.done(&items[0].id)).unwrap();
    }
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
