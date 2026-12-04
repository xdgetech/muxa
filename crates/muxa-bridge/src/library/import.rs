//! Bring in memory and skills from a login, once (ADR 0112 §6), and the
//! Library's problems. Only named files are read: never credentials,
//! `.claude.json`, settings, hooks or plugins. Nothing in the login changes.

use std::path::{Path, PathBuf};

use super::{
    INSTRUCTIONS, Library, LibraryError, MAX_INSTRUCTIONS, MEMORY, MEMORY_INDEX, Part, RULES,
    SKILL_FILE, SKILLS, WORKSPACES, read_bounded,
};
use crate::records::Workspace;
use crate::records::subscriptions::Subscription;
use crate::records::workers::WorkerAgent;

/// Bytes, per copied file.
const MAX_COPY: usize = 1024 * 1024;
/// Files, per skill folder.
const MAX_SKILL_FILES: usize = 200;
/// The old Workspace skills folder (before ADR 0112).
pub const OLD_SKILLS: &str = ".muxa/skills/.claude/skills";

/// What one import brought in.
#[derive(Debug, Default, Clone, PartialEq, Eq)]
pub struct Imported {
    pub memory_files: usize,
    pub skills: usize,
    pub rules: usize,
    pub instructions: bool,
    /// Files left out, with why; names only.
    pub skipped: Vec<String>,
}

/// Blocking. Copies the login's memory for each of `workspaces`' repos into
/// that Workspace's memory, and its skills, rules and instructions into the
/// user's part. A name already taken gets `-<login>`.
pub fn import(
    lib: &Library,
    login: &Subscription,
    workspaces: &[Workspace],
) -> Result<Imported, LibraryError> {
    let mut out = Imported::default();
    let home = &login.home;
    let (doc, skills_dir) = match login.agent {
        WorkerAgent::ClaudeCode => ("CLAUDE.md", Some(home.join(SKILLS))),
        WorkerAgent::Codex => ("AGENTS.md", None),
    };
    if login.agent == WorkerAgent::ClaudeCode {
        for ws in workspaces {
            let Some(part) = Library::part(ws) else {
                continue;
            };
            for repo in ws.repo_list() {
                let from = home.join("projects").join(project_key(&repo)).join(MEMORY);
                out.memory_files += memory(lib, &part, &from, &login.name, &mut out.skipped)?;
            }
        }
        out.rules = copy_rules(lib, &home.join(RULES), &login.name, &mut out.skipped)?;
    }
    if let Some(dir) = skills_dir {
        out.skills = copy_skills(lib, &dir, &login.name, &mut out.skipped)?;
    }
    out.instructions = instructions(lib, &home.join(doc), &login.name, &mut out.skipped)?;
    Ok(out)
}

/// Pure. Claude Code's folder name for a project: the path with every
/// character but letters, digits and `-` as `-`.
pub fn project_key(path: &Path) -> String {
    path.to_string_lossy()
        .chars()
        .map(|c| {
            if c.is_ascii_alphanumeric() || c == '-' {
                c
            } else {
                '-'
            }
        })
        .collect()
}

fn io(path: &Path) -> impl FnOnce(std::io::Error) -> LibraryError {
    let path = path.to_owned();
    move |source| LibraryError::Read { path, source }
}

/// Regular files directly in `dir`, sorted; none when it is missing.
fn files(dir: &Path) -> Vec<(String, PathBuf)> {
    let Ok(read) = std::fs::read_dir(dir) else {
        return Vec::new();
    };
    let mut out: Vec<(String, PathBuf)> = read
        .filter_map(Result::ok)
        .filter(|e| e.file_type().is_ok_and(|t| t.is_file()))
        .filter_map(|e| Some((e.file_name().into_string().ok()?, e.path())))
        .filter(|(n, _)| !n.starts_with('.'))
        .collect();
    out.sort();
    out
}

/// `name` in `dir`, or `<stem>-<login><ext>` when taken by other content.
/// None when the same text is already there.
fn free_name(dir: &Path, name: &str, login: &str, text: &str) -> Option<PathBuf> {
    let first = dir.join(name);
    match std::fs::read_to_string(&first) {
        Err(_) => return Some(first),
        Ok(same) if same == text => return None,
        Ok(_) => {}
    }
    let (stem, ext) = match name.rsplit_once('.') {
        Some((s, e)) => (s, format!(".{e}")),
        None => (name, String::new()),
    };
    let other = dir.join(format!("{stem}-{login}{ext}"));
    match std::fs::read_to_string(&other) {
        Ok(same) if same == text => None,
        _ => Some(other),
    }
}

fn memory(
    lib: &Library,
    part: &Part,
    from: &Path,
    login: &str,
    skipped: &mut Vec<String>,
) -> Result<usize, LibraryError> {
    let source = files(from);
    if source.is_empty() {
        return Ok(0);
    }
    let to = lib.memory_dir(part)?;
    let mut n = 0;
    for (name, path) in source {
        let Ok(text) = read_bounded(&path, MAX_COPY) else {
            skipped.push(format!("memory {name}"));
            continue;
        };
        if name == MEMORY_INDEX {
            let index = to.join(MEMORY_INDEX);
            let mut current = lib.read(&index, MAX_COPY)?;
            let mut added = false;
            for line in text.lines().filter(|l| !l.trim().is_empty()) {
                if !current.lines().any(|c| c == line) {
                    if !current.is_empty() && !current.ends_with('\n') {
                        current.push('\n');
                    }
                    current.push_str(line);
                    current.push('\n');
                    added = true;
                }
            }
            if added {
                std::fs::write(&index, current).map_err(io(&index))?;
                n += 1;
            }
            continue;
        }
        if let Some(dest) = free_name(&to, &name, login, &text) {
            std::fs::write(&dest, text).map_err(io(&dest))?;
            n += 1;
        }
    }
    Ok(n)
}

fn copy_rules(
    lib: &Library,
    from: &Path,
    login: &str,
    skipped: &mut Vec<String>,
) -> Result<usize, LibraryError> {
    let source = files(from);
    if source.is_empty() {
        return Ok(0);
    }
    let to = lib.root().join(RULES);
    std::fs::create_dir_all(&to).map_err(io(&to))?;
    let mut n = 0;
    for (name, path) in source.into_iter().filter(|(n, _)| n.ends_with(".md")) {
        match read_bounded(&path, MAX_INSTRUCTIONS) {
            Ok(text) => {
                if let Some(dest) = free_name(&to, &name, login, &text) {
                    std::fs::write(&dest, text).map_err(io(&dest))?;
                    n += 1;
                }
            }
            Err(_) => skipped.push(format!("rule {name}")),
        }
    }
    Ok(n)
}

fn copy_skills(
    lib: &Library,
    from: &Path,
    login: &str,
    skipped: &mut Vec<String>,
) -> Result<usize, LibraryError> {
    let Ok(read) = std::fs::read_dir(from) else {
        return Ok(0);
    };
    let to = lib.root().join(SKILLS);
    let mut n = 0;
    let mut dirs: Vec<(String, PathBuf)> = read
        .filter_map(Result::ok)
        .filter(|e| e.file_type().is_ok_and(|t| t.is_dir()))
        .filter_map(|e| Some((e.file_name().into_string().ok()?, e.path())))
        .filter(|(n, p)| !n.starts_with('.') && p.join(SKILL_FILE).is_file())
        .collect();
    dirs.sort();
    for (name, path) in dirs {
        let mut dest = to.join(&name);
        if dest.exists() {
            dest = to.join(format!("{name}-{login}"));
            if dest.exists() {
                continue;
            }
        }
        match copy_tree(&path, &dest, &mut 0) {
            Ok(()) => n += 1,
            Err(_) => {
                let _ = std::fs::remove_dir_all(&dest);
                skipped.push(format!("skill {name}"));
            }
        }
    }
    Ok(n)
}

/// Regular files and folders only; a symlink is left out.
fn copy_tree(from: &Path, to: &Path, count: &mut usize) -> Result<(), LibraryError> {
    std::fs::create_dir_all(to).map_err(io(to))?;
    for entry in std::fs::read_dir(from)
        .map_err(io(from))?
        .filter_map(Result::ok)
    {
        let Ok(kind) = entry.file_type() else {
            continue;
        };
        let target = to.join(entry.file_name());
        if kind.is_dir() {
            copy_tree(&entry.path(), &target, count)?;
        } else if kind.is_file() {
            *count += 1;
            if *count > MAX_SKILL_FILES {
                return Err(LibraryError::Invalid {
                    path: from.to_owned(),
                    reason: format!("has more than {MAX_SKILL_FILES} files"),
                });
            }
            let path = entry.path();
            let meta = std::fs::metadata(&path).map_err(io(&path))?;
            if meta.len() > MAX_COPY as u64 {
                return Err(LibraryError::Invalid {
                    path,
                    reason: "is too large".into(),
                });
            }
            std::fs::copy(&path, &target).map_err(io(&target))?;
        }
    }
    Ok(())
}

fn instructions(
    lib: &Library,
    from: &Path,
    login: &str,
    skipped: &mut Vec<String>,
) -> Result<bool, LibraryError> {
    let Ok(text) = read_bounded(from, MAX_INSTRUCTIONS) else {
        return Ok(false);
    };
    if text.trim().is_empty() {
        return Ok(false);
    }
    let path = lib.root().join(INSTRUCTIONS);
    let current = lib.read(&path, MAX_INSTRUCTIONS)?;
    if current.contains(text.trim()) {
        return Ok(false);
    }
    let joined = if current.trim().is_empty() {
        text
    } else {
        format!("{}\n\n# From {login}\n\n{}", current.trim_end(), text)
    };
    if joined.len() > MAX_INSTRUCTIONS {
        skipped.push(format!(
            "instructions: over {} KiB",
            MAX_INSTRUCTIONS / 1024
        ));
        return Ok(false);
    }
    std::fs::write(&path, joined).map_err(io(&path))?;
    Ok(true)
}

/// Blocking. What the user should fix: Workspace skills still in the old
/// folder, and login skills that share a Library skill's name.
pub fn problems(lib: &Library, workspaces: &[Workspace], logins: &[Subscription]) -> Vec<String> {
    let mut out = Vec::new();
    for ws in workspaces {
        if ws.root.join(OLD_SKILLS).is_dir() {
            let to = ws
                .library
                .folder
                .as_deref()
                .map(|f| format!("{WORKSPACES}/{f}/{SKILLS}/"))
                .unwrap_or_else(|| "the Library".into());
            out.push(format!(
                "Workspace {:?} keeps skills in {OLD_SKILLS}: move them to {to} and remove --add-dir from its agent command",
                ws.name
            ));
        }
    }
    let names: Vec<String> = lib
        .skills(None)
        .unwrap_or_default()
        .iter()
        .filter_map(|s| s.dir.file_name()?.to_str().map(str::to_owned))
        .collect();
    for login in logins.iter().filter(|l| l.agent == WorkerAgent::ClaudeCode) {
        for name in &names {
            if login
                .home
                .join(SKILLS)
                .join(name)
                .join(SKILL_FILE)
                .is_file()
            {
                out.push(format!(
                    "Login {:?} has its own skill {name:?}: the login's copy wins in Claude Code",
                    login.name
                ));
            }
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::library::tests::{skill, temp, write};

    fn login(home: &Path) -> Subscription {
        Subscription {
            name: "work".into(),
            agent: WorkerAgent::ClaudeCode,
            home: home.to_owned(),
            plan: None,
            default_login: false,
        }
    }

    fn workspace(name: &str, repo: &Path) -> Workspace {
        let toml = format!(
            "[[workspace]]\nname = \"{name}\"\nroot = \"{}\"\nrepos = [\"{}\"]\n",
            repo.parent().unwrap().display(),
            repo.display()
        );
        crate::records::Workspaces::parse(&toml, Path::new("w.toml"), None)
            .unwrap()
            .all()[0]
            .clone()
    }

    #[test]
    fn project_keys_match_claude_codes_folders() {
        assert_eq!(
            project_key(Path::new("/Users/me/Projects/x/.worktrees/a_b")),
            "-Users-me-Projects-x--worktrees-a-b"
        );
    }

    #[test]
    fn import_copies_memory_skills_and_instructions_and_never_credentials() {
        let base = temp("import");
        let repo = base.join("code/app");
        std::fs::create_dir_all(&repo).unwrap();
        let ws = workspace("app", &repo);
        let home = base.join("login");
        let mem = home
            .join("projects")
            .join(project_key(&ws.repo_list()[0]))
            .join("memory");
        write(
            &mem.join("MEMORY.md"),
            "- [Build](build.md)\n- [Shared](shared.md)\n",
        );
        write(&mem.join("build.md"), "make check\n");
        write(&mem.join("shared.md"), "from the login\n");
        write(&home.join(".credentials.json"), "{\"secret\":1}");
        write(&home.join("settings.json"), "{}");
        write(&home.join("CLAUDE.md"), "Login rules.\n");
        write(&home.join("rules/style.md"), "style\n");
        skill(&home.join("skills"), "qa", "login qa");
        let lib_dir = base.join("lib");
        write(
            &lib_dir.join("workspaces/app/memory/MEMORY.md"),
            "- [Shared](shared.md)\n",
        );
        write(
            &lib_dir.join("workspaces/app/memory/shared.md"),
            "already here\n",
        );
        write(&lib_dir.join("INSTRUCTIONS.md"), "Mine.\n");
        let lib = Library::at(&lib_dir);

        let got = import(&lib, &login(&home), std::slice::from_ref(&ws)).unwrap();
        assert_eq!(got.skills, 1);
        assert_eq!(got.rules, 1);
        assert!(got.instructions);
        let memory = lib.root().join("workspaces/app/memory");
        assert_eq!(
            std::fs::read_to_string(memory.join("MEMORY.md")).unwrap(),
            "- [Shared](shared.md)\n- [Build](build.md)\n"
        );
        assert_eq!(
            std::fs::read_to_string(memory.join("build.md")).unwrap(),
            "make check\n"
        );
        assert_eq!(
            std::fs::read_to_string(memory.join("shared.md")).unwrap(),
            "already here\n"
        );
        assert_eq!(
            std::fs::read_to_string(memory.join("shared-work.md")).unwrap(),
            "from the login\n"
        );
        assert!(lib.root().join("skills/qa/SKILL.md").is_file());
        assert!(lib.root().join("rules/style.md").is_file());
        let ins = std::fs::read_to_string(lib.root().join("INSTRUCTIONS.md")).unwrap();
        assert_eq!(ins, "Mine.\n\n# From work\n\nLogin rules.\n");
        let all: Vec<_> = walk(lib.root());
        assert!(
            !all.iter()
                .any(|p| p.ends_with(".credentials.json") || p.ends_with("settings.json")),
            "{all:?}"
        );
        assert!(
            home.join(".credentials.json").is_file(),
            "the login is unchanged"
        );

        // A second import adds nothing.
        let again = import(&lib, &login(&home), std::slice::from_ref(&ws)).unwrap();
        assert_eq!(
            (again.memory_files, again.rules, again.instructions),
            (0, 0, false)
        );
        assert_eq!(
            again.skills, 1,
            "a taken skill name gets the login's suffix"
        );
        assert!(lib.root().join("skills/qa-work/SKILL.md").is_file());

        // Problems: the login's own qa skill shadows the Library's.
        let problems = problems(&lib, std::slice::from_ref(&ws), &[login(&home)]);
        assert_eq!(problems.len(), 1, "{problems:?}");
        assert!(problems[0].contains("\"qa\""), "{problems:?}");
    }

    fn walk(dir: &Path) -> Vec<PathBuf> {
        let mut out = Vec::new();
        for e in std::fs::read_dir(dir).unwrap().filter_map(Result::ok) {
            if e.file_type().unwrap().is_dir() {
                out.extend(walk(&e.path()));
            } else {
                out.push(e.path());
            }
        }
        out
    }

    #[test]
    fn the_old_skills_folder_is_a_problem() {
        let base = temp("old-skills");
        let repo = base.join("ws/app");
        std::fs::create_dir_all(&repo).unwrap();
        std::fs::create_dir_all(base.join("ws").join(OLD_SKILLS)).unwrap();
        let ws = workspace("ws", &repo);
        let lib_dir = base.join("lib");
        std::fs::create_dir_all(&lib_dir).unwrap();
        let found = problems(&Library::at(&lib_dir), &[ws], &[]);
        assert_eq!(found.len(), 1);
        assert!(found[0].contains("workspaces/ws/skills/"), "{found:?}");
    }
}
