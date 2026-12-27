//! A plan (ADR 0125) from the user's message to the last approval, on the
//! fake backend and a real repo: one approval, two steps in order, a change
//! the Bot asks for, and one review of the whole Thread.

use std::time::Duration;

use muxa_backend::{Exit, SessionBackend, TerminalId, TerminalInfo};
use muxa_protocol::v2::{InboxItem, ItemKind, Plan, PlanState, StepState};
use muxa_server::plan_runner::{self, Pace};
use muxa_server::{Host, Sessions, watch_tasks};
use serde_json::{Value, json};

use super::super::adopt::tests::git;
use super::super::review_file;
use super::resume_tests::request;
use super::workspace_journey_tests::{World, dir, text};

const PACE: Pace = Pace {
    tick: Duration::from_millis(50),
    rest: Duration::from_secs(60),
};

async fn world(name: &str) -> World {
    let w = World::new(name).await;
    let (b, h, i) = (w.backend.clone(), w.host.clone(), w.inbox.clone());
    tokio::spawn(async move { plan_runner::watch(&b, &h, &i, PACE).await });
    let (b, i, t) = (w.backend.clone(), w.inbox.clone(), w.host.all_threads());
    let c = w.host.output_copies();
    tokio::spawn(async move { review_file::watch(&i, &t, &c, &b).await });
    let (b, i, t) = (w.backend.clone(), w.inbox.clone(), w.host.all_threads());
    tokio::spawn(async move { watch_tasks(&b, &i, &Sessions::new(), Some(&t)).await });
    w
}

/// What `f` finds, once it does.
async fn once<T>(what: &str, mut f: impl FnMut() -> Option<T>) -> T {
    for _ in 0..400 {
        if let Some(t) = f() {
            return t;
        }
        tokio::time::sleep(Duration::from_millis(25)).await;
    }
    panic!("never: {what}");
}

fn plan(w: &World) -> Plan {
    w.host.threads().unwrap().list()[0].plan.clone().unwrap()
}

async fn in_state(w: &World, step: usize, state: StepState) -> String {
    once(&format!("step {step} is {state:?}"), || {
        let s = plan(w).steps[step].clone();
        (s.state == state).then(|| s.terminal.unwrap_or_default())
    })
    .await
}

async fn item(w: &World, title: &str) -> InboxItem {
    once(title, || {
        let all = w.inbox.view().items;
        all.into_iter().find(|i| i.title.starts_with(title))
    })
    .await
}

async fn agent(w: &World, id: &str) -> TerminalInfo {
    w.backend.get(&TerminalId::new(id)).await.unwrap()
}

/// The Task's agent commits `file` and asks for review.
fn delivers(w: &World, t: &TerminalInfo, file: &str) {
    let place = dir(t);
    std::fs::write(place.join(file), "new\n").unwrap();
    git(&place, &["add", file]);
    git(&place, &["commit", "-q", "-m", file]);
    let review = json!({"summary": format!("Added {file}.")});
    std::fs::write(place.join(".muxa/review.json"), review.to_string()).unwrap();
    w.backend.set_status(&t.id, "working");
    w.backend.set_status(&t.id, "done");
}

fn step(id: &str, after: &[&str]) -> Value {
    json!({"id": id, "title": format!("Step {id}"), "goal": "Do it and commit.",
           "place": {"kind": "branch", "repo": "app", "branch": format!("feat/{id}")},
           "after": after})
}

/// The Bot proposed `steps` and the user approved them.
async fn approved(w: &mut World, steps: Value) -> (TerminalInfo, String) {
    let sent = w.say("Add passkeys.", None).await;
    let bot = w.terminal(&sent).await;
    let out = json!({"actions": [{"op": "plan", "title": "Passkeys", "steps": steps}]});
    let ran = w.acts(&bot, out, 1).await;
    assert_eq!(ran[0].error, None, "{ran:?}");
    let thread = ran[0].thread.clone().unwrap();
    let decide = item(w, "Approve the plan").await;
    assert_eq!(decide.kind, ItemKind::Decide);
    assert_eq!(decide.thread.as_deref(), Some(thread.as_str()));
    assert!(decide.note.unwrap().contains("**Step api**"));
    assert_eq!(
        w.backend.list().await.unwrap().len(),
        1,
        "only the Bot runs"
    );
    let approve = json!({"type": "plan-approve", "id": 5, "thread": thread, "revision": 1});
    assert_eq!(request(&mut w.client, approve).await["type"], "reply");
    (bot, thread)
}

#[tokio::test]
async fn an_approved_plan_runs_to_one_review_of_the_whole_thread() {
    let mut w = world("plan-journey").await;
    let steps = json!([step("api", &[]), step("ui", &["api"])]);
    let (bot, thread) = approved(&mut w, steps).await;
    let api = agent(&w, &in_state(&w, 0, StepState::Working).await).await;
    assert_eq!(plan(&w).steps[1].state, StepState::Waiting);

    delivers(&w, &api, "api.rs");
    in_state(&w, 0, StepState::Review).await;
    let turn: Value = once("the Bot is woken", || {
        let turn: Value = serde_json::from_str(&text(&dir(&bot), "turn.json")).unwrap();
        let step = &turn["threads"][0]["plan"]["steps"][0];
        (step["state"] == "review").then_some(turn)
    })
    .await;
    let told = &turn["threads"][0]["plan"]["steps"][0];
    assert_eq!(told["report"], "Added api.rs.");
    let diff = std::fs::read_to_string(dir(&bot).join(told["diff"].as_str().unwrap())).unwrap();
    assert!(diff.contains("+++ b/api.rs"), "{diff}");
    assert!(w.inbox.view().items.is_empty(), "the Bot looks first");

    // No message came since the plan: the Bot still judges its own steps.
    let change = json!({"actions": [
        {"op": "change", "thread": thread, "step": "api", "text": "Add a test."}]});
    let ran = w.acts(&bot, change, 2).await;
    assert_eq!(ran[1].error, None, "{ran:?}");
    in_state(&w, 0, StepState::Working).await;
    delivers(&w, &api, "api_test.rs");
    in_state(&w, 0, StepState::Review).await;
    let accept = |step: &str| {
        json!({"actions": [
        {"op": "accept", "thread": thread, "step": step, "text": "It does the goal."}]})
    };
    w.acts(&bot, accept("api"), 3).await;
    let ui = agent(&w, &in_state(&w, 1, StepState::Working).await).await;
    assert!(
        dir(&ui).join("api_test.rs").exists(),
        "it starts from the first step"
    );

    delivers(&w, &ui, "ui.rs");
    in_state(&w, 1, StepState::Review).await;
    w.acts(&bot, accept("ui"), 4).await;
    let review = item(&w, "Review Passkeys").await;
    assert_eq!(review.kind, ItemKind::Review);
    let report = json!({"actions": [
        {"op": "report", "thread": thread, "text": "Passkeys work."}]});
    w.acts(&bot, report, 5).await;
    once("the report is in the review", || {
        let note = w.inbox.view().items.first()?.note.clone()?;
        note.starts_with("Passkeys work.").then_some(())
    })
    .await;

    let approve =
        |mode: &str| json!({"type": "inbox-approve", "id": 6, "item": review.id, "worktree": mode});
    let refused = request(&mut w.client, approve("remove")).await;
    assert_eq!(
        refused["type"], "error",
        "the work is not merged: {refused}"
    );
    assert_eq!(
        w.backend.list().await.unwrap().len(),
        3,
        "nothing was closed"
    );
    let ok = request(&mut w.client, approve("force")).await;
    assert_eq!(ok["type"], "reply", "{ok}");
    assert_eq!(w.backend.list().await.unwrap().len(), 1, "the Bot stays");
    let done = w.host.threads().unwrap().list().remove(0);
    assert!(done.done && done.tasks.iter().all(|t| t.closed));
    assert!(w.inbox.view().items.is_empty());
}

#[tokio::test]
async fn a_failure_goes_to_the_bot_and_the_second_one_to_the_user() {
    let mut w = world("plan-fails").await;
    let (bot, thread) = approved(&mut w, json!([step("api", &[])])).await;
    let exit = || Exit {
        reason: "exited".into(),
        code: Some(1),
        signal: None,
    };
    let first = in_state(&w, 0, StepState::Working).await;
    w.backend.end(&TerminalId::new(&first), exit()).unwrap();
    in_state(&w, 0, StepState::Failed).await;
    assert!(w.inbox.view().items.is_empty(), "the Bot looks first");
    let change = json!({"actions": [
        {"op": "change", "thread": thread, "step": "api", "text": "Try again."}]});
    let ran = w.acts(&bot, change, 2).await;
    assert_eq!(ran[1].error, None, "{ran:?}");
    let second = in_state(&w, 0, StepState::Working).await;
    assert_ne!(second, first, "the agent runs again");
    w.backend.end(&TerminalId::new(&second), exit()).unwrap();
    let asks = item(&w, "The plan needs you").await;
    assert_eq!(asks.kind, ItemKind::Decide);
    assert_eq!(plan(&w).state, PlanState::Asking);

    // Stop gives what is left to the user.
    let stop = json!({"type": "plan-stop", "id": 7, "thread": thread});
    assert_eq!(request(&mut w.client, stop).await["type"], "reply");
    let failed = item(&w, "Step api failed").await;
    assert_eq!(failed.terminal.as_deref(), Some(second.as_str()));
    once("the question is answered", || {
        (w.inbox.view().items.len() == 1).then_some(())
    })
    .await;
}

#[tokio::test]
async fn a_step_that_rests_without_a_review_wakes_the_bot() {
    let mut w = World::new("plan-rests").await;
    let (b, h, i) = (w.backend.clone(), w.host.clone(), w.inbox.clone());
    let pace = Pace {
        rest: Duration::from_millis(100),
        ..PACE
    };
    tokio::spawn(async move { plan_runner::watch(&b, &h, &i, pace).await });
    approved(&mut w, json!([step("api", &[])])).await;
    let id = in_state(&w, 0, StepState::Working).await;
    w.backend.set_status(&TerminalId::new(&id), "done");
    in_state(&w, 0, StepState::Review).await;
    let report = plan(&w).steps[0].report.clone().unwrap();
    assert!(report.note.contains("did not ask for a review"));
}

/// The user marks the Thread done while the Bot reviews a step.
#[tokio::test]
async fn a_done_thread_starts_no_step_and_leaves_no_item() {
    let mut w = world("plan-done").await;
    let steps = json!([step("api", &[]), step("ui", &["api"])]);
    let (_, thread) = approved(&mut w, steps).await;
    let api = agent(&w, &in_state(&w, 0, StepState::Working).await).await;
    delivers(&w, &api, "api.rs");
    in_state(&w, 0, StepState::Review).await;

    let done = |mode: &str| {
        json!({"type": "thread-done", "id": 7, "thread": thread, "done": true,
               "worktree": mode})
    };
    let refused = request(&mut w.client, done("remove")).await;
    assert_eq!(refused["code"], "would-lose-work", "{refused}");
    assert_eq!(plan(&w).state, PlanState::Active, "nothing changed");
    let ok = request(&mut w.client, done("force")).await;
    assert_eq!(ok["type"], "reply", "{ok}");
    // Some looks of the plan runner later.
    tokio::time::sleep(PACE.tick * 5).await;
    assert_eq!(w.backend.list().await.unwrap().len(), 1, "only the Bot");
    let plan = plan(&w);
    assert_eq!(plan.state, PlanState::Stopped);
    assert_eq!(plan.steps[1].terminal, None);
    assert!(
        w.inbox.view().items.is_empty(),
        "{:?}",
        w.inbox.view().items
    );
    assert!(w.host.threads().unwrap().list()[0].done);
}
