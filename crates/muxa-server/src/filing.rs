//! Messages the user writes without a place (ADR 0128). The host finds the
//! Workspace whose Bot gets each one; when it is not sure, the user picks.
//! Message text never reaches a log.

use std::sync::{Mutex, MutexGuard};
use std::time::{SystemTime, UNIX_EPOCH};

use muxa_backend::SessionBackend;
use muxa_inbox::Inbox;
use muxa_protocol::v2::{ErrorCode, Filing, FilingPlace, FilingState, Workspace};
use tokio::sync::watch;

use crate::message_images;
use crate::session::task_code;
use crate::task_actions::Refusal;
use crate::tasks::{Host, TaskError};
use crate::workspace_bot::{self, To};

/// Messages the host keeps; the oldest sent ones go first.
const MAX_KEPT: usize = 20;
/// Places the user is asked about.
pub const MAX_CHOICES: usize = 3;

type Save = Box<dyn Fn(&[Filing]) -> Result<(), String> + Send + Sync>;

/// The messages, the oldest first. Memory changes only after `save` accepted
/// the new list.
pub struct Filings {
    list: Mutex<Vec<Filing>>,
    changes: watch::Sender<u64>,
    save: Save,
    /// The host's run and the user's pick must not both send one message.
    delivery: tokio::sync::Mutex<()>,
}

/// What the host found for a message.
pub enum Found {
    Sure(FilingPlace),
    /// The user picks: the likely places, and why the host did not.
    Ask(Vec<FilingPlace>, Option<String>),
}

impl Filings {
    pub fn new(list: Vec<Filing>, save: Save) -> Self {
        Filings {
            list: Mutex::new(list),
            changes: watch::Sender::new(0),
            save,
            delivery: tokio::sync::Mutex::default(),
        }
    }

    pub fn memory() -> Self {
        Self::new(Vec::new(), Box::new(|_| Ok(())))
    }

    pub fn list(&self) -> Vec<Filing> {
        self.lock().clone()
    }

    pub fn get(&self, id: &str) -> Option<Filing> {
        self.lock().iter().find(|f| f.id == id).cloned()
    }

    pub fn changes(&self) -> watch::Receiver<u64> {
        self.changes.subscribe()
    }

    fn add(&self, text: String, images: &[String], state: FilingState) -> Result<Filing, Refusal> {
        let mut added = None;
        self.change(|list| {
            while list.len() >= MAX_KEPT {
                let sent = list.iter().position(|f| f.state == FilingState::Sent)?;
                list.remove(sent);
            }
            let filing = Filing {
                id: next_id(list),
                at: now(),
                state,
                text,
                images: images.to_vec(),
                place: None,
                terminal: None,
                choices: Vec::new(),
                error: None,
            };
            list.push(filing.clone());
            added = Some(filing);
            Some(())
        })?;
        added.ok_or_else(|| {
            let message = format!("{MAX_KEPT} messages wait for a place; pick one for them first");
            (ErrorCode::Conflict, message)
        })
    }

    fn update(&self, id: &str, f: impl FnOnce(&mut Filing)) -> Result<Filing, Refusal> {
        let mut changed = None;
        self.change(|list| {
            let filing = list.iter_mut().find(|f| f.id == id)?;
            f(filing);
            changed = Some(filing.clone());
            Some(())
        })?;
        changed.ok_or_else(|| missing(id))
    }

    /// `f` returns None to leave the list as it is.
    fn change(&self, f: impl FnOnce(&mut Vec<Filing>) -> Option<()>) -> Result<(), Refusal> {
        let mut list = self.lock();
        let mut next = list.clone();
        if f(&mut next).is_none() {
            return Ok(());
        }
        (self.save)(&next).map_err(|e| (task_code(&TaskError::Failed(String::new())), e))?;
        *list = next;
        drop(list);
        self.changes.send_modify(|r| *r += 1);
        Ok(())
    }

    fn lock(&self) -> MutexGuard<'_, Vec<Filing>> {
        // Every change replaces a whole list, so a panic leaves usable data.
        self.list.lock().unwrap_or_else(|e| e.into_inner())
    }
}

/// `message-file`. Sends at once when only one place is possible or the text
/// names one with `#name`. Else the host looks for the place.
pub(crate) async fn file<B: SessionBackend, H: Host>(
    backend: &B,
    host: &H,
    inbox: &Inbox,
    text: &str,
    images: &[String],
) -> Result<Filing, Refusal> {
    let filings = of(host)?;
    let text = message_images::checked(text, images)?;
    let all = host.workspace_list().await;
    let all = all.map_err(|e| (task_code(&e), e.to_string()))?;
    let (text, mut named) = tagged(&text, &all);
    if text.trim().is_empty() && images.is_empty() {
        return Err((
            ErrorCode::BadRequest,
            "the message has only a place; say what to do".into(),
        ));
    }
    if named.is_empty()
        && let [only] = all.as_slice()
    {
        named.push(FilingPlace {
            workspace: only.name.clone(),
            project: None,
        });
    }
    match (named.len(), all.is_empty()) {
        (_, true) => Err((
            ErrorCode::BadRequest,
            "this host has no Workspace yet; add one in Settings".into(),
        )),
        // Images alone say nothing about the place.
        (0, _) if text.is_empty() => filings.add(text, images, FilingState::Choose),
        (0, _) => filings.add(text, images, FilingState::Finding),
        (1, _) => {
            let filing = filings.add(text, images, FilingState::Choose)?;
            Ok(deliver(backend, host, inbox, &filing.id, named.remove(0)).await?)
        }
        _ => {
            named.truncate(MAX_CHOICES);
            let filing = filings.add(text, images, FilingState::Choose)?;
            filings.update(&filing.id, |f| f.choices = named)
        }
    }
}

/// `filing-send`: the user picked `place`, also while the host still looks.
pub(crate) async fn send<B: SessionBackend, H: Host>(
    backend: &B,
    host: &H,
    inbox: &Inbox,
    id: &str,
    place: FilingPlace,
) -> Result<Filing, Refusal> {
    let sent = deliver(backend, host, inbox, id, place).await?;
    match &sent.error {
        Some(why) if sent.state != FilingState::Sent => Err((ErrorCode::Conflict, why.clone())),
        _ => Ok(sent),
    }
}

/// The images of a message that was not sent go too.
pub(crate) async fn drop_one<H: Host>(host: &H, id: &str) -> Result<(), Refusal> {
    let mut images = Vec::new();
    of(host)?.change(|list| {
        let at = list.iter().position(|f| f.id == id)?;
        images = list.remove(at).images;
        Some(())
    })?;
    if !images.is_empty() {
        host.forget_images(&images).await;
    }
    Ok(())
}

/// The host's run is over. A message the user sent or dropped meanwhile
/// stays as it is.
pub async fn settle<B: SessionBackend, H: Host>(
    backend: &B,
    host: &H,
    inbox: &Inbox,
    id: &str,
    found: Found,
) {
    let Ok(filings) = of(host) else {
        return;
    };
    let finding = |f: &Filing| f.state == FilingState::Finding;
    if !filings.get(id).as_ref().is_some_and(finding) {
        return;
    }
    let settled = match found {
        Found::Sure(place) => deliver(backend, host, inbox, id, place).await,
        Found::Ask(mut choices, why) => filings.update(id, |f| {
            if finding(f) {
                choices.truncate(MAX_CHOICES);
                f.state = FilingState::Choose;
                f.choices = choices;
                f.error = why;
            }
        }),
    };
    match settled {
        Ok(f) => tracing::info!(filing = id, state = ?f.state, "a message was filed"),
        Err((_, why)) => tracing::info!(filing = id, error = %why, "a message was not filed"),
    }
}

/// Gives the message to the Workspace Bot of `place`. When the Bot does not
/// take it, the message waits with that place, so nothing the user wrote is
/// lost.
async fn deliver<B: SessionBackend, H: Host>(
    backend: &B,
    host: &H,
    inbox: &Inbox,
    id: &str,
    place: FilingPlace,
) -> Result<Filing, Refusal> {
    let filings = of(host)?;
    let _one = filings.delivery.lock().await;
    let filing = filings.get(id).ok_or_else(|| missing(id))?;
    if filing.state == FilingState::Sent {
        return Ok(filing);
    }
    let to = To {
        workspace: &place.workspace,
        thread: None,
        project: place.project.as_deref(),
    };
    let sent =
        workspace_bot::message(backend, host, inbox, &to, &filing.text, &filing.images).await;
    filings.update(id, |f| match sent {
        Ok(agent) => {
            f.state = FilingState::Sent;
            f.terminal = Some(agent.id.as_str().to_owned());
            f.place = Some(place);
            f.choices.clear();
            f.error = None;
        }
        Err((_, why)) => {
            f.state = FilingState::Choose;
            f.choices = vec![place];
            f.error = Some(why);
        }
    })
}

fn of<H: Host>(host: &H) -> Result<&Filings, Refusal> {
    let none = || {
        let message = "this host cannot find the place of a message; pick a Workspace";
        (ErrorCode::BadRequest, message.to_owned())
    };
    host.filings().ok_or_else(none)
}

fn missing(id: &str) -> Refusal {
    (ErrorCode::NotFound, format!("no message {id}"))
}

/// Pure. The text without its first `#name` that names a Workspace or a
/// Project, and every place of that name. Case, spaces and `-` do not count,
/// so `#shop-app` is the Project `Shop app`. Any other `#word` is text.
fn tagged(text: &str, all: &[Workspace]) -> (String, Vec<FilingPlace>) {
    let mut at = 0;
    for part in text.split_inclusive(char::is_whitespace) {
        let word = part.trim_end();
        let places = word.strip_prefix('#').map(|name| named(name, all));
        if let Some(places) = places.filter(|p| !p.is_empty()) {
            let rest = format!("{}{}", &text[..at], &text[at + part.len()..]);
            return (rest.trim().to_owned(), places);
        }
        at += part.len();
    }
    (text.to_owned(), Vec::new())
}

fn named(name: &str, all: &[Workspace]) -> Vec<FilingPlace> {
    let plain = |s: &str| -> String {
        let kept = s.chars().filter(|c| !c.is_whitespace() && *c != '-');
        kept.flat_map(char::to_lowercase).collect()
    };
    let name = plain(name);
    if name.is_empty() {
        return Vec::new();
    }
    let place = |workspace: &str, project: Option<&str>| FilingPlace {
        workspace: workspace.to_owned(),
        project: project.map(str::to_owned),
    };
    all.iter()
        .flat_map(|w| {
            let own = (plain(&w.name) == name).then(|| place(&w.name, None));
            let projects = w.projects.iter().filter(|p| plain(&p.name) == name);
            own.into_iter()
                .chain(projects.map(|p| place(&w.name, Some(&p.name))))
        })
        .collect()
}

fn next_id(list: &[Filing]) -> String {
    let last = list
        .iter()
        .filter_map(|f| f.id.strip_prefix('m')?.parse::<u64>().ok())
        .max()
        .unwrap_or(0);
    // The time keeps an id from coming back after the list was emptied.
    format!("m{}", now().max(last + 1))
}

fn now() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| d.as_secs())
}

#[cfg(test)]
#[path = "filing_tests.rs"]
mod tests;
