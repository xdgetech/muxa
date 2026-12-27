//! The images of a message to a Workspace Bot (ADR 0134). The Bot may not
//! run yet, or its Workspace may not be known, so the host keeps each image
//! until the message goes. Then the Bot picks the ones a Task gets.

use std::path::{Path, PathBuf};

use muxa_backend::SessionBackend;
use muxa_protocol::v2::ErrorCode;

use crate::paused;
use crate::session::{code_of, task_code};
use crate::task_actions::{Refusal, checked_comment};
use crate::tasks::{DIR, Host};
use crate::uploads;

/// Images of one message or one action.
const MAX_IMAGES: usize = 10;
/// Where a place holds them, relative to it.
pub const FOLDER: &str = ".muxa/uploads";

/// `message-image`: keeps one image and returns its name for the message.
pub(crate) async fn keep<H: Host>(host: &H, name: &str, data: &str) -> Result<String, Refusal> {
    let (name, bytes) = uploads::decoded(name, data)?;
    let size = bytes.len();
    let kept = host.keep_image(&name, bytes).await.map_err(refused)?;
    tracing::info!(bytes = size, "message image");
    Ok(kept)
}

/// The text of a message, which may be empty when images go with it.
pub(crate) fn checked(text: &str, images: &[String]) -> Result<String, Refusal> {
    if images.len() > MAX_IMAGES {
        let message = format!("a message has at most {MAX_IMAGES} images");
        return Err((ErrorCode::BadRequest, message));
    }
    for name in images {
        uploads::checked_name(name)?;
    }
    if text.trim().is_empty() && !images.is_empty() {
        return Ok(String::new());
    }
    checked_comment(text)
}

/// Pure. The text, a blank line, and a line for each image, as the apps write
/// it for a Task (ADR 0133).
pub(crate) fn with_images(text: &str, images: &[String]) -> String {
    let lines: Vec<String> = images
        .iter()
        .map(|name| format!("Image: {FOLDER}/{name}"))
        .collect();
    let parts = [text, &lines.join("\n")];
    parts
        .map(str::trim_end)
        .into_iter()
        .filter(|p| !p.is_empty())
        .collect::<Vec<_>>()
        .join("\n\n")
}

/// The images an action of the Bot names, from the Bot's own place.
#[derive(Debug, Clone)]
pub(crate) struct FromBot {
    dir: PathBuf,
    names: Vec<String>,
}

impl FromBot {
    /// Checks that each path is a file in the uploads folder of the Bot's
    /// place, before anything starts. None without images.
    pub async fn new<B: SessionBackend, H: Host>(
        backend: &B,
        host: &H,
        is_bot: impl Fn(&muxa_backend::TerminalInfo) -> bool,
        paths: &[String],
    ) -> Result<Option<Self>, Refusal> {
        if paths.is_empty() {
            return Ok(None);
        }
        let names = names_of(paths)?;
        let all = backend.list().await;
        let all = all.map_err(|e| (code_of(&e), e.to_string()))?;
        let paused = host.paused().await;
        let bots = all.into_iter().chain(paused.iter().map(paused::info_of));
        let dir = bots
            .filter(|t| is_bot(t))
            .max_by_key(|t| t.live)
            .and_then(|t| t.labels.get(DIR).map(PathBuf::from));
        let gone = || (ErrorCode::NotFound, "the Bot's folder is gone".to_owned());
        let dir = dir.ok_or_else(gone)?;
        host.check_images(&dir, &names).await.map_err(refused)?;
        Ok(Some(FromBot { dir, names }))
    }

    pub async fn copy_to<H: Host>(&self, host: &H, dir: &Path) -> Result<(), Refusal> {
        let copied = host.copy_images(&self.dir, dir, &self.names).await;
        copied.map_err(refused)
    }

    pub fn names(images: Option<&Self>) -> &[String] {
        images.map_or(&[], |i| &i.names)
    }
}

/// Pure. The file names of `.muxa/uploads/<name>` paths; any other path is
/// refused.
fn names_of(paths: &[String]) -> Result<Vec<String>, Refusal> {
    let bad = |why: String| (ErrorCode::BadRequest, why);
    if paths.len() > MAX_IMAGES {
        return Err(bad(format!("at most {MAX_IMAGES} images at a time")));
    }
    let mut names: Vec<String> = Vec::new();
    for path in paths {
        let name = path
            .strip_prefix(FOLDER)
            .and_then(|rest| rest.strip_prefix('/'))
            .and_then(|name| uploads::checked_name(name).ok())
            .ok_or_else(|| bad(format!("{path:?} is not a file in your {FOLDER}/")))?;
        if !names.contains(&name) {
            names.push(name);
        }
    }
    Ok(names)
}

fn refused(e: crate::tasks::TaskError) -> Refusal {
    (task_code(&e), e.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_message_has_a_line_for_each_image() {
        let two = ["a.png".to_owned(), "b.png".to_owned()];
        let lines = "Image: .muxa/uploads/a.png\nImage: .muxa/uploads/b.png";
        assert_eq!(with_images("Fix it.", &two), format!("Fix it.\n\n{lines}"));
        assert_eq!(with_images("", &two), lines);
        assert_eq!(with_images("Fix it.", &[]), "Fix it.");
    }

    #[test]
    fn a_text_or_an_image_is_needed() {
        let one = ["a.png".to_owned()];
        assert_eq!(checked(" ", &one).unwrap(), "");
        assert!(checked(" ", &[]).is_err());
        assert!(checked("x", &["../a.png".to_owned()]).is_err());
        assert!(checked("x", &vec!["a.png".to_owned(); MAX_IMAGES + 1]).is_err());
    }

    #[test]
    fn only_a_file_in_the_uploads_folder_can_be_named() {
        let of = |p: &str| names_of(&[p.to_owned()]);
        assert_eq!(of(".muxa/uploads/a b.png").unwrap(), ["a b.png"]);
        for bad in [
            "a.png",
            "/etc/passwd",
            ".muxa/turn.json",
            ".muxa/uploads",
            ".muxa/uploads/",
            ".muxa/uploads/../turn.json",
            ".muxa/uploads/x/a.png",
            ".muxa/uploads/.env",
            ".muxa/uploadsa.png",
        ] {
            assert!(of(bad).is_err(), "{bad}");
        }
    }
}
