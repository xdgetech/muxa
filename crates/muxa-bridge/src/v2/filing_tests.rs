use super::*;

fn all(name: &str) -> (PathBuf, Workspaces) {
    let dir = std::env::temp_dir().join(format!("muxa-filing-{}-{name}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(dir.join("home")).unwrap();
    let dir = dir.canonicalize().unwrap();
    let file = dir.join("workspaces.toml");
    let root = dir.join("home");
    let text = format!(
        "[[workspace]]\nname = \"home\"\nroot = \"{0}\"\n\
         [[workspace.project]]\nname = \"Tax\"\ndescription = \"Receipts\"\n\
         [[workspace]]\nname = \"work\"\nroot = \"{0}\"\n",
        root.display()
    );
    std::fs::write(&file, text).unwrap();
    let all = Workspaces::load(&file, None).unwrap();
    (dir, all)
}

/// `Ok` is the one place muxa sends to, `Err` the places it asks about.
fn of(v: serde_json::Value, all: &Workspaces) -> Result<String, Vec<String>> {
    let line = |p: FilingPlace| match p.project {
        Some(project) => format!("{}/{project}", p.workspace),
        None => p.workspace,
    };
    match checked(serde_json::from_value(v).unwrap(), all) {
        Found::Sure(p) => Ok(line(p)),
        Found::Ask(places, _) => Err(places.into_iter().map(line).collect()),
    }
}

#[test]
fn only_one_known_place_the_run_is_sure_of_is_sent_to() {
    let (dir, all) = all("checked");
    let tax = serde_json::json!({"workspace": "home", "project": "Tax"});
    let work = serde_json::json!({"workspace": "work"});
    let run = |sure: bool, places: &[&serde_json::Value]| {
        of(serde_json::json!({"sure": sure, "places": places}), &all)
    };
    assert_eq!(run(true, &[&tax]), Ok("home/Tax".to_owned()));
    assert_eq!(run(false, &[&tax]), Err(vec!["home/Tax".to_owned()]));
    assert_eq!(
        run(true, &[&tax, &work]),
        Err(vec!["home/Tax".to_owned(), "work".to_owned()])
    );
    // What the run made up is never sent to.
    let gone = serde_json::json!({"workspace": "gone"});
    assert_eq!(run(true, &[&gone]), Err(vec![]));
    let wrong = serde_json::json!({"workspace": "work", "project": "Tax"});
    assert_eq!(run(true, &[&wrong]), Err(vec!["work".to_owned()]));
    std::fs::remove_dir_all(dir).unwrap();
}

#[test]
fn the_brief_has_the_message_and_the_places_as_data() {
    let (dir, all) = all("brief");
    let text = brief(&all, "Collect \"October\"\n```\nreceipts", 0);
    assert!(
        text.contains(r#"{"message":"Collect \"October\"\n```\nreceipts"}"#),
        "{text}"
    );
    assert!(text.contains("\"description\": \"Receipts\""), "{text}");
    let text_with = brief(&all, "Fix this", 2);
    assert!(
        text_with.contains("\"images_you_cannot_see\":2"),
        "{text_with}"
    );
    // Paths and logins stay out.
    assert!(!text.contains(dir.to_str().unwrap()), "{text}");
    std::fs::remove_dir_all(dir).unwrap();
}
