//! Talking to a Bot (ADR 0083): a folder Task with `muxa.bot`. Each time its
//! agent reports `done`, the host reads `.muxa/bot.json` when it changed,
//! writes the Bot's memory, and turns a checked proposal into one Decide
//! item. The user applies it with `inbox-apply`; nothing changes before.

use std::collections::BTreeMap;
use std::path::PathBuf;
use std::sync::Arc;

use muxa_backend::{Change, ChangeStream, Labels, SessionBackend, TerminalId, TerminalInfo};
use muxa_inbox::{Extra, Inbox, NewItem};
use muxa_protocol::v2::{ItemKind, SettingsProposal};
use muxa_server::tasks::{BOT, DIR, KIND, ROLE, WORKSPACE};
use muxa_server::workspace_bot::{WORKSPACE_BOT, is_workspace_bot};
use sha2::{Digest, Sha256};

use super::talk_check::{self, OUTPUT};
use crate::records::bots::SoulFiles;
use crate::settings::SettingsStore;

/// The hash of the last `bot.json` handled, beside it.
const SEEN: &str = "bot.seen";
pub(super) const CHECK: &str = "CHECK.md";
const MAX_TITLE: usize = 300;
/// Bytes of `bot.json`: a memory and up to 20 ops with their texts.
pub(super) const MAX_OUTPUT: u64 = 512 << 10;

/// Names one output, so it is handled once.
pub(super) fn hash(bytes: &[u8]) -> String {
    Sha256::digest(bytes)
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect()
}

pub struct Talks {
    records: Arc<crate::config::Config>,
    settings: Arc<SettingsStore>,
    inbox: Arc<Inbox>,
}

impl Talks {
    pub fn new(
        records: Arc<crate::config::Config>,
        settings: Arc<SettingsStore>,
        inbox: Arc<Inbox>,
    ) -> Self {
        Talks {
            records,
            settings,
            inbox,
        }
    }

    /// Follows the Task agents until the subscription ends.
    pub async fn watch<B: SessionBackend>(&self, backend: &B) -> Result<(), String> {
        let filter = Labels::from([
            (KIND.to_owned(), "task".to_owned()),
            (ROLE.to_owned(), "agent".to_owned()),
        ]);
        let (initial, mut changes) = backend
            .subscribe(&filter)
            .await
            .map_err(|e| e.to_string())?;
        let mut known: BTreeMap<TerminalId, TerminalInfo> =
            initial.into_iter().map(|t| (t.id.clone(), t)).collect();
        while let Some(change) = changes.next().await {
            match change.map_err(|e| e.to_string())? {
                Change::Created(t) => {
                    known.insert(t.id.clone(), t);
                }
                Change::Status { id, status } => {
                    let Some(t) = known.get_mut(&id) else {
                        continue;
                    };
                    let done = status.as_ref().is_some_and(|s| s.state == "done");
                    t.status = status;
                    // The Workspace Bot has its own watch (`workspace_talk`).
                    if done && t.labels.contains_key(BOT) && !is_workspace_bot(t) {
                        self.turn_ended(t.clone()).await;
                    }
                }
                Change::Removed { id } => {
                    known.remove(&id);
                }
                _ => {}
            }
        }
        Ok(())
    }

    /// Blocking work off the async threads.
    pub async fn turn_ended(&self, t: TerminalInfo) {
        let (records, settings, inbox) = (
            Arc::clone(&self.records),
            Arc::clone(&self.settings),
            Arc::clone(&self.inbox),
        );
        let done = tokio::task::spawn_blocking(move || {
            let Some(talk) = Talk::of(&t) else { return };
            talk.handle(&records, &settings, &inbox);
        })
        .await;
        if let Err(e) = done {
            tracing::warn!(error = %e, "a talk's output was not handled");
        }
    }
}

fn refused(why: &str) -> Vec<String> {
    vec![
        format!("refused: {why}"),
        format!("Fix .muxa/{OUTPUT} and end your turn again."),
    ]
}

/// A talk by its terminal's labels.
pub(crate) struct Talk {
    pub workspace: String,
    pub bot: String,
    pub terminal: String,
    pub dir: PathBuf,
}

impl Talk {
    pub(crate) fn of(t: &TerminalInfo) -> Option<Self> {
        Some(Talk {
            workspace: t.labels.get(WORKSPACE)?.clone(),
            bot: t.labels.get(BOT)?.clone(),
            terminal: t.id.as_str().to_owned(),
            dir: PathBuf::from(t.labels.get(DIR)?),
        })
    }

    /// Blocking. A `bot.json` already handled, or none, changes nothing.
    pub(crate) fn handle(
        &self,
        records: &crate::config::Config,
        settings: &SettingsStore,
        inbox: &Inbox,
    ) {
        let muxa = self.dir.join(".muxa");
        let path = muxa.join(OUTPUT);
        if std::fs::symlink_metadata(&path).is_err() {
            return;
        }
        let (lines, hash) = match super::bot_run::read_output(&path, MAX_OUTPUT) {
            Err(why) => (refused(&why), None),
            Ok(bytes) => {
                let hash = hash(&bytes);
                if std::fs::read_to_string(muxa.join(SEEN)).is_ok_and(|s| s.trim() == hash) {
                    return;
                }
                let lines = match self.accept(&bytes, &hash, records, settings, inbox) {
                    Ok(lines) => {
                        tracing::info!(bot = %self.bot, terminal = %self.terminal, "talk output handled");
                        lines
                    }
                    Err(why) => {
                        tracing::info!(bot = %self.bot, terminal = %self.terminal, "talk output refused");
                        refused(&why)
                    }
                };
                (lines, Some(hash))
            }
        };
        let report = format!("# Check\n\n{}\n", lines.join("\n"));
        let kept = std::fs::write(muxa.join(CHECK), report)
            .and_then(|()| hash.map_or(Ok(()), |h| std::fs::write(muxa.join(SEEN), h)));
        if let Err(e) = kept {
            tracing::warn!(terminal = %self.terminal, error = %e, "cannot keep a talk's check");
        }
    }

    fn accept(
        &self,
        bytes: &[u8],
        hash: &str,
        records: &crate::config::Config,
        settings: &SettingsStore,
        inbox: &Inbox,
    ) -> Result<Vec<String>, String> {
        let out = talk_check::parse(bytes)?;
        if !out.actions.is_empty() {
            return Err("only the Workspace Bot has actions; leave them out".into());
        }
        let mut lines = Vec::new();
        // The proposal is checked before the memory is written: a refused
        // output changes nothing.
        let proposal = match out.proposal {
            None => None,
            Some(p) => {
                let view = settings.view().map_err(|e| e.to_string())?;
                let ws = view
                    .workspaces
                    .iter()
                    .find(|w| w.name == self.workspace)
                    .ok_or("the talk's Workspace is gone")?;
                let ops = talk_check::check_ops(ws, &self.bot, p.ops)?;
                settings
                    .check_ops(ops.clone())
                    .map_err(|e| format!("the settings would not load: {e}"))?;
                Some((p.summary, ops, view.revision))
            }
        };
        // Items are checked before anything is written, like the proposal.
        let items = crate::routines::output::talk_items(out.items).map_err(|why| why.join(" "))?;
        lines.extend(self.keep_memory(out.memory.as_deref(), records)?);
        if let Some((summary, ops, revision)) = proposal {
            lines.push(self.propose(&summary, SettingsProposal { revision, ops }, hash, inbox)?);
        }
        lines.extend(self.add_items(items, inbox)?);
        if lines.is_empty() {
            lines.push("passed: nothing to do.".into());
        }
        Ok(lines)
    }

    /// Puts a checked proposal into the Inbox. The line for CHECK.md.
    pub(super) fn propose(
        &self,
        summary: &str,
        proposal: SettingsProposal,
        hash: &str,
        inbox: &Inbox,
    ) -> Result<String, String> {
        let note: String = proposal
            .ops
            .iter()
            .map(|o| format!("- {}\n", talk_check::describe(o)))
            .collect();
        let title: String = format!("{} proposes: {}", self.shown(), summary.trim())
            .chars()
            .take(MAX_TITLE)
            .collect();
        let new = NewItem {
            kind: ItemKind::Decide,
            title,
            note: Some(note),
            workspace: Some(self.workspace.clone()),
            due: None,
            source: "task".into(),
            key: Some(format!("talk:{}:{}", self.terminal, &hash[..16])),
            once: true,
            terminal: Some(self.terminal.clone()),
            routine: None,
            place: None,
            extra: Extra {
                bot: Some(self.bot.clone()),
                settings_proposal: Some(proposal),
                ..Extra::default()
            },
        };
        inbox
            .change(|b, now| b.add(new, now).map(drop))
            .map_err(|e| format!("the proposal did not reach the Inbox: {e}"))?;
        Ok("passed: the proposal is in the user's Inbox. They apply it there.".into())
    }

    /// The Bot's name for the user.
    fn shown(&self) -> &str {
        match self.bot.as_str() {
            WORKSPACE_BOT => "Workspace Bot",
            name => name,
        }
    }

    /// Writes the Bot's new memory, if it gave one. The line for CHECK.md.
    pub(super) fn keep_memory(
        &self,
        memory: Option<&str>,
        records: &crate::config::Config,
    ) -> Result<Option<String>, String> {
        let Some(memory) = memory else {
            return Ok(None);
        };
        self.memory_files(records)?
            .write_memory(memory)
            .map_err(|e| format!("memory not written: {e}"))?;
        Ok(Some("passed: memory written.".to_owned()))
    }

    /// Adds the checked items to the Inbox. The line for CHECK.md.
    pub(super) fn add_items(
        &self,
        items: Vec<crate::routines::output::Item>,
        inbox: &Inbox,
    ) -> Result<Option<String>, String> {
        if items.is_empty() {
            return Ok(None);
        }
        let n = items.len();
        let news: Vec<NewItem> = items.into_iter().map(|i| self.talk_item(i)).collect();
        inbox
            .change(|b, now| {
                for new in news {
                    b.add(new, now)?;
                }
                Ok(())
            })
            .map_err(|e| format!("the items did not reach the Inbox: {e}"))?;
        Ok(Some(format!(
            "passed: {n} item(s) are in the user's Inbox now; an item with a key you used before in this talk is skipped."
        )))
    }

    /// An item the user asked for in this talk. It does not count against the
    /// Bot's daily limit: the user asked for it (ADR 0089).
    fn talk_item(&self, i: crate::routines::output::Item) -> NewItem {
        use muxa_protocol::InboxEntryKind;
        let kind = match i.kind {
            InboxEntryKind::Proposal => ItemKind::Decide,
            InboxEntryKind::Reply => ItemKind::Reply,
            InboxEntryKind::Todo => ItemKind::Todo,
            InboxEntryKind::Briefing | InboxEntryKind::Unknown => ItemKind::Read,
        };
        NewItem {
            kind,
            title: i.title,
            note: Some(i.body).filter(|b| !b.trim().is_empty()),
            workspace: Some(self.workspace.clone()),
            due: i.due,
            source: "task".into(),
            key: Some(format!("talk:{}:{}:{}", self.workspace, self.bot, i.key)),
            once: true,
            terminal: Some(self.terminal.clone()),
            routine: None,
            place: None,
            extra: Extra {
                links: i
                    .links
                    .into_iter()
                    .map(|l| muxa_protocol::v2::ItemLink {
                        url: l.url,
                        title: l.title,
                    })
                    .collect(),
                proposal: i.proposal.map(|p| muxa_protocol::v2::ItemProposal {
                    action: p.action,
                    target: p.target,
                    content: p.content,
                }),
                bot: Some(self.bot.clone()),
                settings_proposal: None,
                files: Vec::new(),
                waiting: false,
                category: None,
                thread: None,
            },
        }
    }

    /// The Bot's folder, also for a Bot the talk is about to propose.
    fn memory_files(&self, records: &crate::config::Config) -> Result<SoulFiles, String> {
        let all = records.load_workspaces()?;
        if let Some(bot) = all.bot(&self.workspace, &self.bot) {
            return Ok(bot.files());
        }
        let ws = all
            .get(&self.workspace)
            .ok_or("the talk's Workspace is gone")?;
        if self.bot == WORKSPACE_BOT {
            return super::workspace_talk::memory_files(ws);
        }
        crate::records::bots::name(&self.bot)?;
        let dir = crate::records::routines::routines_dir(ws)?
            .ok_or("the Workspace has no .muxa/ folder yet")?;
        Ok(SoulFiles {
            folder: dir.join(crate::records::bots::BOTS_DIR).join(&self.bot),
            bound: dir,
        })
    }
}
