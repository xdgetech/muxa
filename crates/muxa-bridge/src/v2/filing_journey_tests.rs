//! A message without a place (ADR 0128) from the app to the Workspace Bot,
//! on the fake backend.

use std::sync::Arc;
use std::time::Duration;

use muxa_backend::{SessionBackend, TerminalInfo};
use muxa_protocol::v2::{Filing, FilingState};
use muxa_server::Host;
use serde_json::{Value, json};

use super::super::filing::{Filer, KIND};
use super::resume_tests::request;
use super::workspace_journey_tests::{World, dir, text};

/// Workspace `w` with the Projects Shop (repo `app`) and Tax; `second` adds
/// the Workspace `home`.
async fn world(name: &str, second: bool) -> (World, Arc<Filer>) {
    let w = World::new(name).await;
    let file = w.f.base.join("workspaces.toml");
    let mut text = std::fs::read_to_string(&file).unwrap();
    text.push_str(
        "[[workspace.project]]\nname = \"Shop\"\nrepos = [\"app\"]\n\
         [[workspace.project]]\nname = \"Tax\"\n",
    );
    if second {
        let root = w.f.base.join("home");
        std::fs::create_dir_all(&root).unwrap();
        text.push_str(&format!(
            "[[workspace]]\nname = \"home\"\nroot = \"{}\"\n",
            root.display()
        ));
    }
    std::fs::write(&file, text).unwrap();
    let config = crate::config::Config {
        state_dir: Some(w.f.base.join("state")),
        workspaces: Some(file),
        home: None,
    };
    let filer = Arc::new(Filer::new(Arc::new(config), "claude".into()));
    let (f, b, h, i) = (
        Arc::clone(&filer),
        w.backend.clone(),
        w.host.clone(),
        Arc::clone(&w.inbox),
    );
    tokio::spawn(async move { f.watch(&b, &h, &i).await });
    (w, filer)
}

async fn say(w: &mut World, text: &str) -> Value {
    let msg = json!({"type": "message-file", "id": 1, "text": text});
    let reply = request(&mut w.client, msg).await;
    assert_eq!(reply["type"], "reply", "{reply}");
    reply["filing"].clone()
}

async fn runs(w: &World) -> Vec<TerminalInfo> {
    let all = w.backend.list().await.unwrap();
    let is_run = |t: &TerminalInfo| t.live && t.labels["muxa.kind"] == KIND;
    all.into_iter().filter(is_run).collect()
}

/// The run of the only message ends with `out`.
async fn ends(w: &World, filer: &Filer, out: Option<Value>) -> Filing {
    filer.scan(&w.backend, &w.host, &w.inbox).await;
    let run = runs(w).await.remove(0);
    if let Some(out) = out {
        std::fs::write(dir(&run).join(".muxa/filing.json"), out.to_string()).unwrap();
    }
    w.backend.set_status(&run.id, "working");
    w.backend.set_status(&run.id, "done");
    let filings = w.host.filings().unwrap();
    for _ in 0..200 {
        let f = filings.list().remove(0);
        if f.state != FilingState::Finding && runs(w).await.is_empty() && !dir(&run).exists() {
            return f;
        }
        tokio::time::sleep(Duration::from_millis(25)).await;
    }
    panic!("not filed: {:?}", filings.list());
}

#[tokio::test]
async fn one_workspace_or_a_tag_needs_no_run() {
    let (mut w, _) = world("file-one", false).await;
    let sent = say(&mut w, "The login fails.").await;
    assert_eq!(sent["state"], "sent", "{sent}");
    assert_eq!(sent["place"], json!({"workspace": "w"}));

    let (mut w, filer) = world("file-tag", true).await;
    let sent = say(&mut w, "Collect receipts #tax").await;
    assert_eq!(sent["place"], json!({"workspace": "w", "project": "Tax"}));
    let bot = w
        .terminal(&json!({"terminal": {"id": sent["terminal"]}}))
        .await;
    assert!(text(&dir(&bot), "TASK.md").ends_with("\n\nCollect receipts\n"));
    let turn: Value = serde_json::from_str(&text(&dir(&bot), "turn.json")).unwrap();
    assert_eq!(turn["picked_project"], "Tax");
    filer.scan(&w.backend, &w.host, &w.inbox).await;
    assert!(runs(&w).await.is_empty());
}

#[tokio::test]
async fn a_sure_run_sends_and_a_new_thread_gets_that_project() {
    let (mut w, filer) = world("file-sure", true).await;
    let filed = say(&mut w, "Collect the receipts.").await;
    assert_eq!(filed["state"], "finding");
    filer.scan(&w.backend, &w.host, &w.inbox).await;
    let run = runs(&w).await.remove(0);
    let brief = text(&dir(&run), "TASK.md");
    assert!(brief.contains("Collect the receipts."), "{brief}");
    assert!(!run.labels.contains_key("muxa.workspace"));

    let out = json!({"sure": true, "places": [{"workspace": "w", "project": "Tax"}]});
    let f = ends(&w, &filer, Some(out)).await;
    assert_eq!(f.state, FilingState::Sent, "{f:?}");
    let bot = w.terminal(&json!({"terminal": {"id": f.terminal}})).await;

    // The user wrote in Tax: another Project is refused, and none means Tax.
    let start = |title: &str, project: Value| {
        json!({"actions": [{"op": "start-task", "title": title, "goal": "Do it.",
            "place": {"kind": "read", "repo": "app"}, "project": project}]})
    };
    let ran = w.acts(&bot, start("Wrong", json!("Shop")), 1).await;
    let why = ran[0].error.as_deref().unwrap_or_default();
    assert!(why.contains("Project \"Tax\""), "{ran:?}");
    let ran = w.acts(&bot, start("Receipts", Value::Null), 2).await;
    assert_eq!(ran[1].error, None, "{ran:?}");
    let threads = w.host.threads().unwrap().list();
    assert_eq!(threads[0].project.as_deref(), Some("Tax"));
}

#[tokio::test]
async fn without_a_sure_place_the_user_picks() {
    let (mut w, filer) = world("file-ask", true).await;
    let filed = say(&mut w, "Pay the invoice.").await;
    let out = json!({"sure": false, "places": [{"workspace": "home"}, {"workspace": "w"}]});
    let f = ends(&w, &filer, Some(out)).await;
    assert_eq!((f.state, f.choices.len()), (FilingState::Choose, 2));

    // Kept over a restart, until the user picks.
    let state = w.f.base.join("state");
    let again = super::super::filing_store::open(Some(&state));
    assert_eq!(again.list(), w.host.filings().unwrap().list());

    let send = |workspace: &str| json!({"type": "filing-send", "id": 2, "filing": filed["id"], "workspace": workspace});
    let gone = request(&mut w.client, send("gone")).await;
    assert_eq!(gone["type"], "error", "{gone}");
    let sent = request(&mut w.client, send("home")).await;
    assert_eq!(sent["filing"]["state"], "sent", "{sent}");
    let twice = request(&mut w.client, send("w")).await;
    assert_eq!(twice["filing"]["place"]["workspace"], "home", "sent once");

    let drop = json!({"type": "filing-drop", "id": 3, "filing": filed["id"]});
    request(&mut w.client, drop).await;
    let left = request(&mut w.client, json!({"type": "filings", "id": 4})).await;
    assert_eq!(left["filings"], json!([]));
}

#[tokio::test]
async fn a_run_without_an_answer_asks_and_a_dropped_message_ends_its_run() {
    let (mut w, filer) = world("file-none", true).await;
    let filed = say(&mut w, "Hm.").await;
    let f = ends(&w, &filer, None).await;
    assert_eq!(f.state, FilingState::Choose);
    assert!(f.error.is_some() && f.choices.is_empty());
    let drop = |id: &Value| json!({"type": "filing-drop", "id": 3, "filing": id});
    request(&mut w.client, drop(&filed["id"])).await;

    let next = say(&mut w, "Something else.").await;
    filer.scan(&w.backend, &w.host, &w.inbox).await;
    assert_eq!(runs(&w).await.len(), 1);
    request(&mut w.client, drop(&next["id"])).await;
    filer.scan(&w.backend, &w.host, &w.inbox).await;
    assert!(runs(&w).await.is_empty());
}

#[tokio::test]
async fn images_wait_with_the_message_and_go_or_are_dropped_with_it() {
    let (mut w, filer) = world("file-images", true).await;
    let image = w.image("receipt.png", b"receipt").await;
    let msg = json!({"type": "message-file", "id": 1, "text": "File this.", "images": [image]});
    let filed = request(&mut w.client, msg).await["filing"].clone();
    assert_eq!(
        (&filed["state"], &filed["images"]),
        (&json!("finding"), &json!([image]))
    );
    let f = ends(&w, &filer, None).await;
    assert_eq!((f.state, w.kept_images()), (FilingState::Choose, 1));
    let send = json!({"type": "filing-send", "id": 2, "filing": filed["id"], "workspace": "home"});
    let sent = request(&mut w.client, send).await["filing"].clone();
    assert_eq!(sent["state"], "sent", "{sent}");
    let bot = w
        .terminal(&json!({"terminal": {"id": sent["terminal"]}}))
        .await;
    let file = dir(&bot).join(".muxa/uploads").join(&image);
    assert_eq!(std::fs::read(file).unwrap(), b"receipt");
    let line = format!("File this.\n\nImage: .muxa/uploads/{image}\n");
    assert!(text(&dir(&bot), "TASK.md").ends_with(&line));
    assert_eq!(w.kept_images(), 0);

    // Without a text no run could find the place: the user picks, or drops it.
    let image = w.image("other.png", b"other").await;
    let msg = json!({"type": "message-file", "id": 3, "text": "", "images": [image]});
    let filed = request(&mut w.client, msg).await["filing"].clone();
    assert_eq!(filed["state"], "choose", "{filed}");
    let drop = json!({"type": "filing-drop", "id": 4, "filing": filed["id"]});
    request(&mut w.client, drop).await;
    assert_eq!(w.kept_images(), 0);
}
