use std::os::unix::fs::symlink;
use std::sync::Arc;

use base64::Engine;
use base64::engine::general_purpose::STANDARD;
use muxa_backend::fake::FakeBackend;
use muxa_backend::{Launch, SessionBackend, TerminalInfo};
use muxa_server::threads::Started;

use super::*;
use crate::v2::adopt::tests::{git, repo, temp};

struct World {
    base: PathBuf,
    main: PathBuf,
    tree: PathBuf,
    backend: FakeBackend,
    copies: Arc<OutputCopies>,
    threads: Threads,
}

fn started<'a>(terminal: &'a TerminalInfo, thread: Option<&'a str>) -> Started<'a> {
    Started {
        terminal,
        thread,
        title: "Fix",
        goal: None,
        by_bot: false,
        step: None,
        project: None,
        agent: None,
        opened: None,
    }
}

impl World {
    /// A repo that ignores `shots/`, with the worktree of `fix/login`.
    fn new(name: &str, max_thread: u64) -> Self {
        let base = temp(&format!("copies-{name}"));
        let main = base.join("app");
        repo(&main);
        fs::write(main.join(".gitignore"), "shots/\n.env\n").unwrap();
        git(&main, &["add", "."]);
        git(&main, &["commit", "-q", "-m", "ignore"]);
        let tree = crate::v2::git::worktree_path(&main, "fix/login");
        let at = tree.to_str().unwrap();
        git(&main, &["worktree", "add", "-q", "-b", "fix/login", at]);
        let state = base.join("state");
        let copies = Arc::new(OutputCopies {
            max_thread,
            ..OutputCopies::new(Some(&state))
        });
        World {
            threads: thread_store::open(Some(&state), &copies),
            backend: FakeBackend::new(),
            copies,
            base,
            main,
            tree,
        }
    }

    async fn terminal(&self) -> TerminalInfo {
        let labels = [
            ("muxa.dir", self.tree.to_str().unwrap()),
            ("muxa.branch", "fix/login"),
        ];
        let launch = Launch {
            labels: labels.map(|(k, v)| (k.to_owned(), v.to_owned())).into(),
            ..Launch::default()
        };
        self.backend.run(&launch).await.unwrap()
    }

    /// A Task in `thread`, or in a new one: its terminal.
    async fn task(&self, thread: Option<&str>) -> String {
        let terminal = self.terminal().await;
        self.threads.started(&started(&terminal, thread)).unwrap();
        terminal.id.as_str().to_owned()
    }

    fn write(&self, rel: &str, bytes: &[u8]) {
        let file = self.tree.join(rel);
        fs::create_dir_all(file.parent().unwrap()).unwrap();
        fs::write(file, bytes).unwrap();
    }

    fn record(&self, terminal: &str, files: &[&str]) -> Vec<String> {
        let files: Vec<String> = files.iter().map(|f| (*f).to_owned()).collect();
        self.threads.reviewed(terminal, &files, &[]).unwrap();
        files
    }

    async fn review(&self, terminal: &str, files: &[&str]) {
        let files = self.record(terminal, files);
        self.copies.replace(&self.threads, terminal, &files).await;
    }

    async fn copy(&self, terminal: &str, rel: &str) -> Option<Vec<u8>> {
        let at = self.threads.output_place(terminal)?;
        self.copies.read(&at, rel).await.map(|f| f.bytes)
    }

    /// What `thread-output` answers.
    async fn open(&self, terminal: &str, path: &str) -> Result<Vec<u8>, String> {
        let at = self.threads.output_place(terminal).unwrap();
        let read = output::read(&self.copies, &at, path).await;
        let c = read.map_err(|e| e.to_string())?;
        Ok(match c.data {
            Some(data) => STANDARD.decode(data).unwrap(),
            None => c.text.unwrap().into_bytes(),
        })
    }

    fn thread_dir(&self, id: &str) -> PathBuf {
        self.base.join("state").join(FOLDER).join(id)
    }

    /// The start of the daemon: long enough to copy what has no copy.
    async fn watched(&self) {
        let watch = self.copies.watch(&self.threads);
        let _ = tokio::time::timeout(Duration::from_millis(700), watch).await;
    }
}

impl Drop for World {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.base);
    }
}

#[tokio::test]
async fn an_ignored_image_opens_after_its_worktree_is_gone() {
    let w = World::new("ignored", MAX_THREAD);
    let t = w.task(None).await;
    w.write("shots/a.png", &[1, 0, 2]);
    w.write("plan.md", b"# Reviewed");
    w.review(&t, &["./shots/a.png", "plan.md"]).await;

    w.write("plan.md", b"# Later");
    assert_eq!(w.open(&t, "plan.md").await.unwrap(), b"# Reviewed");
    let at = w.tree.to_str().unwrap();
    git(&w.main, &["worktree", "remove", "--force", at]);
    assert!(!w.tree.exists());
    assert_eq!(w.open(&t, "./shots/a.png").await.unwrap(), [1, 0, 2]);
    assert_eq!(w.open(&t, "plan.md").await.unwrap(), b"# Reviewed");
}

#[tokio::test]
async fn secrets_and_files_outside_the_place_are_not_copied() {
    let w = World::new("secrets", MAX_THREAD);
    let t = w.task(None).await;
    w.write(".env", b"KEY=1");
    let outside = w.base.join("outside");
    fs::create_dir(&outside).unwrap();
    fs::write(outside.join("shot.png"), "private").unwrap();
    // Beside the worktree, so that `..` would find it.
    let beside = w.tree.parent().unwrap().join("private.md");
    fs::write(&beside, "private").unwrap();
    symlink(&beside, w.tree.join("link.md")).unwrap();
    symlink(&outside, w.tree.join("linked")).unwrap();
    symlink(".env", w.tree.join("env.md")).unwrap();
    w.write("x/ok.md", b"fine");
    let refused = [
        ".env",
        "link.md",
        "linked/shot.png",
        "env.md",
        "../private.md",
        "x/../../private.md",
        beside.to_str().unwrap(),
        "missing.md",
    ];
    w.review(&t, &[&refused[..], &["x/ok.md"]].concat()).await;

    let at = w.threads.output_place(&t).unwrap();
    let copies = fs::read_dir(w.copies.folder(&at).unwrap()).unwrap();
    let copied: Vec<_> = copies.map(|e| e.unwrap().file_name()).collect();
    assert_eq!(copied, ["x"], "one refusal stops no other file");
    assert!(w.copy(&t, "x/ok.md").await.is_some());
    for path in refused {
        assert!(w.open(&t, path).await.is_err(), "{path}");
    }
}

#[tokio::test]
async fn a_new_review_replaces_the_copies_of_its_task_only() {
    let w = World::new("replace", MAX_THREAD);
    let one = w.task(None).await;
    let two = w.task(Some("th1")).await;
    w.write("shots/a.png", b"old");
    w.write("shots/b.png", b"b");
    w.review(&one, &["shots/a.png", "shots/b.png"]).await;
    w.review(&two, &["shots/b.png"]).await;

    w.write("shots/a.png", b"new");
    w.review(&one, &["shots/a.png"]).await;
    assert_eq!(w.copy(&one, "shots/a.png").await.unwrap(), b"new");
    assert!(w.copy(&one, "shots/b.png").await.is_none());
    assert!(w.copy(&two, "shots/b.png").await.is_some());

    // An old copy never stands in for a file that could not be copied.
    fs::remove_file(w.tree.join("shots/a.png")).unwrap();
    w.review(&one, &["shots/a.png"]).await;
    assert!(w.copy(&one, "shots/a.png").await.is_none());
    w.review(&two, &[]).await;
    assert!(w.copy(&two, "shots/b.png").await.is_none());
}

#[tokio::test]
async fn copies_follow_a_restarted_agent_and_go_with_the_thread() {
    let w = World::new("gone", MAX_THREAD);
    let t = w.task(None).await;
    w.write("shots/a.png", b"a");
    w.review(&t, &["shots/a.png"]).await;
    w.threads.retarget(&t, "again").unwrap();
    assert_eq!(w.copy("again", "shots/a.png").await.unwrap(), b"a");

    // The host keeps 200 done Threads; the oldest goes first.
    w.threads.closed("again", "approved").unwrap();
    assert!(w.thread_dir("th1").is_dir());
    for _ in 0..200 {
        let t = w.task(None).await;
        w.threads.closed(&t, "approved").unwrap();
    }
    assert!(w.threads.get("th1").is_none());
    assert!(!w.thread_dir("th1").exists());
}

#[tokio::test]
async fn a_file_over_the_threads_limit_stays_at_its_source() {
    let w = World::new("limits", 10);
    let one = w.task(None).await;
    let two = w.task(Some("th1")).await;
    w.write("a.md", b"123456");
    w.write("b.md", b"12345");
    w.write("c.md", b"1234");
    w.review(&one, &["a.md", "b.md", "c.md"]).await;
    assert!(w.copy(&one, "a.md").await.is_some());
    assert!(w.copy(&one, "b.md").await.is_none(), "over the limit");
    assert!(w.copy(&one, "c.md").await.is_some(), "still fits");
    assert_eq!(w.open(&one, "b.md").await.unwrap(), b"12345");

    // The limit is for all Tasks together; a new review frees its old copies.
    w.review(&two, &["c.md"]).await;
    assert!(w.copy(&two, "c.md").await.is_none());
    w.review(&one, &["b.md"]).await;
    assert!(w.copy(&one, "b.md").await.is_some());
    w.review(&two, &["c.md"]).await;
    assert!(w.copy(&two, "c.md").await.is_some());
}

#[tokio::test]
async fn a_file_too_large_to_open_is_not_copied() {
    let w = World::new("large", MAX_THREAD);
    let t = w.task(None).await;
    w.write("big.md", &vec![b'x'; files::MAX_DOC as usize + 1]);
    w.write("ok.md", b"ok");
    w.review(&t, &["big.md", "ok.md"]).await;
    assert!(w.copy(&t, "big.md").await.is_none());
    assert!(w.copy(&t, "ok.md").await.is_some());
}

#[tokio::test]
async fn outputs_from_before_are_copied_once_while_they_are_there() {
    let w = World::new("before", MAX_THREAD);
    let t = w.task(None).await;
    w.write("shots/a.png", b"a");
    w.record(&t, &["shots/a.png", "lost.png"]);
    w.watched().await;
    assert_eq!(w.copy(&t, "shots/a.png").await.unwrap(), b"a");
    assert!(w.copy(&t, "lost.png").await.is_none());

    // The next start keeps that copy. A merged file comes from the default
    // branch.
    w.write("shots/a.png", b"later");
    let at = w.tree.to_str().unwrap();
    git(&w.main, &["worktree", "remove", "--force", at]);
    let merged = w.task(None).await;
    w.record(&merged, &["README.md"]);
    w.watched().await;
    assert_eq!(w.copy(&t, "shots/a.png").await.unwrap(), b"a");
    assert_eq!(w.copy(&merged, "README.md").await.unwrap(), b"x\n");
}

#[tokio::test]
async fn threads_that_cannot_be_read_keep_their_copies() {
    let w = World::new("unreadable", MAX_THREAD);
    let t = w.task(None).await;
    w.write("shots/a.png", b"a");
    w.review(&t, &["shots/a.png"]).await;
    let state = w.base.join("state");
    fs::write(state.join("threads.json"), "{").unwrap();
    let off = thread_store::open(Some(&state), &w.copies);
    let terminal = w.terminal().await;
    assert!(off.started(&started(&terminal, None)).is_err());
    assert!(w.copy(&t, "shots/a.png").await.is_some());
}

#[tokio::test]
async fn a_copy_that_fails_leaves_the_file_at_its_source() {
    let w = World::new("fails", MAX_THREAD);
    let t = w.task(None).await;
    w.write("shots/a.png", b"a");
    // A file where the folder must be.
    fs::write(w.base.join("state").join(FOLDER), "").unwrap();
    w.review(&t, &["shots/a.png"]).await;
    assert!(w.copy(&t, "shots/a.png").await.is_none());
    assert_eq!(w.open(&t, "shots/a.png").await.unwrap(), b"a");
}
