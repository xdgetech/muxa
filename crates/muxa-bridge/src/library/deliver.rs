//! The Library on an agent's command line (ADR 0112 §3), for every start,
//! restart and resume: Claude Code gets the view and the memory folder,
//! Codex gets its instructions and the user's skills.

use std::path::Path;

use serde_json::json;

use super::view::{self, View};
use super::{Library, Part, codex};
use crate::records::Workspace;
use crate::records::workers::LaunchCommand;

/// Makes Claude Code load the view's `CLAUDE.md` and `.claude/rules`.
pub const CLAUDE_MD_ENV: &str = "CLAUDE_CODE_ADDITIONAL_DIRECTORIES_CLAUDE_MD";
const ADD_DIR: &str = "--add-dir";

/// What one agent start gets of the Library.
#[derive(Debug, Clone)]
pub struct Delivery {
    pub library: Library,
    pub part: Option<Part>,
    pub view: View,
    /// Where `~/.agents/skills` is, for Codex.
    pub home: Option<std::path::PathBuf>,
}

impl Delivery {
    /// The env the agent needs beside its flags.
    pub fn env(&self, command: &LaunchCommand) -> Vec<(String, String)> {
        if crate::launch::is_claude_code(command) {
            vec![(CLAUDE_MD_ENV.to_owned(), "1".to_owned())]
        } else {
            Vec::new()
        }
    }

    /// The allow rules a Bot under `dontAsk` needs: it reads the view and
    /// the Library, and writes its memory.
    pub fn bot_allow(&self) -> Vec<String> {
        let rule = |tool: &str, p: &Path| {
            format!("{tool}(/{}/**)", p.to_string_lossy().trim_end_matches('/'))
        };
        let mut out = vec![
            rule("Read", &self.view.dir),
            rule("Read", &self.view.library),
        ];
        if let Some(m) = &self.view.memory {
            out.push(rule("Edit", m));
        }
        out
    }
}

/// Blocking. The Library for an agent of `ws`, or the user's part alone for
/// the Capture assistant. None when the host has no Library or no state
/// dir; a Library that cannot be read is logged and left out, so the
/// agent still starts. `project` picks whose memory a Task of `ws` gets; one
/// that is gone counts as none.
pub fn prepare(
    config: &crate::config::Config,
    ws: Option<&Workspace>,
    project: Option<&str>,
) -> Option<Delivery> {
    let all = config.load_workspaces().ok()?;
    let library = Library::open(all.library())?;
    let state_dir = config.state_dir.as_deref()?;
    let mut part = ws.and_then(Library::part);
    if let (Some(part), Some(ws), Some(name)) = (&mut part, ws, project) {
        part.project = ws.project(name).cloned();
    }
    if ws.is_some() && part.is_none() {
        tracing::warn!("the Workspace's name cannot be a Library folder; set library = \"<name>\"");
    }
    match view::build(&library, part.as_ref(), state_dir) {
        Ok(view) => Some(Delivery {
            library,
            part,
            view,
            home: config.home.clone(),
        }),
        Err(e) => {
            tracing::warn!(error = %e, "the Library is left out of this start");
            None
        }
    }
}

/// Blocking. `command` with the Library. Claude Code: `--add-dir <view>` and
/// `autoMemoryDirectory` in muxa's settings. Codex: `-c` options with the
/// instructions, and the user's skills linked under its home. `extra` is a
/// Bot prompt Codex gets in the same instructions. Any other agent as it is.
pub fn command(
    command: LaunchCommand,
    working: &Path,
    delivery: Option<&Delivery>,
    extra: Option<&str>,
) -> Result<LaunchCommand, String> {
    if crate::launch::is_claude_code(&command) {
        let Some(d) = delivery else {
            return Ok(command);
        };
        let memory = d.view.memory.clone();
        let command = match memory {
            Some(dir) => crate::status_line::merge(command, working, move |s| {
                s["autoMemoryDirectory"] = json!(dir.to_string_lossy());
            })?,
            None => command,
        };
        return Ok(append(
            command,
            &[
                ADD_DIR.to_owned(),
                d.view.dir.to_string_lossy().into_owned(),
            ],
        ));
    }
    if !crate::launch::is_codex(&command) {
        return Ok(command);
    }
    if let Some((d, home)) = delivery.and_then(|d| Some((d, d.home.as_deref()?))) {
        match codex::link_user_skills(&d.library, home) {
            Ok(taken) if !taken.is_empty() => {
                tracing::warn!(skills = ?taken, "a user skill name is taken in ~/.agents/skills; not linked")
            }
            Ok(_) => {}
            Err(e) => tracing::warn!(error = %e, "the user's skills were not linked for Codex"),
        }
    }
    let text = codex::instructions(
        delivery.map(|d| &d.library),
        delivery.and_then(|d| d.part.as_ref()),
        delivery.and_then(|d| d.view.memory.as_deref()),
        working,
        extra,
    )
    .map_err(|e| e.to_string())?;
    Ok(match command {
        LaunchCommand::Shell(line) => {
            let flags = codex::shell_flags(&text);
            LaunchCommand::Shell(
                std::iter::once(line)
                    .chain(flags)
                    .collect::<Vec<_>>()
                    .join(" "),
            )
        }
        LaunchCommand::Native { program, mut args } => {
            args.extend(["-c".to_owned(), codex::FALLBACK_DOC.to_owned()]);
            if !text.trim().is_empty() {
                args.extend([
                    "-c".to_owned(),
                    format!("developer_instructions={}", codex::toml_string(&text)),
                ]);
            }
            LaunchCommand::Native { program, args }
        }
    })
}

/// [`command`] for a shell line.
pub fn line(
    line: String,
    working: &Path,
    delivery: Option<&Delivery>,
    extra: Option<&str>,
) -> Result<String, String> {
    match command(LaunchCommand::Shell(line), working, delivery, extra)? {
        LaunchCommand::Shell(line) => Ok(line),
        LaunchCommand::Native { .. } => Err("a shell line became a program".into()),
    }
}

fn append(command: LaunchCommand, words: &[String]) -> LaunchCommand {
    match command {
        LaunchCommand::Shell(line) => {
            let quoted: Vec<String> = words
                .iter()
                .map(|w| {
                    if w.starts_with('-') {
                        w.clone()
                    } else {
                        format!("'{}'", w.replace('\'', "'\\''"))
                    }
                })
                .collect();
            LaunchCommand::Shell(format!("{line} {}", quoted.join(" ")))
        }
        LaunchCommand::Native { program, mut args } => {
            args.extend(words.iter().cloned());
            LaunchCommand::Native { program, args }
        }
    }
}
