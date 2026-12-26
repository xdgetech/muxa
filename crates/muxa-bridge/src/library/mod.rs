//! The Library (ADR 0112): the user's instructions, rules, skills and each
//! Workspace's memory, read from one folder and handed to every agent.
//! File contents never reach a log (invariant 4).

pub mod codex;
pub mod deliver;
pub mod import;
pub mod sync;
pub mod view;

use std::io;
use std::path::{Path, PathBuf};

use crate::records::Workspace;
use crate::records::library::LibrarySettings;
use crate::records::projects::Project;

pub const INSTRUCTIONS: &str = "INSTRUCTIONS.md";
pub const RULES: &str = "rules";
pub const SKILLS: &str = "skills";
pub const WORKSPACES: &str = "workspaces";
pub const PROJECTS: &str = "projects";
pub const MEMORY: &str = "memory";
pub const MEMORY_INDEX: &str = "MEMORY.md";
pub const SKILL_FILE: &str = "SKILL.md";
/// Bytes, per instructions file and for all rules of one scope.
pub const MAX_INSTRUCTIONS: usize = 16 * 1024;
/// Claude Code loads this much of `MEMORY.md` (code.claude.com/docs/en/memory).
pub const MEMORY_HEAD_LINES: usize = 200;
pub const MEMORY_HEAD_BYTES: usize = 25 * 1000;
/// Bytes read of a `MEMORY.md` or a `SKILL.md`.
const MAX_FILE: usize = 256 * 1024;
/// Entries read from one folder.
const MAX_ENTRIES: usize = 200;

#[derive(Debug, thiserror::Error)]
pub enum LibraryError {
    #[error("cannot read {path}: {source}")]
    Read { path: PathBuf, source: io::Error },
    #[error("{path} {reason}")]
    Invalid { path: PathBuf, reason: String },
}

/// User items, or one Workspace's.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Scope {
    User,
    Workspace,
}

/// A skill folder with a `SKILL.md`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Skill {
    pub name: String,
    pub description: String,
    /// The folder as listed, under the Library or a repo.
    pub dir: PathBuf,
    pub scope: Scope,
}

/// The host's Library; it exists.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Library {
    /// Canonical.
    root: PathBuf,
}

/// One Workspace's part of the Library.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Part {
    /// The folder name under `workspaces/`, the view's name too.
    pub key: String,
    /// Claude's auto memory goes here.
    pub memory: bool,
    /// Its memory goes to this Project's folder instead (ADR 0126).
    pub project: Option<Project>,
}

impl Library {
    /// None while the folder does not exist: the Library is off.
    pub fn open(settings: &LibrarySettings) -> Option<Library> {
        let root = settings.path.as_ref()?.canonicalize().ok()?;
        root.is_dir().then_some(Library { root })
    }

    #[cfg(test)]
    pub fn at(root: &Path) -> Library {
        Library {
            root: root.canonicalize().unwrap(),
        }
    }

    pub fn root(&self) -> &Path {
        &self.root
    }

    /// `ws`'s part; None when its name cannot be a folder.
    pub fn part(ws: &Workspace) -> Option<Part> {
        Some(Part {
            key: ws.library.folder.clone()?,
            memory: ws.library.memory,
            project: None,
        })
    }

    /// `workspaces/<key>` or the root, as listed (not canonical).
    fn base(&self, part: Option<&Part>) -> PathBuf {
        match part {
            Some(p) => self.root.join(WORKSPACES).join(&p.key),
            None => self.root.clone(),
        }
    }

    /// Where `part`'s agents write: its Project's memory, else the
    /// Workspace's. It may not exist.
    pub fn memory_path(&self, part: &Part) -> PathBuf {
        let base = self.base(Some(part));
        match &part.project {
            Some(p) => base.join(PROJECTS).join(&p.name).join(MEMORY),
            None => base.join(MEMORY),
        }
    }

    /// The memory folder of `part`. It is created, so Claude can write.
    pub fn memory_dir(&self, part: &Part) -> Result<PathBuf, LibraryError> {
        let dir = self.memory_path(part);
        std::fs::create_dir_all(&dir).map_err(|source| LibraryError::Read {
            path: dir.clone(),
            source,
        })?;
        let real = self.inside(&dir)?;
        Ok(real)
    }

    /// `INSTRUCTIONS.md` of the user, or of `part`; empty when missing.
    pub fn instructions(&self, part: Option<&Part>) -> Result<String, LibraryError> {
        self.read(&self.base(part).join(INSTRUCTIONS), MAX_INSTRUCTIONS)
    }

    /// The rule files of one scope, by file name, with their text.
    pub fn rules(
        &self,
        part: Option<&Part>,
    ) -> Result<Vec<(String, PathBuf, String)>, LibraryError> {
        let dir = self.base(part).join(RULES);
        let mut out = Vec::new();
        let mut total = 0;
        for (name, path) in self.entries(&dir)? {
            if !name.ends_with(".md") {
                continue;
            }
            let text = self.read(&path, MAX_INSTRUCTIONS)?;
            total += text.len();
            if total > MAX_INSTRUCTIONS {
                return Err(LibraryError::Invalid {
                    path: dir,
                    reason: format!("holds more than {} KiB of rules", MAX_INSTRUCTIONS / 1024),
                });
            }
            out.push((name, path, text));
        }
        Ok(out)
    }

    /// The skills of one scope; a folder without a readable `SKILL.md` is skipped.
    pub fn skills(&self, part: Option<&Part>) -> Result<Vec<Skill>, LibraryError> {
        let scope = if part.is_some() {
            Scope::Workspace
        } else {
            Scope::User
        };
        let dir = self.base(part).join(SKILLS);
        let mut out = Vec::new();
        for (name, path) in self.entries(&dir)? {
            match self.read(&path.join(SKILL_FILE), MAX_FILE) {
                Ok(text) if !text.is_empty() => out.push(Skill {
                    description: front_matter(&text, "description").unwrap_or_default(),
                    name: front_matter(&text, "name").unwrap_or(name),
                    dir: path,
                    scope,
                }),
                Ok(_) => {}
                Err(e) => tracing::warn!(error = %e, "a Library skill is skipped"),
            }
        }
        Ok(out)
    }

    /// The first 200 lines or 25 KB of `part`'s `MEMORY.md`, whichever is less.
    pub fn memory_head(&self, part: &Part) -> Result<String, LibraryError> {
        let path = self.memory_path(part).join(MEMORY_INDEX);
        Ok(head(&self.read(&path, MAX_FILE)?))
    }

    /// Plain entries of `dir`, sorted, hidden ones left out; none when missing.
    fn entries(&self, dir: &Path) -> Result<Vec<(String, PathBuf)>, LibraryError> {
        let read = match std::fs::read_dir(dir) {
            Ok(r) => r,
            Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(Vec::new()),
            Err(source) => {
                return Err(LibraryError::Read {
                    path: dir.to_owned(),
                    source,
                });
            }
        };
        let mut out: Vec<(String, PathBuf)> = read
            .filter_map(Result::ok)
            .filter_map(|e| {
                let name = e.file_name().into_string().ok()?;
                (!name.starts_with('.')).then(|| (name, e.path()))
            })
            .take(MAX_ENTRIES)
            .collect();
        out.sort();
        Ok(out)
    }

    /// `path` resolved; it must stay inside the Library.
    fn inside(&self, path: &Path) -> Result<PathBuf, LibraryError> {
        let real = path.canonicalize().map_err(|source| LibraryError::Read {
            path: path.to_owned(),
            source,
        })?;
        if real.starts_with(&self.root) {
            Ok(real)
        } else {
            Err(LibraryError::Invalid {
                path: path.to_owned(),
                reason: "leads outside the Library".into(),
            })
        }
    }

    /// A UTF-8 regular file of at most `max` bytes inside the Library;
    /// empty when missing.
    pub fn read(&self, path: &Path, max: usize) -> Result<String, LibraryError> {
        let real = match self.inside(path) {
            Ok(real) => real,
            Err(LibraryError::Read { source, .. }) if source.kind() == io::ErrorKind::NotFound => {
                return Ok(String::new());
            }
            Err(e) => return Err(e),
        };
        read_bounded(&real, max)
    }
}

/// A UTF-8 regular file of at most `max` bytes, without NUL.
pub fn read_bounded(path: &Path, max: usize) -> Result<String, LibraryError> {
    use std::io::Read;
    let invalid = |reason: String| LibraryError::Invalid {
        path: path.to_owned(),
        reason,
    };
    let file = std::fs::File::open(path).map_err(|source| LibraryError::Read {
        path: path.to_owned(),
        source,
    })?;
    let meta = file.metadata().map_err(|source| LibraryError::Read {
        path: path.to_owned(),
        source,
    })?;
    if !meta.is_file() {
        return Err(invalid("must be a regular file".into()));
    }
    let mut bytes = Vec::new();
    file.take(max as u64 + 1)
        .read_to_end(&mut bytes)
        .map_err(|source| LibraryError::Read {
            path: path.to_owned(),
            source,
        })?;
    if bytes.len() > max {
        return Err(invalid(format!("is larger than {} KiB", max / 1024)));
    }
    if bytes.contains(&0) {
        return Err(invalid("has a NUL byte".into()));
    }
    String::from_utf8(bytes).map_err(|_| invalid("is not UTF-8".into()))
}

/// Pure. Claude's rule for `MEMORY.md`: 200 lines or 25 KB, cut at a line.
pub fn head(text: &str) -> String {
    let mut out = String::new();
    for line in text.lines().take(MEMORY_HEAD_LINES) {
        if out.len() + line.len() + 1 > MEMORY_HEAD_BYTES {
            break;
        }
        out.push_str(line);
        out.push('\n');
    }
    out
}

/// Pure. `key: value` from a `---` front matter, quotes trimmed.
pub fn front_matter(text: &str, key: &str) -> Option<String> {
    let mut lines = text.lines();
    if lines.next()?.trim() != "---" {
        return None;
    }
    for line in lines {
        if line.trim() == "---" {
            return None;
        }
        if let Some(value) = line.strip_prefix(key).and_then(|r| r.strip_prefix(':')) {
            let value = value.trim().trim_matches(|c| c == '"' || c == '\'');
            return (!value.is_empty()).then(|| value.to_owned());
        }
    }
    None
}

/// Every skill an agent of `part` gets: the Workspace's beat the user's of
/// the same folder name.
pub fn merged_skills(user: Vec<Skill>, workspace: Vec<Skill>) -> Vec<Skill> {
    let folder = |s: &Skill| s.dir.file_name().map(|n| n.to_owned());
    let mut out: Vec<Skill> = user
        .into_iter()
        .filter(|u| !workspace.iter().any(|w| folder(w) == folder(u)))
        .collect();
    out.extend(workspace);
    out
}

#[cfg(test)]
pub(crate) mod tests;
