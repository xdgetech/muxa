//! A file that a Task's review named (ADR 0132), also after the Task closed:
//! from its working place, or from the repo's default branch once the
//! worktree is gone. The server checked that the review named the path.
//! File content never reaches the log.

use std::path::{Component, Path};

use base64::Engine;
use base64::engine::general_purpose::STANDARD;
use muxa_protocol::v2::ReaderContent;
use muxa_server::TaskError;

use super::reader::{MAX_SENT, blocking, read_error};
use super::{close, git};
use crate::docs::files::{self, ReadError};
use crate::docs::images::is_image;

pub async fn read(
    dir: &Path,
    branch: Option<&str>,
    path: &str,
) -> Result<ReaderContent, TaskError> {
    let rel = plain(path)?;
    if dir.is_dir() {
        // Anything the Reader has no list for must be in the repo: an agent
        // may name a file git ignores because it holds a secret.
        if !files::is_doc_or_html(&rel) && !is_image(&rel) && !is_tracked(dir, &rel).await {
            return Err(TaskError::Invalid(format!(
                "{path} is not a document or an image, and not in the repo"
            )));
        }
        return from_place(dir, path, rel).await;
    }
    match from_base(dir, branch, &rel).await? {
        Some(bytes) => Ok(content(path, bytes, None)),
        None => Err(gone(path)),
    }
}

/// `path` without `.` parts, which git would read from the current folder.
fn plain(path: &str) -> Result<String, TaskError> {
    let mut parts = Vec::new();
    for c in Path::new(path).components() {
        match c {
            Component::Normal(p) => parts.push(p.to_string_lossy()),
            Component::CurDir => {}
            _ => return Err(read_error(ReadError::Outside(path.to_owned()))),
        }
    }
    Ok(parts.join("/"))
}

async fn from_place(dir: &Path, path: &str, rel: String) -> Result<ReaderContent, TaskError> {
    let (dir, path) = (dir.to_owned(), path.to_owned());
    blocking(move || {
        let file = dir.join(&rel);
        if !file.exists() {
            return Err(gone(&path));
        }
        let (bytes, mtime) =
            files::read_bytes(&file, &dir, &path, max(&rel)).map_err(read_error)?;
        Ok(content(&path, bytes, mtime))
    })
    .await
}

/// None when the repo is not there any more, or its default branch has no such file.
async fn from_base(
    dir: &Path,
    branch: Option<&str>,
    rel: &str,
) -> Result<Option<Vec<u8>>, TaskError> {
    let Some(main) = branch.and_then(|b| close::named_main(dir, b)) else {
        return Ok(None);
    };
    let is_repo = main.is_dir() && git::main_checkout(&main).await.is_ok();
    if !is_repo {
        return Ok(None);
    }
    let failed = |e: git::GitError| TaskError::Failed(e.to_string());
    let base = git::default_base(&main).await.map_err(failed)?;
    let object = format!("{base}:{rel}");
    let size = git::run(
        git::git(&main).args(["cat-file", "-s", &object]),
        "git cat-file",
    )
    .await
    .map_err(failed)?;
    if !size.status.success() {
        return Ok(None);
    }
    let size = String::from_utf8_lossy(&size.stdout).trim().parse::<u64>();
    if size.is_ok_and(|n| n > max(rel)) {
        return Err(read_error(ReadError::TooLarge(rel.to_owned(), max(rel))));
    }
    let blob = git::run(
        git::git(&main).args(["cat-file", "blob", &object]),
        "git cat-file",
    )
    .await
    .map_err(failed)?;
    Ok(blob.status.success().then_some(blob.stdout))
}

async fn is_tracked(dir: &Path, rel: &str) -> bool {
    let mut cmd = git::git(dir);
    cmd.args([
        "--literal-pathspecs",
        "ls-files",
        "--error-unmatch",
        "--",
        rel,
    ]);
    git::run(&mut cmd, "git ls-files")
        .await
        .is_ok_and(|o| o.status.success())
}

fn max(rel: &str) -> u64 {
    if is_image(rel) {
        MAX_SENT
    } else {
        files::MAX_DOC
    }
}

fn content(path: &str, bytes: Vec<u8>, mtime: Option<u64>) -> ReaderContent {
    let mut c = ReaderContent {
        path: path.to_owned(),
        mtime,
        ..ReaderContent::default()
    };
    if is_image(path) {
        c.data = Some(STANDARD.encode(bytes));
    } else if bytes.contains(&0) {
        c.binary = true;
    } else {
        c.text = Some(String::from_utf8_lossy(&bytes).into_owned());
    }
    c
}

fn gone(path: &str) -> TaskError {
    TaskError::Invalid(format!("{path} is no longer on the host"))
}

#[cfg(test)]
#[path = "output_tests.rs"]
mod tests;
