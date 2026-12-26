use muxa_backend::fake::FakeBackend;
use muxa_backend::{Launch, SessionBackend};

use super::*;

async fn task(b: &FakeBackend, title: &str) -> TerminalInfo {
    let labels = [
        ("muxa.kind", "task"),
        ("muxa.role", "agent"),
        ("muxa.title", title),
        ("muxa.dir", "/work/x"),
    ];
    let launch = Launch {
        labels: labels.map(|(k, v)| (k.to_owned(), v.to_owned())).into(),
        ..Launch::default()
    };
    b.run(&launch).await.unwrap()
}

fn start(threads: &Threads, t: &TerminalInfo, thread: Option<&str>) {
    let s = Started {
        terminal: t,
        thread,
        title: "Fix",
        goal: Some("Fix it"),
        by_bot: false,
        step: None,
        project: None,
        opened: Some(false),
    };
    threads.started(&s).unwrap();
}

#[tokio::test]
async fn a_thread_is_done_with_its_last_task_and_opens_with_a_new_one() {
    let (b, threads) = (FakeBackend::new(), Threads::memory());
    let (one, two, three) = (
        task(&b, "a").await,
        task(&b, "b").await,
        task(&b, "c").await,
    );
    start(&threads, &one, None);
    let id = threads.list()[0].id.clone();
    start(&threads, &two, Some(&id));
    start(&threads, &two, None);
    assert_eq!(threads.list().len(), 1, "a Task is in one Thread only");
    threads.closed(one.id.as_str(), "approved").unwrap();
    assert!(!threads.list()[0].done);
    threads.closed(two.id.as_str(), "closed").unwrap();
    assert!(threads.list()[0].done);
    start(&threads, &three, Some(&id));
    assert!(!threads.list()[0].done);
    let kinds: Vec<_> = threads.get(&id).unwrap().log;
    let kinds: Vec<_> = kinds.iter().map(|e| e.kind.as_str()).collect();
    assert_eq!(kinds, ["task", "task", "approved", "closed", "task"]);
}

#[tokio::test]
async fn a_restart_moves_the_task_and_its_log() {
    let (b, threads) = (FakeBackend::new(), Threads::memory());
    let t = task(&b, "a").await;
    start(&threads, &t, None);
    threads.retarget(t.id.as_str(), "new").unwrap();
    threads.said("new", "reply", Some("Go on")).unwrap();
    let r = threads.get(&threads.list()[0].id).unwrap();
    assert_eq!(r.thread.tasks[0].terminal, "new");
    assert!(r.log.iter().all(|e| e.terminal.as_deref() == Some("new")));
}

#[tokio::test]
async fn the_log_is_bounded_and_an_unsaved_change_is_not_kept() {
    let (b, threads) = (FakeBackend::new(), Threads::memory());
    let t = task(&b, "a").await;
    start(&threads, &t, None);
    let long = "あ".repeat(MAX_TEXT);
    for _ in 0..MAX_LOG + 5 {
        threads.said(t.id.as_str(), "reply", Some(&long)).unwrap();
    }
    let log = threads.get(&threads.list()[0].id).unwrap().log;
    assert_eq!(log.len(), MAX_LOG);
    assert!(log[0].text.as_ref().unwrap().len() <= MAX_TEXT);

    let full = Threads::new(Vec::new(), Box::new(|_| Err("full".into())));
    let s = Started {
        terminal: &t,
        thread: None,
        title: "Fix",
        goal: None,
        by_bot: false,
        step: None,
        project: None,
        opened: Some(false),
    };
    assert!(full.started(&s).is_err());
    assert!(full.list().is_empty());
}
