//! The images of a tool's result: how many, and which files they are. Their
//! bytes are in the record as base64, and stay there (ADR 0151).

use muxa_protocol::ChatImage;
use serde_json::Value;

/// More images of one call are left out.
const MAX_IMAGES: usize = 30;

/// How many items of a result's content are of `kind`, the agent's own word.
pub fn count(content: Option<&Value>, kind: &str) -> usize {
    let items = content.and_then(Value::as_array).into_iter().flatten();
    items.filter(|i| i["type"] == kind).count()
}

/// The `shown` images of a result: those the agent `made`, then those it only
/// opened. These have a path only when `opened` names exactly as many: which
/// image is which file is never guessed.
pub fn list(shown: usize, made: Vec<String>, opened: &[String]) -> Vec<ChatImage> {
    let rest = shown.saturating_sub(made.len());
    let made = made.into_iter().map(|path| ChatImage {
        path: Some(path),
        made: true,
    });
    let opened = (0..rest).map(|at| ChatImage {
        path: (opened.len() == rest).then(|| opened[at].clone()),
        made: false,
    });
    made.chain(opened).take(MAX_IMAGES).collect()
}
