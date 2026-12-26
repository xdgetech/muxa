//! Settings of Projects (ADR 0126).
use super::*;

fn change(h: &Host, value: serde_json::Value) -> Result<Settings, SettingsError> {
    let rev = h.store.view().unwrap().revision;
    h.store.update(&rev, vec![op(value)])
}

#[test]
fn a_project_is_added_changed_and_removed() {
    let h = host("projects");
    let before = text(&h);
    let project = json!({"name": "Shop", "description": "The web shop", "repos": ["app"]});
    let s = change(
        &h,
        json!({"op": "project-add", "workspace": "Work", "project": project}),
    )
    .unwrap();
    let work = s.workspaces.iter().find(|w| w.name == "Work").unwrap();
    assert_eq!(
        work.projects[0].description.as_deref(),
        Some("The web shop")
    );
    assert_eq!(work.projects[0].repos, ["app"]);
    assert!(text(&h).contains("[[workspace.project]]"));

    let again = json!({"op": "project-add", "workspace": "Work", "project": {"name": "Shop"}});
    assert!(change(&h, again).is_err());
    let taken = json!({"op": "project-add", "workspace": "Work",
                       "project": {"name": "Other", "repos": ["app"]}});
    let e = change(&h, taken).unwrap_err().to_string();
    assert!(e.contains("in a Project already"), "{e}");

    let s = change(
        &h,
        json!({"op": "project-update", "workspace": "Work", "project": {"name": "Shop"}}),
    )
    .unwrap();
    let work = s.workspaces.iter().find(|w| w.name == "Work").unwrap();
    assert_eq!(work.projects[0].description, None);
    assert!(work.projects[0].repos.is_empty());
    change(
        &h,
        json!({"op": "project-remove", "workspace": "Work", "name": "Shop"}),
    )
    .unwrap();
    assert_eq!(text(&h).trim_end(), before.trim_end());
}
