use std::path::PathBuf;

use super::*;
use crate::v2::adopt::tests::{git as git_in, repo, temp};

/// A repo at `<temp>/app` with the worktree a Task on `fix/login` gets.
fn task(name: &str) -> (PathBuf, PathBuf) {
    let main = temp(name).join("app");
    std::fs::create_dir_all(&main).unwrap();
    repo(&main);
    let tree = git::worktree_path(&main, "fix/login");
    let at = tree.to_str().unwrap();
    git_in(&main, &["worktree", "add", "-q", "-b", "fix/login", at]);
    (main, tree)
}

fn write(dir: &Path, rel: &str, bytes: &[u8]) {
    let file = dir.join(rel);
    std::fs::create_dir_all(file.parent().unwrap()).unwrap();
    std::fs::write(file, bytes).unwrap();
}

/// As `thread-output` reads without a copy.
async fn read_at(dir: &Path, branch: Option<&str>, path: &str) -> Result<ReaderContent, TaskError> {
    let at = OutputPlace {
        thread: "th1".into(),
        terminal: "t".into(),
        dir: dir.to_owned(),
        branch: branch.map(str::to_owned),
    };
    read(&OutputCopies::new(None), &at, path).await
}

async fn text(dir: &Path, path: &str) -> Result<String, String> {
    let read = read_at(dir, Some("fix/login"), path).await;
    read.map(|c| c.text.unwrap()).map_err(|e| e.to_string())
}

#[tokio::test]
async fn an_output_opens_from_the_place_then_from_the_default_branch() {
    let (main, tree) = task("output-merged");
    write(&tree, "docs/plan.md", b"# Plan\n");
    write(&tree, "shots/a.png", &[1, 0, 2]);
    assert_eq!(text(&tree, "./docs/plan.md").await.unwrap(), "# Plan\n");
    let shot = read_at(&tree, None, "shots/a.png").await.unwrap();
    assert_eq!(shot.data.as_deref(), Some("AQAC"));

    git_in(&tree, &["add", "docs"]);
    let who = ["-c", "user.name=t", "-c", "user.email=t@t"];
    git_in(&tree, &[&who[..], &["commit", "-q", "-m", "plan"]].concat());
    git_in(&main, &["merge", "-q", "fix/login"]);
    let at = tree.to_str().unwrap();
    git_in(&main, &["worktree", "remove", "--force", at]);

    assert_eq!(text(&tree, "docs/plan.md").await.unwrap(), "# Plan\n");
    let lost = text(&tree, "shots/a.png").await.unwrap_err();
    assert!(lost.contains("no longer on the host"), "{lost}");
}

#[tokio::test]
async fn only_documents_images_and_files_in_the_repo_open() {
    let (_, tree) = task("output-kinds");
    write(&tree, ".env", b"KEY=1");
    write(&tree, "run.sh", b"make\n");
    git_in(&tree, &["add", "run.sh"]);
    assert_eq!(text(&tree, "run.sh").await.unwrap(), "make\n");
    assert!(text(&tree, ".env").await.is_err(), "not in the repo");

    let outside = temp("output-outside");
    write(&outside, "notes.md", b"private");
    std::os::unix::fs::symlink(outside.join("notes.md"), tree.join("link.md")).unwrap();
    assert!(text(&tree, "link.md").await.is_err());
    std::os::unix::fs::symlink(".env", tree.join("env.md")).unwrap();
    assert!(text(&tree, "env.md").await.is_err(), "leads to a secret");
    assert!(text(&tree, "../app/README.md").await.is_err());
}

/// Download All saves the file itself, and `text` holds only UTF-8 without a byte order mark (ADR 0139).
#[tokio::test]
async fn a_file_that_text_cannot_carry_comes_with_its_bytes() {
    let (_, tree) = task("output-bytes");
    write(&tree, "utf8.md", "日本語\r\n".as_bytes());
    write(&tree, "bom.md", "\u{feff}# A\n".as_bytes());
    write(&tree, "sjis.html", &[b'<', 0x93, 0xfa, b'>']);
    write(&tree, "utf16.md", &[0xff, 0xfe, b'a', 0]);

    let utf8 = read_at(&tree, None, "utf8.md").await.unwrap();
    assert_eq!(utf8.text.as_deref(), Some("日本語\r\n"));
    assert_eq!(utf8.data, None, "the text is the file");
    let bom = read_at(&tree, None, "bom.md").await.unwrap();
    assert_eq!(bom.data.as_deref(), Some("77u/IyBBCg=="));
    let sjis = read_at(&tree, None, "sjis.html").await.unwrap();
    assert!(sjis.text.is_some(), "it still shows");
    assert_eq!(sjis.data.as_deref(), Some("PJP6Pg=="));
    let utf16 = read_at(&tree, None, "utf16.md").await.unwrap();
    assert!(utf16.binary && utf16.text.is_none());
    assert_eq!(utf16.data.as_deref(), Some("//5hAA=="));
}
