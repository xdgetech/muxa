use muxa_protocol::v2::{Thread, ThreadEntry};

use super::*;

fn project(name: &str, repos: &[&str]) -> ProjectSpec {
    ProjectSpec {
        name: name.into(),
        description: None,
        repos: repos.iter().map(|r| (*r).to_owned()).collect(),
    }
}

fn read(repo: &str) -> PlaceSpec {
    PlaceSpec::Read { repo: repo.into() }
}

#[test]
fn the_first_repo_names_the_project() {
    let all = [project("Shop", &["app", "group/lib"]), project("Tax", &[])];
    let of = |places: &[PlaceSpec]| of_repo("/w", &all, places);
    assert_eq!(of(&[read("app")]).as_deref(), Some("Shop"));
    assert_eq!(of(&[read("/w/group/lib")]).as_deref(), Some("Shop"));
    assert_eq!(of(&[read("other"), read("app")]), None);
    assert_eq!(of(&[PlaceSpec::Folder]), None);
    assert_eq!(of(&[PlaceSpec::AllRead]), None);
}

fn record(log: &[(&str, &str)]) -> ThreadRecord {
    ThreadRecord {
        outputs: Vec::new(),
        thread: Thread {
            id: "th1".into(),
            workspace: Some("w".into()),
            project: None,
            agent: None,
            title: "Login".into(),
            created: 1,
            done: false,
            tasks: Vec::new(),
            plan: None,
        },
        log: log
            .iter()
            .map(|(kind, text)| ThreadEntry {
                at: 1,
                kind: (*kind).into(),
                text: Some((*text).into()),
                terminal: None,
            })
            .collect(),
    }
}

#[test]
fn a_new_task_reads_the_goal_and_what_the_user_said() {
    assert_eq!(background(&record(&[])), None);
    let text = background(&record(&[
        ("task", "Fix the login"),
        ("review", "It is done"),
        ("reply", "Use a passkey\nnot a code"),
        ("message", "And test it"),
        ("task", "Test it"),
    ]))
    .unwrap();
    assert!(text.contains("Its goal:\n\nFix the login\n"), "{text}");
    let said = "- Use a passkey\n  not a code\n- And test it\n";
    assert!(text.ends_with(said), "{text}");
    assert!(!text.contains("It is done"));
}

#[test]
fn a_long_thread_keeps_the_newest() {
    let long = "x".repeat(MAX_BACKGROUND - 10);
    let text = background(&record(&[
        ("message", "the oldest"),
        ("message", &long),
        ("reply", "new"),
    ]));
    let text = text.unwrap();
    assert!(text.contains("- new\n") && !text.contains("- the oldest"));
}
