use std::time::{Duration, Instant};

use super::*;
use crate::v2::adopt::tests::{git as run_git, repo, temp};

struct Fixture {
    root: PathBuf,
    main: PathBuf,
    state: PathBuf,
}

fn fixture(name: &str) -> Fixture {
    let root = temp(&format!("removal-{name}")).canonicalize().unwrap();
    let main = root.join("r");
    repo(&main);
    Fixture {
        state: root.join("state"),
        root,
        main,
    }
}

impl Fixture {
    fn worktree(&self, branch: &str) -> PathBuf {
        let path = self.root.join(".worktrees").join(format!("r-{branch}"));
        let at = path.to_str().unwrap();
        run_git(&self.main, &["worktree", "add", "-q", "-b", branch, at]);
        path
    }

    async fn removal(&self, path: &Path, branch: &str) -> Removal {
        Removal {
            main: self.main.clone(),
            path: path.to_owned(),
            moved: aside(path).unwrap(),
            branch: Some(Branch {
                name: branch.into(),
                tip: tip(&self.main, branch).await.unwrap().unwrap(),
            }),
            at: 1,
        }
    }

    async fn has_branch(&self, branch: &str) -> bool {
        tip(&self.main, branch).await.unwrap().is_some()
    }

    /// Waits for the thread that deletes the files.
    fn settled(&self) {
        let end = Instant::now() + Duration::from_secs(20);
        while !read(&self.state).unwrap().is_empty() {
            assert!(Instant::now() < end, "{:?}", read(&self.state).unwrap());
            std::thread::sleep(Duration::from_millis(20));
        }
        let left = std::fs::read_dir(self.root.join(".worktrees")).unwrap();
        let left: Vec<_> = left.map(|e| e.unwrap().file_name()).collect();
        assert!(
            !left.iter().any(|n| n.to_string_lossy().starts_with(PREFIX)),
            "{left:?}"
        );
    }
}

#[tokio::test]
async fn a_host_that_stopped_while_deleting_files_goes_on_later() {
    let f = fixture("half");
    let tree = f.worktree("fix");
    let r = f.removal(&tree, "fix").await;
    start(Some(&f.state), &r).unwrap();
    std::fs::remove_file(r.moved.join(".git")).unwrap();
    assert!(!tree.exists() && r.moved.exists());

    resume(&f.state).await;
    f.settled();
    assert!(!listed(&f.main, &tree).await.unwrap());
    assert!(!f.has_branch("fix").await);
}

#[tokio::test]
async fn a_host_that_stopped_before_the_rename_removed_nothing() {
    let f = fixture("early");
    let tree = f.worktree("fix");
    let r = f.removal(&tree, "fix").await;
    update(&f.state, |l| l.push(r)).unwrap();
    std::fs::write(tree.join("new.txt"), "work\n").unwrap();

    resume(&f.state).await;
    f.settled();
    assert!(tree.join("new.txt").exists() && f.has_branch("fix").await);
}

#[tokio::test]
async fn a_worktree_made_again_and_a_branch_that_moved_on_stay() {
    let f = fixture("again");
    let again = f.worktree("again");
    let r = f.removal(&again, "again").await;
    start(Some(&f.state), &r).unwrap();
    let at = again.to_str().unwrap();
    run_git(&f.main, &["worktree", "add", "-q", "-f", at, "again"]);

    let ahead = f.worktree("ahead");
    let r = f.removal(&ahead, "ahead").await;
    start(Some(&f.state), &r).unwrap();
    let tree = ["commit-tree", "HEAD^{tree}", "-m", "more"];
    let out = std::process::Command::new("git")
        .arg("-C")
        .arg(&f.main)
        .args(["-c", "user.name=t", "-c", "user.email=t@t"])
        .args(tree)
        .output()
        .unwrap();
    let commit = String::from_utf8(out.stdout).unwrap();
    run_git(&f.main, &["update-ref", "refs/heads/ahead", commit.trim()]);

    resume(&f.state).await;
    f.settled();
    assert!(again.join(".git").exists() && f.has_branch("again").await);
    assert!(!ahead.exists() && f.has_branch("ahead").await);
}

#[tokio::test]
async fn a_damaged_record_deletes_nothing() {
    let f = fixture("damaged");
    let tree = f.worktree("fix");
    let mut r = f.removal(&tree, "fix").await;
    r.moved = f.main.clone();
    r.path = f.root.join("gone");
    update(&f.state, |l| l.push(r)).unwrap();
    resume(&f.state).await;
    f.settled();
    assert!(f.main.join(".git").exists() && tree.exists());
}

#[tokio::test]
async fn a_locked_worktree_stays_and_read_only_folders_go() {
    let f = fixture("locked");
    let locked = f.worktree("locked");
    run_git(&f.main, &["worktree", "lock", locked.to_str().unwrap()]);
    let why = remove(Some(&f.state), &f.main, &locked, None)
        .await
        .unwrap_err();
    assert!(why.contains("locked"), "{why}");
    assert!(locked.join(".git").exists());

    let tree = f.worktree("cache");
    let cache = tree.join("mod/pkg");
    std::fs::create_dir_all(&cache).unwrap();
    std::fs::write(cache.join("a.go"), "x").unwrap();
    std::fs::set_permissions(&cache, std::fs::Permissions::from_mode(0o500)).unwrap();
    remove(Some(&f.state), &f.main, &tree, None).await.unwrap();
    f.settled();
    assert!(!tree.exists() && f.has_branch("cache").await);
}
