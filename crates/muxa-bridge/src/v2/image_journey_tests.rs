//! Images of a message to the Workspace Bot (ADR 0134), from the app to the
//! Bot's place and on to the Tasks it gives them to.

use std::path::Path;
use std::time::Duration;

use muxa_backend::{SessionBackend, TerminalId, TerminalInfo};
use muxa_protocol::v2::StepState;
use muxa_server::Host;
use muxa_server::plan_runner::{self, Pace};
use serde_json::{Value, json};

use super::resume_tests::request;
use super::workspace_journey_tests::{World, dir, text};

fn message(text: &str, images: &[&str]) -> Value {
    json!({"type": "workspace-message", "id": 1, "workspace": "w", "text": text, "images": images})
}

fn uploaded(place: &Path, name: &str) -> Option<Vec<u8>> {
    std::fs::read(place.join(".muxa/uploads").join(name)).ok()
}

fn start(title: &str, images: &[String]) -> Value {
    json!({"op": "start-task", "title": title, "goal": "Fix the button.", "images": images,
           "place": {"kind": "branch", "repo": "app", "branch": format!("fix/{title}")}})
}

fn path(name: &str) -> String {
    format!(".muxa/uploads/{name}")
}

async fn agent(w: &World, id: Option<&String>) -> TerminalInfo {
    let id = TerminalId::new(id.unwrap().clone());
    w.backend.get(&id).await.unwrap()
}

#[tokio::test]
async fn the_bot_sees_the_images_and_gives_a_task_the_ones_it_needs() {
    let mut w = World::new("images").await;
    let one = w.image("login.png", b"one").await;
    let two = w.image("logout.png", b"two").await;
    // The first message starts the Bot, so there is no place for them before.
    let sent = request(
        &mut w.client,
        message("The button is cut off.", &[&one, &two]),
    )
    .await;
    let bot = w.terminal(&sent).await;
    assert_eq!(uploaded(&dir(&bot), &one).unwrap(), b"one");
    assert_eq!(uploaded(&dir(&bot), &two).unwrap(), b"two");
    let lines = format!(
        "The button is cut off.\n\nImage: {}\nImage: {}\n",
        path(&one),
        path(&two)
    );
    assert!(text(&dir(&bot), "TASK.md").ends_with(&lines));
    assert_eq!(w.kept_images(), 0, "the Bot has them");

    let ran = w
        .acts(&bot, json!({"actions": [start("cut", &[path(&one)])]}), 1)
        .await;
    assert_eq!(ran[0].error, None, "{ran:?}");
    let task = agent(&w, ran[0].terminal.as_ref()).await;
    assert_eq!(uploaded(&dir(&task), &one).unwrap(), b"one");
    assert_eq!(uploaded(&dir(&task), &two), None, "not picked");
    let goal = format!("Fix the button.\n\nImage: {}", path(&one));
    assert!(text(&dir(&task), "TASK.md").contains(&goal));

    // An image alone is a message too, and a reply takes images.
    let three = w.image("after.png", b"three").await;
    let sent = request(&mut w.client, message("", &[&three])).await;
    assert_eq!(sent["type"], "reply", "{sent}");
    let reply = json!({"actions": [{"op": "reply", "task": task.id.as_str(),
        "text": "Like this.", "images": [path(&three), path(&one)]}]});
    let ran = w.acts(&bot, reply, 2).await;
    assert_eq!(ran[1].error, None, "{ran:?}");
    assert_eq!(uploaded(&dir(&task), &three).unwrap(), b"three");
    let typed = String::from_utf8(w.backend.inputs(&task.id).concat()).unwrap();
    assert!(
        typed.contains(&format!("Image: {}", path(&three))),
        "{typed}"
    );
}

/// A file of another type is named as a file, to the Bot and to the Task (ADR 0136).
#[tokio::test]
async fn a_file_goes_the_same_way() {
    let mut w = World::new("files").await;
    let bots = request(&mut w.client, json!({"type": "workspace-bots", "id": 9})).await;
    assert_eq!(bots["files"], true, "{bots}");
    let spec = w.image("spec.pdf", b"%PDF").await;
    let sent = request(&mut w.client, message("Build this.", &[&spec])).await;
    let bot = w.terminal(&sent).await;
    let line = format!("File: {}", path(&spec));
    let told = format!("Build this.\n\n{line}\n");
    assert!(text(&dir(&bot), "TASK.md").ends_with(&told));

    let ran = w
        .acts(&bot, json!({"actions": [start("spec", &[path(&spec)])]}), 1)
        .await;
    assert_eq!(ran[0].error, None, "{ran:?}");
    let task = agent(&w, ran[0].terminal.as_ref()).await;
    assert_eq!(uploaded(&dir(&task), &spec).unwrap(), b"%PDF");
    assert!(text(&dir(&task), "TASK.md").contains(&line));
}

#[tokio::test]
async fn the_bot_can_give_only_its_own_uploads() {
    let mut w = World::new("images-outside").await;
    let one = w.image("login.png", b"one").await;
    let sent = request(&mut w.client, message("Look.", &[&one])).await;
    let bot = w.terminal(&sent).await;
    let secret = w.f.base.join("secret");
    std::fs::write(&secret, "s").unwrap();
    std::os::unix::fs::symlink(&secret, dir(&bot).join(path("link.png"))).unwrap();
    let cases = [
        ".muxa/turn.json".to_owned(),
        "/etc/hosts".to_owned(),
        path("../turn.json"),
        path("none.png"),
        path("link.png"),
    ];
    for (i, bad) in cases.into_iter().enumerate() {
        let out = json!({"actions": [start("x", std::slice::from_ref(&bad))]});
        let ran = w.acts(&bot, out, i + 1).await;
        assert!(ran[i].error.is_some(), "{bad}");
    }
    assert_eq!(w.backend.list().await.unwrap().len(), 1, "no Task started");
    let branch = dir(&bot);
    assert!(uploaded(&branch, &one).is_some());
}

#[tokio::test]
async fn a_message_whose_image_is_gone_is_not_sent() {
    let mut w = World::new("images-gone").await;
    let refused = request(&mut w.client, message("Look.", &["gone.png"])).await;
    let why = refused["message"].as_str().unwrap_or_default();
    assert!(why.contains("no longer on the host"), "{refused}");
    assert!(w.backend.list().await.unwrap().is_empty());
    let outside = request(&mut w.client, message("Look.", &["../x.png"])).await;
    assert_eq!(outside["type"], "error", "{outside}");
}

async fn wait_for_item(w: &World) -> String {
    for _ in 0..400 {
        if let Some(item) = w.inbox.view().items.first() {
            return item.id.clone();
        }
        tokio::time::sleep(Duration::from_millis(25)).await;
    }
    panic!("the plan is not in the Inbox");
}

#[tokio::test]
async fn a_plan_keeps_the_images_of_its_steps() {
    let mut w = World::new("images-plan").await;
    let pace = Pace {
        tick: Duration::from_millis(50),
        rest: Duration::from_secs(60),
    };
    let (b, h, i) = (w.backend.clone(), w.host.clone(), w.inbox.clone());
    tokio::spawn(async move { plan_runner::watch(&b, &h, &i, pace).await });
    let one = w.image("login.png", b"one").await;
    let sent = request(&mut w.client, message("Redo the login.", &[&one])).await;
    let bot = w.terminal(&sent).await;
    let plan = |image: &str| {
        json!({"actions": [{"op": "plan", "title": "Login", "steps": [
            {"id": "ui", "title": "Ui", "goal": "Do it.", "images": [path(image)],
             "place": {"kind": "branch", "repo": "app", "branch": "feat/ui"}}]}]})
    };
    let ran = w.acts(&bot, plan("none.png"), 1).await;
    assert!(
        ran[0].error.as_ref().unwrap().contains("step ui"),
        "{ran:?}"
    );
    let ran = w.acts(&bot, plan(&one), 2).await;
    assert_eq!(ran[1].error, None, "{ran:?}");

    // The answer to the plan's item goes to the Bot, with its image.
    let item = wait_for_item(&w).await;
    let two = w.image("sketch.png", b"two").await;
    let answer = json!({"type": "inbox-request-changes", "id": 4, "item": item,
        "comment": "Like this.", "images": [&two]});
    let reply = request(&mut w.client, answer).await;
    assert_eq!(reply["type"], "reply", "{reply}");
    assert_eq!(uploaded(&dir(&bot), &two).unwrap(), b"two");
    let typed = String::from_utf8(w.backend.inputs(&bot.id).concat()).unwrap();
    assert!(typed.contains(&format!("Image: {}", path(&two))), "{typed}");

    let approve = json!({"type": "plan-approve", "id": 5, "thread": ran[1].thread, "revision": 1});
    assert_eq!(request(&mut w.client, approve).await["type"], "reply");
    for _ in 0..400 {
        let step = w.host.threads().unwrap().list()[0]
            .plan
            .clone()
            .unwrap()
            .steps[0]
            .clone();
        if step.state == StepState::Working {
            let task = agent(&w, step.terminal.as_ref()).await;
            assert_eq!(uploaded(&dir(&task), &one).unwrap(), b"one");
            assert!(text(&dir(&task), "TASK.md").contains(&path(&one)));
            return;
        }
        tokio::time::sleep(Duration::from_millis(25)).await;
    }
    panic!("the step did not start");
}
