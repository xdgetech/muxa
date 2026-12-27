use muxa_backend::fake::FakeBackend;
use muxa_backend::{Launch, SessionBackend};
use muxa_inbox::Extra;

use super::*;
use crate::threads::Started;

fn step(id: &str, branch: &str, after: &[&str]) -> NewStep {
    NewStep {
        images: Vec::new(),
        agent: None,
        id: id.into(),
        title: id.to_uppercase(),
        goal: "Do it".into(),
        place: PlaceSpec::Branch {
            repo: "app".into(),
            branch: branch.into(),
            base: None,
        },
        after: after.iter().map(|s| (*s).to_owned()).collect(),
    }
}

fn new_thread(title: &str) -> NewThread<'_> {
    NewThread {
        workspace: "w",
        project: None,
        agent: None,
        title,
    }
}

fn plan(t: &Threads) -> Plan {
    t.list()[0].plan.clone().unwrap()
}

fn state(t: &Threads, id: &str) -> StepState {
    let p = plan(t);
    p.steps.iter().find(|s| s.id == id).unwrap().state
}

/// An approved plan of `a` and then `b`; `a` works as the returned terminal.
async fn running() -> (Threads, String, String) {
    let t = Threads::memory();
    let steps = vec![step("a", "one", &[]), step("b", "two", &["a"])];
    let id = t.propose(None, &new_thread("Login"), None, steps).unwrap();
    t.approve_plan(&id, 1).unwrap();
    let agent = FakeBackend::new().run(&Launch::default()).await.unwrap();
    t.started(&Started {
        terminal: &agent,
        thread: Some(&id),
        title: "A",
        goal: None,
        by_bot: true,
        step: Some("a"),
        project: None,
        agent: None,
        opened: Some(false),
    })
    .unwrap();
    let terminal = agent.id.as_str().to_owned();
    (t, id, terminal)
}

fn item(kind: ItemKind, terminal: &str, note: &str) -> NewItem {
    NewItem {
        kind,
        title: "x".into(),
        note: Some(note.into()),
        workspace: None,
        due: None,
        source: "task".into(),
        key: None,
        once: false,
        terminal: Some(terminal.into()),
        routine: None,
        place: None,
        extra: Extra::default(),
    }
}

#[test]
fn a_plan_is_checked_before_the_user_sees_it() {
    let bad = |steps: Vec<NewStep>| merged(None, steps).unwrap_err();
    assert!(bad(vec![]).contains("at least one"));
    assert!(bad(vec![step("A b", "x", &[])]).contains("step id"));
    assert!(bad(vec![step("a", "x", &[]), step("a", "y", &[])]).contains("twice"));
    assert!(bad(vec![step("a", "x", &["z"])]).contains("no step"));
    assert!(bad(vec![step("a", "x", &["b"]), step("b", "y", &["a"])]).contains("each other"));
    assert!(bad(vec![step("a", "x", &["a"])]).contains("each other"));
    assert!(bad(vec![step("a", "x", &[]), step("b", "x", &[])]).contains("another step"));
    let nine = (0..9).map(|i| step(&format!("s{i}"), &format!("b{i}"), &[]));
    assert!(bad(nine.collect()).contains("at most 8"));
    let two = vec![
        step("a", "x", &[]),
        step("b", "y", &[]),
        step("c", "z", &["a", "b"]),
    ];
    assert!(bad(two).contains("base"));
}

#[test]
fn a_later_step_starts_from_the_branch_it_waits_for() {
    let steps = merged(None, vec![step("a", "one", &[]), step("b", "two", &["a"])]).unwrap();
    let base = |s: &PlanStep| match &s.place {
        PlaceSpec::Branch { base, .. } => base.clone(),
        _ => None,
    };
    assert_eq!(base(&steps[0]), None);
    assert_eq!(base(&steps[1]).as_deref(), Some("one"));
}

#[test]
fn nothing_starts_before_the_approval_of_what_the_user_saw() {
    let t = Threads::memory();
    let id = t
        .propose(
            None,
            &new_thread("Login"),
            None,
            vec![step("a", "one", &[])],
        )
        .unwrap();
    assert!(ready(&plan(&t)).is_none());
    let again = t.propose(
        Some(&id),
        &new_thread("x"),
        None,
        vec![step("b", "two", &[])],
    );
    assert_eq!(again.unwrap(), id);
    assert_eq!(t.approve_plan(&id, 1), Err(Denied::Changed));
    assert_eq!(t.approve_plan("none", 2), Err(Denied::NotFound));
    t.approve_plan(&id, 2).unwrap();
    assert_eq!(ready(&plan(&t)).unwrap().id, "b");
    assert_eq!(
        plan(&t).steps.len(),
        1,
        "a step that did not start is replaced"
    );
}

#[tokio::test]
async fn an_accepted_step_lets_the_next_one_start_and_the_last_one_ends_the_plan() {
    let (t, id, a) = running().await;
    assert!(ready(&plan(&t)).is_none(), "b waits for a");
    assert!(!needs_bot(&t.list()[0], 0));
    assert!(t.took(&item(ItemKind::Review, &a, "Done.")));
    assert_eq!(state(&t, "a"), StepState::Review);
    assert!(needs_bot(&t.list()[0], 0));
    t.told(std::slice::from_ref(&id)).unwrap();
    let told = plan(&t).steps[0].told.unwrap();
    assert!(!needs_bot(&t.list()[0], told), "told once");
    assert!(
        needs_bot(&t.list()[0], told + TELL_AGAIN),
        "a silent Bot is told again"
    );

    t.judge(&id, "a", &Verdict::Accept, "Good.", false).unwrap();
    assert_eq!(ready(&plan(&t)).unwrap().id, "b");
    let agent = FakeBackend::new();
    agent.run(&Launch::default()).await.unwrap();
    let b = agent.run(&Launch::default()).await.unwrap();
    t.started(&Started {
        terminal: &b,
        thread: Some(&id),
        title: "B",
        goal: None,
        by_bot: true,
        step: Some("b"),
        project: None,
        agent: None,
        opened: Some(false),
    })
    .unwrap();
    assert!(t.took(&item(ItemKind::Review, b.id.as_str(), "Done.")));
    t.judge(&id, "b", &Verdict::Accept, "Good.", false).unwrap();
    assert_eq!(plan(&t).state, PlanState::Done);
    assert!(
        !t.took(&item(ItemKind::Review, b.id.as_str(), "More.")),
        "after the end a review is the user's"
    );
}

#[tokio::test]
async fn the_bot_asks_for_two_changes_and_then_the_user_reviews() {
    let (t, id, a) = running().await;
    for _ in 0..MAX_CHANGES {
        assert!(t.took(&item(ItemKind::Review, &a, "Done.")));
        let s = t.judge(&id, "a", &Verdict::Change, "Fix", false).unwrap();
        assert_eq!(s.state, StepState::Review);
        t.step_goes_on(&a, false, "Fix").unwrap();
        assert_eq!(state(&t, "a"), StepState::Working);
    }
    assert!(t.took(&item(ItemKind::Review, &a, "Done.")));
    let s = t.judge(&id, "a", &Verdict::Change, "Fix", false).unwrap();
    assert_eq!(s.state, StepState::User);
    assert!(t.judge(&id, "a", &Verdict::Accept, "ok", false).is_err());

    // The user's own reply starts the count again, and the Bot hears it.
    t.step_goes_on(&a, true, "Use the other API").unwrap();
    assert_eq!(plan(&t).steps[0].changes, 0);
    assert!(needs_bot(&t.list()[0], 0));
    t.told(std::slice::from_ref(&id)).unwrap();
    assert_eq!(plan(&t).steps[0].reply, None);
}

#[tokio::test]
async fn a_second_failure_asks_the_user() {
    let (t, id, a) = running().await;
    let fail = item(ItemKind::Failed, &a, "It exited with code 1.");
    assert!(
        t.took(&fail) && t.took(&fail),
        "one dead agent is one failure"
    );
    assert_eq!(plan(&t).steps[0].failures, 1);
    assert_eq!(plan(&t).state, PlanState::Active);
    assert!(t.judge(&id, "a", &Verdict::Accept, "ok", false).is_err());
    t.judge(&id, "a", &Verdict::Change, "Again", false).unwrap();
    t.retarget(&a, "new").unwrap();
    t.step_goes_on("new", false, "Again").unwrap();
    assert!(t.took(&item(ItemKind::Failed, "new", "Code 1.")));
    let p = plan(&t);
    assert_eq!(p.state, PlanState::Asking);
    assert!(p.why.unwrap().contains("failed twice"));
    assert!(!needs_bot(&t.list()[0], u64::MAX));

    t.approve_plan(&id, p.revision).unwrap();
    assert_eq!(plan(&t).steps[0].failures, 0);
    assert!(needs_bot(&t.list()[0], 0), "the Bot looks at it again");
}

#[tokio::test]
async fn a_stopped_plan_starts_and_takes_nothing() {
    let (t, id, a) = running().await;
    t.stop_plan(&id).unwrap();
    assert!(!t.list()[0].done, "its Task still works");
    assert!(!t.took(&item(ItemKind::Review, &a, "Done.")));
    assert!(ready(&plan(&t)).is_none());

    let (t, _, a) = running().await;
    t.closed(&a, "closed").unwrap();
    assert_eq!(plan(&t).state, PlanState::Stopped, "a closed step ends it");

    let t = Threads::memory();
    let id = t
        .propose(
            None,
            &new_thread("Login"),
            None,
            vec![step("a", "one", &[])],
        )
        .unwrap();
    t.stop_plan(&id).unwrap();
    assert!(t.list()[0].done, "a refused plan leaves no open Thread");
}

#[tokio::test]
async fn a_done_thread_ends_its_plan_and_a_waiting_step_never_starts() {
    let (t, id, terminal) = running().await;
    t.user_accepts(&terminal).unwrap();
    assert!(t.step_waits(&id, "b"));
    t.end_plan(&id).unwrap();
    assert!(!t.step_waits(&id, "b"));
    assert!(ready(&plan(&t)).is_none());
    assert_eq!(plan(&t).state, PlanState::Stopped);
    assert!(!t.mark_done(&id).unwrap(), "a Task is open");
    t.closed(&terminal, "closed").unwrap();
    assert!(t.mark_done(&id).unwrap());
    t.reopen(&id).unwrap();
    assert!(ready(&plan(&t)).is_none(), "Open Again starts no step");
    assert_eq!(t.approve_plan(&id, plan(&t).revision), Err(Denied::Changed));
}

#[tokio::test]
async fn a_start_in_a_thread_waits_for_its_close() {
    let (t, id, _) = running().await;
    let held = t.hold(&id).await;
    let wait = std::time::Duration::from_millis(20);
    assert!(tokio::time::timeout(wait, t.hold(&id)).await.is_err());
    drop(held);
    assert!(tokio::time::timeout(wait, t.hold(&id)).await.is_ok());
}

#[test]
fn a_plan_shows_the_agent_of_each_step_and_its_thread_keeps_one() {
    let t = Threads::memory();
    let new = NewThread {
        agent: Some("codex"),
        ..new_thread("Login")
    };
    let mut steps = vec![step("a", "one", &[]), step("b", "two", &[])];
    steps[1].agent = Some("claude-code".into());
    t.propose(None, &new, None, steps).unwrap();
    let thread = t.list().remove(0);
    assert_eq!(thread.agent.as_deref(), Some("codex"));
    let text = outline(&thread).unwrap();
    assert!(text.contains("**A** (app, branch one, on Codex)"), "{text}");
    assert!(text.contains("branch two, on Claude Code"), "{text}");
}
