use muxa_protocol::settings::ProjectSpec;

use super::*;

fn workspace(name: &str, projects: &[&str]) -> Workspace {
    let project = |p: &&str| ProjectSpec {
        name: (*p).to_owned(),
        ..serde_json::from_value(serde_json::json!({"name": p, "repos": []})).unwrap()
    };
    Workspace {
        projects: projects.iter().map(project).collect(),
        ..serde_json::from_value(serde_json::json!({
            "name": name, "root": "/w", "repos": [], "loop": null, "connections": [],
        }))
        .unwrap()
    }
}

fn place(workspace: &str, project: Option<&str>) -> FilingPlace {
    FilingPlace {
        workspace: workspace.to_owned(),
        project: project.map(str::to_owned),
    }
}

#[test]
fn a_tag_names_a_workspace_or_a_project() {
    let all = [
        workspace("Acme", &["Shop app", "Site"]),
        workspace("Home", &["Site"]),
    ];
    let of = |text: &str| tagged(text, &all);
    assert_eq!(
        of("fix the search #shop-app now"),
        (
            "fix the search now".to_owned(),
            vec![place("Acme", Some("Shop app"))]
        )
    );
    assert_eq!(of("#home pay rent").1, [place("Home", None)]);
    assert_eq!(
        of("new page #site").1,
        [place("Acme", Some("Site")), place("Home", Some("Site"))]
    );
    assert_eq!(
        of("see #12\nand # 3"),
        ("see #12\nand # 3".to_owned(), vec![])
    );
}

#[test]
fn the_oldest_sent_message_makes_room() {
    let f = Filings::memory();
    let first = f.add("a".into(), &[], FilingState::Sent).unwrap();
    for _ in 1..MAX_KEPT {
        f.add("b".into(), &[], FilingState::Choose).unwrap();
    }
    f.add("c".into(), &[], FilingState::Finding).unwrap();
    assert_eq!(f.get(&first.id), None);
    let (code, _) = f.add("d".into(), &[], FilingState::Finding).unwrap_err();
    assert_eq!(code, ErrorCode::Conflict);
    let ids: std::collections::BTreeSet<_> = f.list().into_iter().map(|f| f.id).collect();
    assert_eq!(ids.len(), MAX_KEPT);
}
