//! `[[workspace.project]]` (ADR 0126): the Projects of a Workspace. Each
//! keeps its own memory in the Library.

use std::collections::HashSet;

use serde::Deserialize;

/// In characters.
const MAX_DESCRIPTION: usize = 500;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Project {
    /// Also its folder in the Library.
    pub name: String,
    pub description: Option<String>,
    /// As `start-task` names them. One that is gone does no harm.
    pub repos: Vec<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct RawProject {
    name: String,
    description: Option<String>,
    #[serde(default)]
    repos: Vec<String>,
}

/// Pure. A repo is in one Project at most, so a Task's repo names its Project.
pub(super) fn check_all(raw: Vec<RawProject>) -> Result<Vec<Project>, String> {
    let (mut names, mut repos) = (HashSet::new(), HashSet::new());
    raw.into_iter()
        .map(|p| {
            super::library::folder_name(&p.name)
                .map_err(|r| format!("project name {:?} {r}", p.name))?;
            let at = |r: String| format!("project {:?}: {r}", p.name);
            if p.name.trim() != p.name {
                return Err(at("the name starts or ends with a space".into()));
            }
            // Its folder: macOS ignores case.
            if !names.insert(p.name.to_lowercase()) {
                return Err(format!("project {:?} appears twice", p.name));
            }
            let description = p
                .description
                .as_deref()
                .map(str::trim)
                .filter(|d| !d.is_empty())
                .map(str::to_owned);
            if description
                .as_ref()
                .is_some_and(|d| d.chars().count() > MAX_DESCRIPTION)
            {
                return Err(at(format!(
                    "description has more than {MAX_DESCRIPTION} characters"
                )));
            }
            for r in &p.repos {
                if r.trim().is_empty() {
                    return Err(at("a repo has no name".into()));
                }
                if !repos.insert(r.clone()) {
                    return Err(at(format!("repo {r:?} is in a Project already")));
                }
            }
            Ok(Project {
                name: p.name,
                description,
                repos: p.repos,
            })
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use std::path::Path;

    use crate::records::Workspaces;

    fn load(projects: &str) -> Result<Workspaces, String> {
        let root = std::env::temp_dir();
        let text = format!(
            "[[workspace]]\nname = \"w\"\nroot = \"{}\"\n{projects}",
            root.display()
        );
        Workspaces::parse(&text, Path::new("w.toml"), None).map_err(|e| e.to_string())
    }

    #[test]
    fn a_project_may_have_repos_or_none() {
        let all = load(
            "[[workspace.project]]\nname = \"muxa\"\ndescription = \" The app \"\nrepos = [\"app\"]\n\
             [[workspace.project]]\nname = \"経理\"\n",
        )
        .unwrap();
        let ws = &all.all()[0];
        assert_eq!(ws.projects[0].description.as_deref(), Some("The app"));
        assert_eq!(ws.projects[0].repos, ["app"]);
        assert_eq!(ws.project("経理").unwrap().repos.len(), 0);
        assert!(ws.project("gone").is_none());
    }

    #[test]
    fn names_are_folders_and_a_repo_has_one_project() {
        let project = |name: &str, repos: &str| {
            format!("[[workspace.project]]\nname = \"{name}\"\nrepos = [{repos}]\n")
        };
        for (bad, why) in [
            (project("../x", ""), "dot"),
            (project("a/b", ""), "slash"),
            (project("a ", ""), "space"),
            (project("A", "") + &project("a", ""), "twice"),
            (project("a", "\"r\"") + &project("b", "\"r\""), "already"),
        ] {
            let e = load(&bad).unwrap_err();
            assert!(e.contains(why), "{e}");
        }
    }
}
