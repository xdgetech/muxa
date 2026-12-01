//! Folders to offer for the first Workspace: the usual homes of git repos
//! under the home folder.

use std::path::Path;

use muxa_protocol::v2::SuggestedRoot;

/// Looked for under the home folder, in this order.
const CANDIDATES: [&str; 6] = ["Projects", "src", "code", "dev", "work", "git"];

/// Each candidate that holds git repos directly and that no Workspace
/// already uses as its root.
pub fn suggested(home: &Path, used: &[&Path]) -> Vec<SuggestedRoot> {
    CANDIDATES
        .iter()
        .filter_map(|name| {
            let dir = home.join(name);
            let taken = used.iter().any(|u| same(u, &dir));
            let repos = repos_in(&dir);
            (!taken && repos > 0).then(|| SuggestedRoot {
                path: format!("~/{name}"),
                repos,
            })
        })
        .collect()
}

/// Folders directly in `dir` with a `.git` (a folder, or a file in a worktree).
fn repos_in(dir: &Path) -> u32 {
    let Ok(entries) = std::fs::read_dir(dir) else {
        return 0;
    };
    let count = entries
        .filter_map(Result::ok)
        .filter(|e| e.path().join(".git").exists())
        .count();
    u32::try_from(count).unwrap_or(u32::MAX)
}

fn same(a: &Path, b: &Path) -> bool {
    match (a.canonicalize(), b.canonicalize()) {
        (Ok(a), Ok(b)) => a == b,
        _ => a == b,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn folders_with_repos_are_offered_unless_a_workspace_uses_them() {
        let home = std::env::temp_dir().join(format!("muxa-roots-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&home);
        for repo in ["Projects/a", "Projects/b", "src/c", "code/not-a-repo"] {
            std::fs::create_dir_all(home.join(repo)).unwrap();
        }
        std::fs::create_dir_all(home.join("Projects/a/.git")).unwrap();
        std::fs::write(home.join("Projects/b/.git"), "gitdir: x").unwrap();
        std::fs::create_dir_all(home.join("src/c/.git")).unwrap();

        let all = suggested(&home, &[]);
        assert_eq!(
            all,
            [
                SuggestedRoot {
                    path: "~/Projects".into(),
                    repos: 2
                },
                SuggestedRoot {
                    path: "~/src".into(),
                    repos: 1
                },
            ]
        );
        let src = home.join("src");
        let left = suggested(&home, &[src.as_path()]);
        assert_eq!(left.len(), 1);
        assert_eq!(left[0].path, "~/Projects");
        std::fs::remove_dir_all(&home).unwrap();
    }
}
