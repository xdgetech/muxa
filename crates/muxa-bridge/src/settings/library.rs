//! Settings › Library (ADR 0112 §7): the view of the Library, and the ops
//! that act on it rather than on `workspaces.toml`: instructions, import
//! and Sync now.

use std::path::{Path, PathBuf};

use muxa_protocol::settings::{LibrarySkill, LibraryWorkspace, SettingsLibrary};
use serde::Deserialize;

use super::files::Revision;
use crate::library::{self, INSTRUCTIONS, Library, MAX_INSTRUCTIONS, MEMORY, MEMORY_INDEX, Scope};
use crate::records::Workspaces;

const DEFAULT_PATH: &str = "~/.config/muxa/library";

/// `[library]` as written.
#[derive(Deserialize, Default)]
pub struct FileLibrary {
    path: Option<String>,
    #[serde(default)]
    remote_sync: bool,
}

/// What the store needs to sync: the state dir and the host's name.
#[derive(Debug, Clone, Default)]
pub struct SyncPlace {
    pub state_dir: Option<PathBuf>,
    pub host: String,
}

/// Blocking. The Library as it is now. `loaded` is None while the
/// workspaces file does not load: the view then shows the path only.
pub fn view(
    raw: Option<FileLibrary>,
    loaded: Option<&Workspaces>,
    place: &SyncPlace,
    revision: &mut Revision,
) -> SettingsLibrary {
    let raw = raw.unwrap_or_default();
    let mut out = SettingsLibrary {
        path: raw.path.unwrap_or_else(|| DEFAULT_PATH.to_owned()),
        remote_sync: raw.remote_sync,
        ..Default::default()
    };
    let Some(all) = loaded else { return out };
    let Some(lib) = Library::open(all.library()) else {
        return out;
    };
    out.exists = true;
    let git = library::sync::status(&lib);
    out.remote = git.remote;
    out.ahead = git.ahead;
    out.behind = git.behind;
    if let Some(dir) = &place.state_dir {
        let state = library::sync::read_state(dir);
        out.last_sync = state.last;
        out.problems.extend(state.problem);
    }
    out.problems.extend(library::import::problems(
        &lib,
        all.all(),
        all.subscriptions(),
    ));
    out.instructions = read_instructions(&lib, &lib.root().join(INSTRUCTIONS), revision);
    let linked = |s: &library::Skill| LibrarySkill {
        name: s.name.clone(),
        description: s.description.clone(),
        workspace: None,
        codex: "linked".into(),
    };
    out.skills = lib
        .skills(None)
        .unwrap_or_default()
        .iter()
        .map(linked)
        .collect();
    for ws in all.all() {
        let Some(part) = Library::part(ws) else {
            continue;
        };
        let base = lib.root().join(library::WORKSPACES).join(&part.key);
        let skills = lib.skills(Some(&part)).unwrap_or_default();
        out.skills.extend(
            skills
                .iter()
                .filter(|s| s.scope == Scope::Workspace)
                .map(|s| LibrarySkill {
                    workspace: Some(ws.name.clone()),
                    codex: "index".into(),
                    ..linked(s)
                }),
        );
        let (files, bytes) = memory_size(&base.join(MEMORY));
        let lines = lib
            .read(&base.join(MEMORY).join(MEMORY_INDEX), 1024 * 1024)
            .map_or(0, |t| t.lines().count() as u32);
        out.workspaces.push(LibraryWorkspace {
            workspace: ws.name.clone(),
            instructions: read_instructions(&lib, &base.join(INSTRUCTIONS), revision),
            memory_files: files,
            memory_bytes: bytes,
            memory_lines: lines,
        });
    }
    out
}

fn read_instructions(lib: &Library, path: &Path, revision: &mut Revision) -> Option<String> {
    let text = lib.read(path, MAX_INSTRUCTIONS).ok()?;
    revision.add(path, (!text.is_empty()).then_some(text.as_bytes()));
    Some(text)
}

fn memory_size(dir: &Path) -> (u32, u64) {
    let Ok(read) = std::fs::read_dir(dir) else {
        return (0, 0);
    };
    read.filter_map(Result::ok)
        .filter_map(|e| e.metadata().ok().filter(|m| m.is_file()))
        .fold((0, 0), |(n, b), m| (n + 1, b + m.len()))
}

/// What library ops do once the files are written.
#[derive(Debug, Default)]
pub struct LibraryEffects {
    pub create: bool,
    /// None: the user's part; else a Workspace's name.
    pub instructions: Vec<(Option<String>, String)>,
    pub imports: Vec<String>,
    pub sync: bool,
}

impl LibraryEffects {
    pub fn is_empty(&self) -> bool {
        !self.create && self.instructions.is_empty() && self.imports.is_empty() && !self.sync
    }
}

/// Blocking. Checks what can be checked before any file is written.
pub fn check(effects: &LibraryEffects, all: &Workspaces) -> Result<(), String> {
    for (ws, text) in &effects.instructions {
        if text.len() > MAX_INSTRUCTIONS {
            return Err(format!(
                "instructions are larger than {} KiB",
                MAX_INSTRUCTIONS / 1024
            ));
        }
        if let Some(name) = ws {
            let found = all
                .get(name)
                .ok_or_else(|| format!("no Workspace named {name:?}"))?;
            Library::part(found).ok_or_else(|| {
                format!("Workspace {name:?} has no Library folder; set its library name")
            })?;
        }
    }
    for name in &effects.imports {
        if !all.subscriptions().iter().any(|s| &s.name == name) {
            return Err(format!("no subscription named {name:?}"));
        }
    }
    let needs = !effects.instructions.is_empty() || !effects.imports.is_empty();
    if needs && !effects.create && Library::open(all.library()).is_none() {
        return Err("this host has no Library folder; create it first".into());
    }
    Ok(())
}

/// Blocking. Applies `effects` after the files are written.
pub fn apply(effects: &LibraryEffects, all: &Workspaces, place: &SyncPlace) -> Result<(), String> {
    if effects.is_empty() {
        return Ok(());
    }
    if effects.create {
        let path = all
            .library()
            .path
            .as_ref()
            .ok_or("the Library has no path; set HOME or [library] path")?;
        std::fs::create_dir_all(path)
            .map_err(|e| format!("cannot create {}: {e}", path.display()))?;
    }
    let lib = Library::open(all.library()).ok_or("this host has no Library folder")?;
    for (ws, text) in &effects.instructions {
        let dir = match ws
            .as_deref()
            .and_then(|n| all.get(n))
            .and_then(Library::part)
        {
            Some(part) => lib.root().join(library::WORKSPACES).join(part.key),
            None => lib.root().to_owned(),
        };
        std::fs::create_dir_all(&dir)
            .map_err(|e| format!("cannot create {}: {e}", dir.display()))?;
        super::files::write_atomic(&dir.join(INSTRUCTIONS), text).map_err(|e| e.to_string())?;
    }
    for name in &effects.imports {
        let login = all
            .subscriptions()
            .iter()
            .find(|s| &s.name == name)
            .ok_or_else(|| format!("no subscription named {name:?}"))?;
        let got = library::import::import(&lib, login, all.all()).map_err(|e| e.to_string())?;
        tracing::info!(
            subscription = %name,
            memory = got.memory_files,
            skills = got.skills,
            rules = got.rules,
            skipped = got.skipped.len(),
            "brought in from a login"
        );
    }
    if effects.sync {
        // Sync now runs while a problem stands; its outcome shows in the view.
        match &place.state_dir {
            Some(dir) => drop(library::sync::sync_at(dir, &lib, &place.host)),
            None => tracing::warn!("no state dir: the Library sync is not kept"),
        }
    }
    Ok(())
}
