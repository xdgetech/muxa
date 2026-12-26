//! What Codex gets of the Library (ADR 0112 §3): one `developer_instructions`
//! text, the repo's `CLAUDE.md` as a fallback project doc, and the user's
//! skills as links in `~/.agents/skills`.

use std::path::{Path, PathBuf};

use super::{Library, LibraryError, Part, SKILL_FILE, Skill, front_matter, read_bounded};

/// The documented user skill folder; outside every login (`CODEX_HOME`).
const AGENT_SKILLS: &str = ".agents/skills";
const REPO_SKILLS: &str = ".claude/skills";
const MAX_SKILL: usize = 256 * 1024;
pub const FALLBACK_DOC: &str = r#"project_doc_fallback_filenames=["CLAUDE.md"]"#;

/// Blocking. The developer instructions: the instructions and rules, the
/// memory head and where to write memory, and an index of the skills Codex
/// does not find by itself. `extra` is a talk's Bot prompt (ADR 0114 §4).
pub fn instructions(
    lib: Option<&Library>,
    part: Option<&Part>,
    memory: Option<&Path>,
    working: &Path,
    extra: Option<&str>,
) -> Result<String, LibraryError> {
    let mut out = String::new();
    let mut index: Vec<Skill> = Vec::new();
    if let Some(lib) = lib {
        out.push_str(&super::view::joined_instructions(lib, part)?);
        let mut rules = lib.rules(None)?;
        if let Some(p) = part {
            let ws = lib.rules(Some(p))?;
            rules.retain(|(name, _, _)| !ws.iter().any(|(n, _, _)| n == name));
            rules.extend(ws);
            index.extend(lib.skills(Some(p))?);
        }
        for (_, _, text) in rules {
            section(&mut out, None, &text);
        }
        if let (Some(p), Some(dir)) = (part, memory) {
            let head = lib.memory_head(p)?;
            let rule = format!(
                "Shared memory for this {} is in {}. Save what later work should know as a file there, and add one line for it to MEMORY.md. MEMORY.md as it is now:",
                if p.project.is_some() {
                    "Project"
                } else {
                    "Workspace"
                },
                dir.display()
            );
            section(&mut out, Some("Memory"), &format!("{rule}\n\n{head}"));
        }
    }
    index.extend(repo_skills(working));
    if !index.is_empty() {
        let lines: Vec<String> = index
            .iter()
            .map(|s| {
                format!(
                    "- {}: {} (read {})",
                    s.name,
                    s.description,
                    s.dir.join(SKILL_FILE).display()
                )
            })
            .collect();
        section(
            &mut out,
            Some("Skills"),
            &format!(
                "These skills are not in your skill list. When one fits the task, read its SKILL.md and follow it.\n{}",
                lines.join("\n")
            ),
        );
    }
    if let Some(extra) = extra {
        section(&mut out, None, extra);
    }
    Ok(out)
}

fn section(out: &mut String, title: Option<&str>, text: &str) {
    if text.trim().is_empty() {
        return;
    }
    if !out.is_empty() {
        out.push_str(if out.ends_with('\n') { "\n" } else { "\n\n" });
    }
    if let Some(t) = title {
        out.push_str(&format!("## {t}\n\n"));
    }
    out.push_str(text.trim_end());
    out.push('\n');
}

/// Blocking. The repo's `.claude/skills` under `working`: Codex reads only
/// `.agents/skills`. Unreadable ones are skipped.
fn repo_skills(working: &Path) -> Vec<Skill> {
    let dir = working.join(REPO_SKILLS);
    let Ok(read) = std::fs::read_dir(&dir) else {
        return Vec::new();
    };
    let mut out: Vec<Skill> = read
        .filter_map(Result::ok)
        .filter_map(|e| {
            let name = e.file_name().into_string().ok()?;
            if name.starts_with('.') {
                return None;
            }
            let text = read_bounded(&e.path().join(SKILL_FILE), MAX_SKILL).ok()?;
            Some(Skill {
                description: front_matter(&text, "description").unwrap_or_default(),
                name: front_matter(&text, "name").unwrap_or(name),
                dir: e.path(),
                scope: super::Scope::Workspace,
            })
        })
        .take(100)
        .collect();
    out.sort_by(|a, b| a.name.cmp(&b.name));
    out
}

/// Pure. The `-c` words for a shell line, each one quoted.
pub fn shell_flags(instructions: &str) -> Vec<String> {
    let mut out = vec![format!("-c {}", quote(FALLBACK_DOC))];
    if !instructions.trim().is_empty() {
        out.push(format!(
            "-c {}",
            quote(&format!(
                "developer_instructions={}",
                toml_string(instructions)
            ))
        ));
    }
    out
}

/// Pure. A TOML basic string.
pub fn toml_string(s: &str) -> String {
    let mut out = String::with_capacity(s.len() + 2);
    out.push('"');
    for c in s.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\t' => out.push_str("\\t"),
            '\r' => out.push_str("\\r"),
            c if c.is_control() => out.push_str(&format!("\\u{:04X}", c as u32)),
            c => out.push(c),
        }
    }
    out.push('"');
    out
}

fn quote(s: &str) -> String {
    format!("'{}'", s.replace('\'', "'\\''"))
}

/// Blocking. Links each user skill into `<home>/.agents/skills`, and removes
/// links there that lead into the Library but to no user skill. Any other
/// entry is left alone. Returns the names it could not link because the
/// name is taken.
pub fn link_user_skills(lib: &Library, home: &Path) -> Result<Vec<String>, LibraryError> {
    let dir = home.join(AGENT_SKILLS);
    let io = |path: &Path| {
        let path = path.to_owned();
        move |source| LibraryError::Read { path, source }
    };
    let skills = lib.skills(None)?;
    if skills.is_empty() && !dir.exists() {
        return Ok(Vec::new());
    }
    std::fs::create_dir_all(&dir).map_err(io(&dir))?;
    let wanted: Vec<(String, PathBuf)> = skills
        .iter()
        .filter_map(|s| Some((s.dir.file_name()?.to_str()?.to_owned(), s.dir.clone())))
        .collect();
    if let Ok(read) = std::fs::read_dir(&dir) {
        for entry in read.filter_map(Result::ok) {
            let path = entry.path();
            let Ok(target) = std::fs::read_link(&path) else {
                continue;
            };
            let ours = target.starts_with(lib.root());
            let name = entry.file_name().to_string_lossy().into_owned();
            let still = wanted.iter().any(|(n, t)| *n == name && *t == target);
            if ours && !still {
                std::fs::remove_file(&path).map_err(io(&path))?;
            }
        }
    }
    let mut taken = Vec::new();
    for (name, target) in wanted {
        let link = dir.join(&name);
        match std::fs::read_link(&link) {
            Ok(t) if t == target => continue,
            Ok(_) | Err(_) if link.symlink_metadata().is_ok() => {
                taken.push(name);
                continue;
            }
            _ => {}
        }
        std::os::unix::fs::symlink(&target, &link).map_err(io(&link))?;
    }
    Ok(taken)
}
