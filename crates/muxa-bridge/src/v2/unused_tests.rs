use std::sync::Arc;

use muxa_backend::fake::FakeBackend;
use muxa_backend::{Labels, Launch, SessionBackend};
use muxa_protocol::v2::{Paused, PlaceKind, Thread};
use muxa_server::Inbox;
use muxa_server::holds::holds;
use muxa_server::tasks::{DIR, PLACES};

use super::*;
use crate::v2::adopt::tests::{git, repo, temp};
use crate::v2::place_records::{self, PlaceRecord};
use crate::v2::simulators::tests::{deleted, fake, udid};

const FORCE: UnusedAsk = UnusedAsk {
    worktrees: true,
    simulators: false,
    force: true,
};
const SAFE: UnusedAsk = UnusedAsk {
    force: false,
    ..FORCE
};

struct Host {
    root: PathBuf,
    main: PathBuf,
    config: Config,
    backend: FakeBackend,
    paused: Vec<Paused>,
    threads: Vec<Thread>,
    simctl: Simctl,
}

/// A repo with an `origin` that has its first commit.
fn host(name: &str) -> Host {
    let root = temp(&format!("unused-{name}")).canonicalize().unwrap();
    let main = root.join("r");
    repo(&main);
    let origin = root.join("origin.git");
    git(&root, &["init", "-q", "--bare", origin.to_str().unwrap()]);
    git(
        &main,
        &["remote", "add", "origin", origin.to_str().unwrap()],
    );
    git(&main, &["push", "-q", "origin", "HEAD"]);
    let file = root.join("workspaces.toml");
    let text = format!(
        "[[workspace]]\nname = \"w\"\nroot = \"{}\"\n",
        root.display()
    );
    std::fs::write(&file, text).unwrap();
    Host {
        config: Config {
            state_dir: Some(root.join("state")),
            workspaces: Some(file),
            home: None,
        },
        simctl: Simctl(root.join("no-xcrun")),
        root,
        main,
        backend: FakeBackend::new(),
        paused: Vec::new(),
        threads: Vec::new(),
    }
}

impl Host {
    fn worktree(&self, branch: &str) -> PathBuf {
        let path = self.root.join(".worktrees").join(format!("r-{branch}"));
        let at = path.to_str().unwrap();
        git(&self.main, &["worktree", "add", "-q", "-b", branch, at]);
        path
    }

    fn task_worktree(&self, branch: &str) -> PathBuf {
        let path = self.worktree(branch);
        place_records::update(self.config.state_dir.as_ref().unwrap(), |l| {
            l.put(PlaceRecord {
                workspace: "w".into(),
                kind: PlaceKind::Branch,
                path: path.clone(),
                branch: Some(branch.into()),
                build: vec![],
                made: 1,
                ended_since: None,
            })
        })
        .unwrap();
        path
    }

    async fn holds(&self) -> Holds {
        let inbox = Arc::new(Inbox::memory());
        let mut h = holds(&self.backend, &inbox, &self.paused).await.unwrap();
        h.add_threads(&self.backend, &self.threads).await.unwrap();
        h
    }

    async fn plan(&self, ask: UnusedAsk) -> DiskUnused {
        plan(&self.config, &self.holds().await, &self.simctl, ask)
            .await
            .unwrap()
    }

    async fn remove(&self, ask: UnusedAsk, planned: DiskUnused) -> DiskUnused {
        let holds = self.holds().await;
        remove(&self.config, &holds, &self.simctl, ask, planned)
            .await
            .unwrap()
    }

    fn has_branch(&self, branch: &str) -> bool {
        let name = format!("refs/heads/{branch}");
        let out = std::process::Command::new("git")
            .arg("-C")
            .arg(&self.main)
            .args(["show-ref", "--verify", "-q", &name])
            .status();
        out.unwrap().success()
    }
}

fn commit(dir: &Path, file: &str) {
    std::fs::write(dir.join(file), "y\n").unwrap();
    git(dir, &["add", "."]);
    let id = ["-c", "user.name=t", "-c", "user.email=t@t"];
    let mut args = id.to_vec();
    args.extend(["commit", "-q", "-m", "c"]);
    git(dir, &args);
}

fn row<'a>(all: &'a DiskUnused, path: &Path) -> &'a UnusedWorktree {
    let p = path.display().to_string();
    let found = all.worktrees.iter().find(|w| w.row.path == p);
    found.unwrap_or_else(|| panic!("no row {p} in {all:?}"))
}

fn why(all: &DiskUnused, path: &Path) -> String {
    let w = row(all, path);
    assert!(!w.remove, "{w:?}");
    w.row.why.clone().unwrap()
}

#[tokio::test]
async fn force_shows_what_is_lost_and_keeps_every_branch() {
    let h = host("force");
    let merged = h.task_worktree("merged");
    let dirty = h.task_worktree("dirty");
    std::fs::create_dir_all(dirty.join("new")).unwrap();
    std::fs::write(dirty.join("new/a.txt"), "x\n").unwrap();
    std::fs::write(dirty.join("new/b.txt"), "x\n").unwrap();
    let ahead = h.task_worktree("ahead");
    commit(&ahead, "a.txt");
    commit(&ahead, "b.txt");
    std::fs::remove_file(ahead.join("a.txt")).unwrap();

    let safe = h.plan(SAFE).await;
    assert!(row(&safe, &merged).remove);
    assert!(why(&safe, &dirty).contains("uncommitted"));
    assert!(why(&safe, &ahead).contains("--force"));

    let all = h.plan(FORCE).await;
    let losses = |path: &Path| row(&all, path).losses.unwrap();
    assert_eq!(
        losses(&dirty),
        WorkLosses {
            files: 2,
            deleted: 0,
            commits: 0
        }
    );
    assert_eq!(
        losses(&ahead),
        WorkLosses {
            files: 0,
            deleted: 1,
            commits: 2
        }
    );
    assert!(merged.exists() && dirty.exists(), "a plan removes nothing");

    let done = h.remove(FORCE, all).await;
    assert!(done.worktrees.iter().all(|w| w.remove), "{done:?}");
    for path in [&merged, &dirty, &ahead] {
        assert!(!path.exists());
    }
    for branch in ["merged", "dirty", "ahead"] {
        assert!(h.has_branch(branch), "{branch}");
    }
    let state = h.config.state_dir.as_ref().unwrap();
    assert!(place_records::read(state).unwrap().places.is_empty());
    assert!(h.main.join(".git").exists());
}

#[tokio::test]
async fn whatever_is_in_use_stays_also_with_force() {
    let mut h = host("used");
    let live = h.task_worktree("live");
    let mut labels = Labels::new();
    labels.insert(DIR.into(), live.display().to_string());
    let launch = Launch {
        argv: vec!["agent".into()],
        labels,
        ..Launch::default()
    };
    h.backend.run(&launch).await.unwrap();
    let paused = h.task_worktree("paused");
    let places = serde_json::json!([{"kind": "branch", "path": paused, "branch": "paused"}]);
    h.paused = vec![
        serde_json::from_value(serde_json::json!({
            "terminal": {"id": "t9", "live": false, "cols": 80, "rows": 24,
                         "labels": {PLACES: places.to_string()}},
            "paused_at": 1,
        }))
        .unwrap(),
    ];
    let threaded = h.task_worktree("threaded");
    let closed = h.task_worktree("closed");
    h.threads = vec![
        serde_json::from_value(serde_json::json!({
            "id": "th1", "title": "Fix it", "created": 1,
            "tasks": [
                {"terminal": "t7", "title": "a", "dir": threaded},
                {"terminal": "t8", "title": "b", "dir": closed, "closed": true},
            ],
        }))
        .unwrap(),
    ];
    let shell = h.task_worktree("shell");
    let mut process = std::process::Command::new("sleep")
        .arg("60")
        .current_dir(&shell)
        .spawn()
        .unwrap();
    let locked = h.task_worktree("locked");
    let at = locked.to_str().unwrap();
    git(&h.main, &["worktree", "lock", at]);
    // Not muxa's, and its index is new.
    let fresh = h.worktree("fresh");

    let all = h.plan(FORCE).await;
    process.kill().unwrap();
    process.wait().unwrap();
    assert!(why(&all, &live).contains("terminal"));
    assert!(why(&all, &paused).contains("paused Task"));
    assert!(why(&all, &threaded).contains("Fix it"));
    assert!(why(&all, &shell).contains(&format!("process {}", process.id())));
    assert!(why(&all, &locked).contains("locked"));
    assert!(why(&all, &fresh).contains("last day"));
    assert!(row(&all, &closed).remove);
}

#[tokio::test]
async fn work_that_starts_after_the_list_keeps_its_worktree() {
    let h = host("late");
    let tree = h.task_worktree("late");
    let other = h.task_worktree("other");
    let planned = h.plan(FORCE).await;
    assert!(row(&planned, &tree).remove);
    let mut labels = Labels::new();
    labels.insert(DIR.into(), tree.display().to_string());
    let launch = Launch {
        argv: vec!["agent".into()],
        labels,
        ..Launch::default()
    };
    h.backend.run(&launch).await.unwrap();
    let done = h.remove(FORCE, planned).await;
    assert!(why(&done, &tree).contains("terminal"));
    assert!(
        tree.exists() && !other.exists(),
        "one that stays stops nothing"
    );
}

#[tokio::test]
async fn work_that_no_branch_would_keep_stays_also_with_force() {
    let h = host("lost");
    let moved = h.task_worktree("moved");
    git(&moved, &["checkout", "-q", "-b", "by-hand"]);
    let detached = h.task_worktree("detached");
    git(&detached, &["checkout", "-q", "--detach"]);
    commit(&detached, "only-here.txt");
    let nested = h.task_worktree("nested");
    repo(&nested.join("tool"));
    let half = h.task_worktree("half");
    std::fs::remove_file(half.join(".git")).unwrap();
    // A folder that neither muxa nor git knows is not even listed.
    let unknown = h.root.join(".worktrees/unknown");
    std::fs::create_dir_all(&unknown).unwrap();

    let all = h.plan(FORCE).await;
    assert!(why(&all, &moved).contains("from moved to by-hand"));
    assert!(why(&all, &detached).contains("on no branch"));
    assert!(why(&all, &nested).contains("tool/"));
    assert!(why(&all, &half).contains("git cannot check it"));
    let p = unknown.display().to_string();
    assert!(!all.worktrees.iter().any(|w| w.row.path == p));
    h.remove(FORCE, all).await;
    for path in [&moved, &detached, &nested, &half, &unknown] {
        assert!(path.exists(), "{path:?}");
    }
}

#[tokio::test]
async fn a_host_without_xcode_says_so_and_still_lists_worktrees() {
    let mut h = host("xcode");
    let tree = h.task_worktree("merged");
    let both = UnusedAsk {
        simulators: true,
        ..FORCE
    };
    let all = h.plan(both).await;
    // A developer's Mac has Xcode; the fake path fails there too.
    assert!(all.simulators_off.unwrap().contains("Xcode is needed"));
    assert!(row(&h.plan(FORCE).await, &tree).remove);

    let old = "2026-01-01T00:00:00Z";
    h.simctl = fake(
        &h.root,
        serde_json::json!({"com.apple.CoreSimulator.SimRuntime.iOS-27-2": [
            {"udid": udid(1), "name": "App-QA-1", "state": "Shutdown", "isAvailable": true, "lastUsedAt": old},
        ]}),
    );
    let planned = h.plan(both).await;
    let mut broken = planned.clone();
    broken.worktrees.clear();
    let list = h.root.join("list.json");
    let listing = std::fs::read(&list).unwrap();
    std::fs::write(&list, "not json").unwrap();
    let failed = h.remove(both, broken).await;
    assert!(!failed.simulators[0].remove && failed.simulators[0].why.contains("again"));
    std::fs::write(&list, listing).unwrap();
    let done = h.remove(both, planned).await;
    assert_eq!(deleted(&h.root), [udid(1)]);
    assert!(done.simulators[0].remove && !tree.exists());
}
