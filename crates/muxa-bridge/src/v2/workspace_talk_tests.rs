use serde_json::json;

use super::*;

#[test]
fn actions_are_the_two_known_ones() {
    let ok = checked(vec![
        json!({"op": "start-task", "title": "Fix", "goal": "g",
               "place": {"kind": "branch", "repo": "app", "branch": "fix/x"},
               "images": [".muxa/uploads/a.png"]}),
        json!({"op": "reply", "task": "t1", "text": "Add a test"}),
    ])
    .unwrap();
    assert_eq!(ok.len(), 2);
    for bad in [
        json!({"op": "approve", "task": "t1"}),
        json!({"op": "reply", "task": "t1"}),
        json!({"op": "reply", "task": "t1", "text": "x", "force": true}),
        json!({"op": "start-task", "title": "Fix", "goal": "g"}),
    ] {
        let why = checked(vec![bad.clone()]).unwrap_err();
        assert!(why.starts_with("actions[0]"), "{bad}: {why}");
    }
    let many = vec![json!({"op": "reply", "task": "t", "text": "x"}); MAX_ACTIONS + 1];
    assert!(checked(many).is_err());
}

#[test]
fn the_brief_names_the_repos_and_the_memory() {
    let text = brief("w", &["app".into(), "site".into()], "Prefers small PRs.");
    for part in [
        "app, site",
        "Prefers small PRs.",
        "start-task",
        "Image: .muxa/uploads/",
        "File: .muxa/uploads/",
        TURN,
        CHECK,
    ] {
        assert!(text.contains(part), "{part}");
    }
    assert!(brief("w", &[], " ").contains("(nothing yet)"));
}
