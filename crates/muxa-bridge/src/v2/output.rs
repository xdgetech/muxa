//! A file that a Task's review named (ADR 0132), also after the Task closed:
//! the host's copy (ADR 0138), else from its working place, or from the repo's
//! default branch once the worktree is gone. The server checked that the review
//! named the path.
//! File content never reaches the log.

use std::path::{Component, Path};

use base64::Engine;
use base64::engine::general_purpose::STANDARD;
use muxa_protocol::v2::ReaderContent;
use muxa_server::TaskError;
use muxa_server::threads::OutputPlace;

use super::output_copies::OutputCopies;
use super::reader::{MAX_SENT, blocking, read_error};
use super::{close, git};
use crate::docs::files::{self, ReadError};
use crate::docs::images::is_image;

pub async fn read(
    copies: &OutputCopies,
    at: &OutputPlace,
    path: &str,
) -> Result<ReaderContent, TaskError> {
    let rel = plain(path)?;
    let file = match copies.read(at, &rel).await {
        Some(copy) => copy,
        None => load(&at.dir, at.branch.as_deref(), path).await?,
    };
    Ok(content(path, file))
}

pub(super) struct Loaded {
    pub bytes: Vec<u8>,
    pub mtime: Option<u64>,
}

/// The file at its source. It refuses what must not leave the working place,
/// so a copy is made only of what this returns.
pub(super) async fn load(
    dir: &Path,
    branch: Option<&str>,
    path: &str,
) -> Result<Loaded, TaskError> {
    let rel = plain(path)?;
    if !dir.is_dir() {
        let bytes = from_base(dir, branch, &rel).await?;
        let file = bytes.map(|bytes| Loaded { bytes, mtime: None });
        return file.ok_or_else(|| gone(path));
    }
    check_kind(dir, &rel, path).await?;
    // A link with a harmless name may lead to a secret in the same place.
    let real = real_path(dir, &rel, path)?;
    if real != rel {
        check_kind(dir, &real, path).await?;
    }
    from_place(dir, path, rel).await
}

/// Anything the Reader has no list for must be in the repo: an agent may name
/// a file git ignores because it holds a secret.
async fn check_kind(dir: &Path, rel: &str, path: &str) -> Result<(), TaskError> {
    if files::is_doc_or_html(rel) || is_image(rel) || is_tracked(dir, rel).await {
        return Ok(());
    }
    Err(TaskError::Invalid(format!(
        "{path} is not a document or an image, and not in the repo"
    )))
}

/// Where `rel` leads through symlinks, relative to `dir`.
fn real_path(dir: &Path, rel: &str, path: &str) -> Result<String, TaskError> {
    let real = dir.join(rel).canonicalize().map_err(|_| gone(path))?;
    let root = dir.canonicalize().map_err(|_| gone(path))?;
    let inside = real.strip_prefix(&root).ok().and_then(Path::to_str);
    inside
        .map(str::to_owned)
        .ok_or_else(|| read_error(ReadError::Outside(path.to_owned())))
}

/// `path` without `.` parts, which git would read from the current folder.
pub(super) fn plain(path: &str) -> Result<String, TaskError> {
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

async fn from_place(dir: &Path, path: &str, rel: String) -> Result<Loaded, TaskError> {
    let (dir, path) = (dir.to_owned(), path.to_owned());
    blocking(move || {
        let file = dir.join(&rel);
        if !file.exists() {
            return Err(gone(&path));
        }
        let (bytes, mtime) =
            files::read_bytes(&file, &dir, &path, max(&rel)).map_err(read_error)?;
        Ok(Loaded { bytes, mtime })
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

/// The most bytes of a file that `thread-output` sends.
pub(super) fn max(rel: &str) -> u64 {
    if is_image(rel) {
        MAX_SENT
    } else {
        files::MAX_DOC
    }
}

fn content(path: &str, file: Loaded) -> ReaderContent {
    let Loaded { bytes, mtime } = file;
    let mut c = ReaderContent {
        path: path.to_owned(),
        mtime,
        ..ReaderContent::default()
    };
    if is_image(path) {
        c.data = Some(STANDARD.encode(bytes));
        return c;
    }
    // `text` cannot carry these bytes as they are, and a download must (ADR
    // 0139). Apple's JSON parser drops a byte order mark that starts a string.
    let exact = std::str::from_utf8(&bytes).is_ok_and(|t| !t.starts_with('\u{feff}'));
    c.binary = bytes.contains(&0);
    if c.binary || !exact {
        c.data = Some(STANDARD.encode(&bytes));
    }
    if !c.binary {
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
