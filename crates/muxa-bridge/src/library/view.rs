//! The view an agent start gets (ADR 0112 §3): `<state dir>/library-view/<key>/`
//! with `CLAUDE.md` (the joined instructions), and links to the skills and
//! rules. Built beside it and renamed into place.

use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

use super::{Library, LibraryError, Part, merged_skills};

const VIEWS: &str = "library-view";
/// The Capture assistant's view: the user's part only. Workspace keys never
/// start with a dot.
const USER_KEY: &str = ".user";
/// The views of Projects, in a folder no Workspace key can name.
const PROJECT_VIEWS: &str = ".projects";
const CLAUDE_MD: &str = "CLAUDE.md";

static NEXT: AtomicU64 = AtomicU64::new(0);

/// What an agent start gets of the Library.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct View {
    /// For Claude's `--add-dir`.
    pub dir: PathBuf,
    /// Claude's `autoMemoryDirectory`; None without shared memory.
    pub memory: Option<PathBuf>,
    /// The Library's root, which Bots may read.
    pub library: PathBuf,
}

/// Blocking. Builds the view of `part`, or the user's part alone.
pub fn build(lib: &Library, part: Option<&Part>, state_dir: &Path) -> Result<View, LibraryError> {
    let views = state_dir.join(VIEWS);
    let key = part.map_or(USER_KEY, |p| p.key.as_str());
    let io = |path: &Path| {
        let path = path.to_owned();
        move |source| LibraryError::Read { path, source }
    };
    std::fs::create_dir_all(&views).map_err(io(&views))?;
    let n = NEXT.fetch_add(1, Ordering::Relaxed);
    let tmp = views.join(format!(
        ".tmp-{}-{}-{n}",
        std::process::id(),
        key.trim_start_matches('.')
    ));
    let _ = std::fs::remove_dir_all(&tmp);
    let filled = fill(lib, part, &tmp);
    if let Err(e) = filled {
        let _ = std::fs::remove_dir_all(&tmp);
        return Err(e);
    }
    let dir = match part.and_then(|p| p.project.as_ref()) {
        Some(project) => {
            let own = views.join(PROJECT_VIEWS).join(key);
            std::fs::create_dir_all(&own).map_err(io(&own))?;
            own.join(&project.name)
        }
        None => views.join(key),
    };
    // rename(2) does not replace a folder that has entries: move the old
    // one aside first.
    let old = views.join(format!(".old-{}-{n}", std::process::id()));
    let had = std::fs::rename(&dir, &old).is_ok();
    let placed = std::fs::rename(&tmp, &dir).map_err(io(&dir));
    if had {
        let _ = std::fs::remove_dir_all(&old);
    }
    if let Err(e) = placed {
        let _ = std::fs::remove_dir_all(&tmp);
        return Err(e);
    }
    let memory = match part {
        Some(p) if p.memory => Some(lib.memory_dir(p)?),
        _ => None,
    };
    Ok(View {
        dir,
        memory,
        library: lib.root().to_owned(),
    })
}

fn fill(lib: &Library, part: Option<&Part>, tmp: &Path) -> Result<(), LibraryError> {
    let io = |path: &Path| {
        let path = path.to_owned();
        move |source| LibraryError::Read { path, source }
    };
    let skills_dir = tmp.join(".claude/skills");
    let rules_dir = tmp.join(".claude/rules");
    std::fs::create_dir_all(&skills_dir).map_err(io(&skills_dir))?;
    std::fs::create_dir_all(&rules_dir).map_err(io(&rules_dir))?;
    std::fs::write(tmp.join(CLAUDE_MD), joined_instructions(lib, part)?).map_err(io(tmp))?;
    let ws_skills = match part {
        Some(p) => lib.skills(Some(p))?,
        None => Vec::new(),
    };
    for skill in merged_skills(lib.skills(None)?, ws_skills) {
        let Some(name) = skill.dir.file_name() else {
            continue;
        };
        let link = skills_dir.join(name);
        std::os::unix::fs::symlink(&skill.dir, &link).map_err(io(&link))?;
    }
    let mut rules = lib.rules(None)?;
    if let Some(p) = part {
        let ws = lib.rules(Some(p))?;
        rules.retain(|(name, _, _)| !ws.iter().any(|(n, _, _)| n == name));
        rules.extend(ws);
    }
    for (name, path, _) in rules {
        let link = rules_dir.join(&name);
        std::os::unix::fs::symlink(&path, &link).map_err(io(&link))?;
    }
    Ok(())
}

/// The user's instructions, then the Workspace's, then what the agent must
/// know about its Project, as one text.
pub fn joined_instructions(lib: &Library, part: Option<&Part>) -> Result<String, LibraryError> {
    let mut out = lib.instructions(None)?;
    if let Some(p) = part {
        let ws = lib.instructions(Some(p))?;
        if !ws.is_empty() {
            if !out.is_empty() && !out.ends_with("\n\n") {
                out.push_str(if out.ends_with('\n') { "\n" } else { "\n\n" });
            }
            out.push_str(&ws);
        }
        if let Some(text) = project_text(lib, p)? {
            if !out.is_empty() {
                out.push_str(if out.ends_with('\n') { "\n" } else { "\n\n" });
            }
            out.push_str(&text);
        }
    }
    Ok(out)
}

/// The Project, and the Workspace's memory: the agent reads both memories
/// and writes only its Project's.
fn project_text(lib: &Library, part: &Part) -> Result<Option<String>, LibraryError> {
    let Some(project) = &part.project else {
        return Ok(None);
    };
    let mut out = format!("## Project: {}\n", project.name);
    if let Some(d) = &project.description {
        out.push_str(&format!("\n{d}\n"));
    }
    if part.memory {
        let shared = Part {
            project: None,
            ..part.clone()
        };
        out.push_str(&format!(
            "\nYour memory folder belongs to this Project. No other Project gets it. \
             The memory of the whole Workspace is in {}. Read it, but do not write there. \
             Its MEMORY.md as it is now:\n\n{}",
            lib.memory_path(&shared).display(),
            lib.memory_head(&shared)?
        ));
    }
    Ok(Some(out))
}
