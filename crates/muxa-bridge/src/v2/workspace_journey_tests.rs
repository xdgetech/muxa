//! The Workspace Bot (ADR 0124) from a message to the Task it starts and
//! the change it asks for, on the fake backend and a real repo.

use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Duration;

use muxa_backend::fake::FakeBackend;
use muxa_backend::{SessionBackend, TerminalId, TerminalInfo};
use muxa_protocol::v2::WorkspaceBot;
use muxa_server::{Host, Inbox};
use serde_json::{Value, json};
use tokio::io::DuplexStream;

use super::super::adopt::tests::{git, repo};
use super::super::workspace_talk;
use super::BridgeHost;
use super::resume_tests::{Fixture, connect, request};

pub(super) struct World {
    pub f: Fixture,
    pub host: BridgeHost,
    pub backend: FakeBackend,
    pub inbox: Arc<Inbox>,
    pub client: DuplexStream,
}

impl World {
    pub async fn new(name: &str) -> Self {
        let f = Fixture::new(name);
        repo(&f.root.join("app"));
        let (inbox, backend, host) = (Arc::new(Inbox::memory()), FakeBackend::new(), f.host(None));
        let records = Arc::new(crate::config::Config {
            state_dir: Some(f.base.join("state")),
            workspaces: Some(f.base.join("workspaces.toml")),
            home: None,
        });
        let settings = Arc::new(crate::settings::SettingsStore::new(
            records.workspaces.clone(),
            None,
            false,
            Box::new(crate::settings::secrets::Fake::default()),
        ));
        let host = host.with_settings(Arc::clone(&settings));
        let (h, i, b) = (host.clone(), Arc::clone(&inbox), backend.clone());
        tokio::spawn(async move { workspace_talk::watch(&b, &h, &i, &records, &settings).await });
        let (h, b) = (host.clone(), backend.clone());
        tokio::spawn(async move { muxa_server::bot_talks::watch(&b, &h).await });
        let client = connect(host.clone(), Arc::clone(&inbox), backend.clone()).await;
        World {
            f,
            host,
            backend,
            inbox,
            client,
        }
    }

    pub async fn say(&mut self, text: &str, thread: Option<&str>) -> Value {
        let msg = json!({"type": "workspace-message", "id": 1, "workspace": "w",
                         "text": text, "thread": thread});
        request(&mut self.client, msg).await
    }

    /// An image from the app; its name for the message.
    pub async fn image(&mut self, name: &str, bytes: &[u8]) -> String {
        use base64::Engine;
        let data = base64::engine::general_purpose::STANDARD.encode(bytes);
        let msg = json!({"type": "message-image", "id": 1, "name": name, "data": data});
        let reply = request(&mut self.client, msg).await;
        let name = reply["image"].as_str();
        name.unwrap_or_else(|| panic!("{reply}")).to_owned()
    }

    /// The images the host still keeps.
    pub fn kept_images(&self) -> usize {
        let dir = self.f.base.join("state/message-images");
        std::fs::read_dir(dir).map_or(0, |d| d.count())
    }

    fn actions(&self) -> Vec<muxa_protocol::v2::BotAction> {
        let all: Vec<WorkspaceBot> = self.host.workspace_bots().unwrap().list();
        all.into_iter().flat_map(|b| b.actions).collect()
    }

    /// The Bot ends its turn with `out`; its actions once `count` ran.
    pub async fn acts(
        &self,
        bot: &TerminalInfo,
        out: Value,
        count: usize,
    ) -> Vec<muxa_protocol::v2::BotAction> {
        let file = dir(bot).join(".muxa/bot.json");
        std::fs::write(&file, out.to_string()).unwrap();
        self.backend.set_status(&bot.id, "working");
        self.backend.set_status(&bot.id, "done");
        for _ in 0..400 {
            let all = self.actions();
            // CHECK.md is written last.
            if all.len() == count && !file.exists() {
                tokio::time::sleep(Duration::from_millis(50)).await;
                return all;
            }
            tokio::time::sleep(Duration::from_millis(25)).await;
        }
        panic!("not {count} actions: {:?}", self.actions());
    }

    pub async fn terminal(&self, v: &Value) -> TerminalInfo {
        let id = v["terminal"]["id"]
            .as_str()
            .unwrap_or_else(|| panic!("{v}"));
        self.backend.get(&TerminalId::new(id)).await.unwrap()
    }
}

pub(super) fn dir(t: &TerminalInfo) -> PathBuf {
    PathBuf::from(&t.labels["muxa.dir"])
}

pub(super) fn text(dir: &Path, name: &str) -> String {
    std::fs::read_to_string(dir.join(".muxa").join(name)).unwrap()
}

fn start(branch: &str, thread: Option<&str>) -> Value {
    json!({"actions": [{"op": "start-task", "title": "Fix login", "goal": "Refresh the session.",
        "place": {"kind": "branch", "repo": "app", "branch": branch}, "thread": thread}]})
}

fn typed(backend: &FakeBackend, id: &TerminalId) -> String {
    String::from_utf8(backend.inputs(id).concat()).unwrap()
}

#[tokio::test]
async fn a_message_starts_a_task_and_the_next_one_changes_it() {
    let mut w = World::new("bot-journey").await;
    let sent = w.say("The login fails after an hour.", None).await;
    let bot = w.terminal(&sent).await;
    assert_eq!(bot.labels["muxa.bot"], "@workspace");
    let brief = text(&dir(&bot), "TASK.md");
    assert!(brief.contains("Repos of this Workspace: app"), "{brief}");
    assert!(brief.ends_with("## Reply from the user\n\nThe login fails after an hour.\n"));
    assert!(text(&dir(&bot), "turn.json").contains("\"threads\": []"));

    let mut out = start("fix/login", None);
    out["memory"] = json!("Prefers small PRs.");
    let ran = w.acts(&bot, out.clone(), 1).await;
    assert_eq!(ran[0].error, None, "{ran:?}");
    let task = w
        .backend
        .get(&TerminalId::new(ran[0].terminal.clone().unwrap()))
        .await
        .unwrap();
    assert_eq!(task.labels["muxa.branch"], "fix/login");
    assert!(text(&dir(&task), "TASK.md").contains("Refresh the session."));
    assert!(text(&dir(&bot), "CHECK.md").contains("passed: start-task"));
    assert_eq!(
        std::fs::read_to_string(w.f.root.join(".muxa/bots/@workspace/memory.md")).unwrap(),
        "Prefers small PRs."
    );

    // One message, one batch of actions.
    let ran = w.acts(&bot, start("fix/more", None), 2).await;
    assert!(ran[1].error.as_ref().unwrap().contains("no message"));

    let thread = ran[0].thread.clone().unwrap();
    let again = w.say("Add a test for it.", Some(&thread)).await;
    assert_eq!(again["terminal"]["id"], sent["terminal"]["id"], "{again}");
    assert!(typed(&w.backend, &bot.id).contains("Add a test for it."));
    let turn: Value = serde_json::from_str(&text(&dir(&bot), "turn.json")).unwrap();
    assert_eq!(turn["picked_thread"], thread);
    assert_eq!(turn["threads"][0]["tasks"][0]["task"], task.id.as_str());

    let reply = json!({"actions": [
        {"op": "reply", "task": task.id.as_str(), "text": "Write a test for the refresh."}]});
    let ran = w.acts(&bot, reply, 3).await;
    assert_eq!(ran[2].error, None, "{ran:?}");
    assert!(typed(&w.backend, &task.id).contains("Write a test for the refresh."));

    let get = json!({"type": "thread", "id": 2, "thread": thread});
    let one = request(&mut w.client, get).await;
    let said: Vec<_> = one["log"]
        .as_array()
        .unwrap()
        .iter()
        .map(|e| (e["kind"].as_str().unwrap(), e["text"].as_str().unwrap()))
        .collect();
    assert_eq!(
        said,
        [
            ("task", "Refresh the session."),
            ("message", "The login fails after an hour."),
            ("message", "Add a test for it."),
            ("bot-reply", "Write a test for the refresh."),
        ]
    );
}

#[tokio::test]
async fn the_host_refuses_what_the_bot_may_not_do() {
    let mut w = World::new("bot-refused").await;
    git(&w.f.root.join("app"), &["branch", "taken"]);
    let sent = w.say("Fix it.", None).await;
    let bot = w.terminal(&sent).await;
    let mut outside = start("fix/a", None);
    outside["actions"][0]["place"]["repo"] = json!("../other");
    let mut folder = start("fix/a", None);
    folder["actions"][0]["place"] = json!({"kind": "folder"});
    let reply = json!({"actions": [{"op": "reply", "task": bot.id.as_str(), "text": "x"}]});
    let cases = [
        (start("taken", None), "exists already"),
        (start("fix/a", Some("th-none")), "no Thread"),
        (outside, "not a repo"),
        (folder, "not allowed"),
        (reply, "no open Task"),
    ];
    for (i, (out, why)) in cases.into_iter().enumerate() {
        let ran = w.acts(&bot, out, i + 1).await;
        let error = ran[i].error.clone().unwrap();
        assert!(error.contains(why), "{error}");
    }
    assert_eq!(w.backend.list().await.unwrap().len(), 1, "no Task started");

    // The turn is still open: three start, the fourth waits.
    let mut four = start("fix/0", None);
    for n in 1..4 {
        let next = start(&format!("fix/{n}"), None)["actions"][0].clone();
        four["actions"].as_array_mut().unwrap().push(next);
    }
    let ran = w.acts(&bot, four, 9).await;
    assert!(ran[5..8].iter().all(|a| a.error.is_none()), "{ran:?}");
    assert!(ran[8].error.as_ref().unwrap().contains("still work"));

    // The user picked a Thread, so another one is refused.
    let (one, two) = (ran[5].thread.clone(), ran[6].thread.clone());
    w.backend
        .set_status(&TerminalId::new(ran[5].terminal.clone().unwrap()), "done");
    w.say("More on this.", one.as_deref()).await;
    let ran = w.acts(&bot, start("fix/b", two.as_deref()), 10).await;
    assert!(ran[9].error.as_ref().unwrap().contains("the user picked"));

    // Only `workspace-message` starts the Bot.
    let direct = json!({"type": "start-task", "id": 3, "workspace": "w", "title": "x",
                        "places": [], "bot": "@workspace"});
    assert_eq!(request(&mut w.client, direct).await["type"], "error");
}

#[tokio::test]
async fn a_message_sent_while_the_bot_works_is_a_turn_of_its_own() {
    let mut w = World::new("bot-busy").await;
    let sent = w.say("Fix the login.", None).await;
    let bot = w.terminal(&sent).await;
    w.backend.set_status(&bot.id, "working");
    w.say("Also fix the logout.", None).await;
    w.acts(&bot, start("fix/login", None), 1).await;
    let ran = w.acts(&bot, start("fix/logout", None), 2).await;
    assert!(ran.iter().all(|a| a.error.is_none()), "{ran:?}");
}
