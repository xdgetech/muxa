//! The images a Chat names (ADR 0151): in an agent's Markdown, or in a tool's
//! result. Only files in the Task's folder, and images the agent generated in
//! this conversation, leave the host. A path here is the agent's text, so it is
//! never trusted. File content never reaches the log.

use std::io::ErrorKind;
use std::path::{Path, PathBuf};

use base64::Engine;
use base64::engine::general_purpose::STANDARD;
use muxa_protocol::v2::ReaderContent;
use muxa_server::TaskError;

use super::output::plain;
use super::reader::{MAX_SENT, blocking};
use crate::docs::files::{self, ReadError};
use crate::docs::images::is_image;

const OUTSIDE: &str = "The image is outside the Task's folder, so muxa does not show it.";
const GONE: &str = "The image is not on the host.";
const NOT_IMAGE: &str = "The file is not a PNG, JPEG, GIF, WebP or HEIC image.";

/// `made` is the folder of the images this conversation generated.
pub async fn read(
    dir: PathBuf,
    made: Option<PathBuf>,
    named: String,
) -> Result<ReaderContent, TaskError> {
    blocking(move || load(&dir, made.as_deref(), &named)).await
}

fn load(dir: &Path, made: Option<&Path>, named: &str) -> Result<ReaderContent, TaskError> {
    let path = named.strip_prefix("file://").unwrap_or(named);
    // A name may hold `%20` itself, so the path as written comes first.
    let mut found = open(dir, made, path);
    if found.is_err()
        && let Some(decoded) = percent_decoded(path)
    {
        found = open(dir, made, &decoded);
    }
    let (bytes, mtime) = found?;
    Ok(ReaderContent {
        path: named.to_owned(),
        data: Some(STANDARD.encode(bytes)),
        mtime,
        ..ReaderContent::default()
    })
}

type Loaded = (Vec<u8>, Option<u64>);

fn open(dir: &Path, made: Option<&Path>, path: &str) -> Result<Loaded, TaskError> {
    let (root, rel) = place(dir, made, Path::new(path)).ok_or_else(|| invalid(OUTSIDE))?;
    let rel = plain(&rel).map_err(|_| invalid(OUTSIDE))?;
    let file = root.join(&rel);
    let real = file.canonicalize().map_err(|e| match e.kind() {
        ErrorKind::NotFound | ErrorKind::NotADirectory => invalid(GONE),
        _ => TaskError::Failed(format!("The image cannot be read: {e}")),
    })?;
    // A link with a harmless name may lead to another kind of file.
    if !is_image(&rel) || !is_image(&real.to_string_lossy()) {
        return Err(invalid(NOT_IMAGE));
    }
    // Refuses a link that leads out of `root`.
    let (bytes, mtime) = files::read_bytes(&file, root, &rel, MAX_SENT).map_err(why)?;
    if !has_image_header(&bytes) {
        return Err(invalid(NOT_IMAGE));
    }
    Ok((bytes, mtime))
}

/// The folder `path` is in, and the rest of it. None for any other folder.
fn place<'a>(dir: &'a Path, made: Option<&'a Path>, path: &Path) -> Option<(&'a Path, String)> {
    if path.is_relative() {
        return Some((dir, path.to_str()?.to_owned()));
    }
    [Some(dir), made].into_iter().flatten().find_map(|root| {
        let real = root.canonicalize().ok();
        let rest = path
            .strip_prefix(root)
            .ok()
            .or_else(|| path.strip_prefix(real?).ok())?;
        Some((root, rest.to_str()?.to_owned()))
    })
}

fn why(e: ReadError) -> TaskError {
    match e {
        ReadError::Outside(_) => invalid(OUTSIDE),
        ReadError::NotListed(_) => invalid(NOT_IMAGE),
        ReadError::TooLarge(_, max) => TaskError::Invalid(format!(
            "The image is larger than {} MB, the most muxa sends.",
            max >> 20
        )),
        ReadError::Io { reason, .. } => {
            TaskError::Failed(format!("The image cannot be read: {reason}"))
        }
    }
}

fn invalid(why: &str) -> TaskError {
    TaskError::Invalid(why.to_owned())
}

/// None when nothing in `path` is encoded, or it is not text.
fn percent_decoded(path: &str) -> Option<String> {
    let mut bytes = Vec::with_capacity(path.len());
    let mut rest = path.as_bytes();
    while let Some((&first, tail)) = rest.split_first() {
        let code = (first == b'%')
            .then(|| std::str::from_utf8(tail.get(..2)?).ok())
            .flatten()
            .filter(|hex| hex.bytes().all(|b| b.is_ascii_hexdigit()))
            .and_then(|hex| u8::from_str_radix(hex, 16).ok());
        bytes.push(code.unwrap_or(first));
        rest = if code.is_some() { &tail[2..] } else { tail };
    }
    let decoded = String::from_utf8(bytes).ok()?;
    (decoded != path).then_some(decoded)
}

/// The start of a file in a format the apps show.
fn has_image_header(bytes: &[u8]) -> bool {
    const HEIF: [&[u8]; 8] = [
        b"heic", b"heix", b"heim", b"heis", b"hevc", b"hevx", b"mif1", b"msf1",
    ];
    let at = |from: usize, to: usize| bytes.get(from..to).unwrap_or_default();
    bytes.starts_with(b"\x89PNG\r\n\x1a\n")
        || bytes.starts_with(b"\xff\xd8\xff")
        || bytes.starts_with(b"GIF8")
        || (at(0, 4) == b"RIFF" && at(8, 12) == b"WEBP")
        || (at(4, 8) == b"ftyp" && HEIF.contains(&at(8, 12)))
}

#[cfg(test)]
#[path = "chat_images_tests.rs"]
mod tests;
