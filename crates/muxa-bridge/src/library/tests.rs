use std::path::{Path, PathBuf};

use super::*;
use super::{deliver, view};

pub(crate) fn temp(name: &str) -> PathBuf {
    let dir = std::env::temp_dir().join(format!("muxa-library-{}-{name}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    dir.canonicalize().unwrap()
}

pub(crate) fn write(path: &Path, text: &str) {
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    std::fs::write(path, text).unwrap();
}

pub(crate) fn skill(dir: &Path, name: &str, description: &str) {
    write(
        &dir.join(name).join(SKILL_FILE),
        &format!("---\nname: {name}\ndescription: {description}\n---\nBody.\n"),
    );
}

fn part(key: &str) -> Part {
    Part {
        key: key.into(),
        memory: true,
        project: None,
    }
}

#[test]
fn the_view_joins_instructions_and_a_workspace_skill_beats_a_user_one() {
    let base = temp("view");
    let lib_dir = base.join("lib");
    write(&lib_dir.join(INSTRUCTIONS), "User says hi.\n");
    write(
        &lib_dir.join("workspaces/app/INSTRUCTIONS.md"),
        "App says hi.\n",
    );
    write(&lib_dir.join("rules/style.md"), "user style\n");
    write(
        &lib_dir.join("workspaces/app/rules/style.md"),
        "app style\n",
    );
    write(&lib_dir.join("rules/only-user.md"), "u\n");
    skill(&lib_dir.join(SKILLS), "qa", "user qa");
    skill(&lib_dir.join(SKILLS), "notes", "user notes");
    skill(&lib_dir.join("workspaces/app/skills"), "qa", "app qa");
    let lib = Library::at(&lib_dir);
    let state = base.join("state");
    let v = view::build(&lib, Some(&part("app")), &state).unwrap();
    assert_eq!(v.dir, state.join("library-view/app"));
    let claude_md = std::fs::read_to_string(v.dir.join("CLAUDE.md")).unwrap();
    assert_eq!(claude_md, "User says hi.\n\nApp says hi.\n");
    let qa = std::fs::read_link(v.dir.join(".claude/skills/qa")).unwrap();
    assert!(qa.starts_with(lib.root().join("workspaces/app")), "{qa:?}");
    assert!(v.dir.join(".claude/skills/notes/SKILL.md").is_file());
    let style = std::fs::read_to_string(v.dir.join(".claude/rules/style.md")).unwrap();
    assert_eq!(style, "app style\n");
    assert!(v.dir.join(".claude/rules/only-user.md").is_file());
    assert_eq!(
        v.memory.as_deref(),
        Some(lib.root().join("workspaces/app/memory").as_path())
    );
    assert!(lib.root().join("workspaces/app/memory").is_dir());

    // A rebuild replaces the view; a removed skill is gone.
    std::fs::remove_dir_all(lib_dir.join("skills/notes")).unwrap();
    let again = view::build(&lib, Some(&part("app")), &state).unwrap();
    assert!(!again.dir.join(".claude/skills/notes").exists());
    let left: Vec<_> = std::fs::read_dir(state.join("library-view"))
        .unwrap()
        .map(|e| e.unwrap().file_name().into_string().unwrap())
        .collect();
    assert_eq!(left, ["app"]);

    // The assistant: the user's part only, no memory.
    let user = view::build(&lib, None, &state).unwrap();
    assert_eq!(
        std::fs::read_to_string(user.dir.join("CLAUDE.md")).unwrap(),
        "User says hi.\n"
    );
    assert_eq!(user.memory, None);
}

#[test]
fn files_that_lead_out_of_the_library_or_are_too_large_are_refused() {
    let base = temp("bounds");
    let lib_dir = base.join("lib");
    std::fs::create_dir_all(&lib_dir).unwrap();
    write(&base.join("secret.md"), "outside\n");
    std::os::unix::fs::symlink(base.join("secret.md"), lib_dir.join(INSTRUCTIONS)).unwrap();
    let lib = Library::at(&lib_dir);
    assert!(lib.instructions(None).is_err());
    std::fs::remove_file(lib_dir.join(INSTRUCTIONS)).unwrap();
    write(
        &lib_dir.join(INSTRUCTIONS),
        &"x".repeat(MAX_INSTRUCTIONS + 1),
    );
    assert!(lib.instructions(None).is_err());
    std::fs::remove_file(lib_dir.join(INSTRUCTIONS)).unwrap();
    assert_eq!(lib.instructions(None).unwrap(), "");
}

#[test]
fn the_memory_head_is_200_lines_or_25_kb() {
    let lines: String = (0..300).map(|i| format!("line {i}\n")).collect();
    assert_eq!(head(&lines).lines().count(), MEMORY_HEAD_LINES);
    let long: String = (0..100).map(|_| format!("{}\n", "y".repeat(999))).collect();
    let cut = head(&long);
    assert!(cut.len() <= MEMORY_HEAD_BYTES);
    assert_eq!(cut.lines().count(), 25);
}

#[test]
fn codex_gets_instructions_memory_and_a_skill_index() {
    let base = temp("codex");
    let lib_dir = base.join("lib");
    write(&lib_dir.join(INSTRUCTIONS), "Be brief.\n");
    write(
        &lib_dir.join("workspaces/app/memory/MEMORY.md"),
        "- builds need make\n",
    );
    skill(&lib_dir.join("workspaces/app/skills"), "deploy", "ship it");
    skill(&lib_dir.join(SKILLS), "qa", "check ACs");
    let work = base.join("work");
    skill(&work.join(".claude/skills"), "repo-skill", "from the repo");
    let lib = Library::at(&lib_dir);
    let p = part("app");
    let memory = lib.memory_dir(&p).unwrap();
    let text = codex::instructions(
        Some(&lib),
        Some(&p),
        Some(&memory),
        &work,
        Some("You are a Bot."),
    )
    .unwrap();
    assert!(text.starts_with("Be brief.\n"), "{text}");
    assert!(text.contains("- builds need make"), "{text}");
    assert!(text.contains(&memory.display().to_string()), "{text}");
    assert!(text.contains("- deploy: ship it (read "), "{text}");
    assert!(text.contains("- repo-skill: from the repo"), "{text}");
    assert!(
        !text.contains("- qa:"),
        "user skills are linked, not indexed: {text}"
    );
    assert!(text.trim_end().ends_with("You are a Bot."), "{text}");

    let flags = codex::shell_flags("say \"hi\"\nit's");
    assert_eq!(
        flags[0],
        "-c 'project_doc_fallback_filenames=[\"CLAUDE.md\"]'"
    );
    assert_eq!(
        flags[1],
        "-c 'developer_instructions=\"say \\\"hi\\\"\\nit'\\''s\"'"
    );

    let home = base.join("home");
    write(&home.join(".agents/skills/mine/SKILL.md"), "mine");
    std::os::unix::fs::symlink(
        lib.root().join("skills/gone"),
        home.join(".agents/skills/gone"),
    )
    .unwrap();
    let taken = codex::link_user_skills(&lib, &home).unwrap();
    assert!(taken.is_empty());
    let qa = std::fs::read_link(home.join(".agents/skills/qa")).unwrap();
    assert_eq!(qa, lib.root().join("skills/qa"));
    assert!(
        home.join(".agents/skills/mine/SKILL.md").is_file(),
        "another entry stays"
    );
    assert!(
        home.join(".agents/skills/gone").symlink_metadata().is_err(),
        "a stale Library link goes"
    );
}

#[test]
fn front_matter_reads_name_and_description() {
    let text = "---\nname: qa\ndescription: \"Check it\"\n---\nname: not this\n";
    assert_eq!(front_matter(text, "name").as_deref(), Some("qa"));
    assert_eq!(
        front_matter(text, "description").as_deref(),
        Some("Check it")
    );
    assert_eq!(front_matter("no front matter", "name"), None);
}

fn delivery(base: &Path, lib_dir: &Path, memory: bool) -> deliver::Delivery {
    let lib = Library::at(lib_dir);
    let p = Part {
        key: "app".into(),
        memory,
        project: None,
    };
    let view = view::build(&lib, Some(&p), &base.join("state")).unwrap();
    deliver::Delivery {
        library: lib,
        part: Some(p),
        view,
        home: Some(base.join("home")),
    }
}

#[test]
fn claude_gets_the_view_and_the_memory_folder_in_muxa_settings() {
    use crate::records::workers::LaunchCommand;
    let base = temp("deliver-claude");
    let lib_dir = base.join("lib");
    write(&lib_dir.join(INSTRUCTIONS), "Hi.\n");
    let d = delivery(&base, &lib_dir, true);
    let work = base.join("work");
    std::fs::create_dir_all(&work).unwrap();
    let line = deliver::line("claude".into(), &work, Some(&d), None).unwrap();
    let settings = work.join(".muxa/claude-settings.json");
    assert_eq!(
        line,
        format!(
            "claude --settings '{}' --add-dir '{}'",
            settings.display(),
            d.view.dir.display()
        )
    );
    let value: serde_json::Value =
        serde_json::from_str(&std::fs::read_to_string(&settings).unwrap()).unwrap();
    assert_eq!(
        value["autoMemoryDirectory"],
        d.view.memory.as_ref().unwrap().to_string_lossy().as_ref()
    );
    assert_eq!(
        d.env(&LaunchCommand::Shell(line.clone())),
        [(deliver::CLAUDE_MD_ENV.to_owned(), "1".to_owned())]
    );
    // Again, as on a restart: the settings it passes are merged, not added twice.
    let again = deliver::line(line.clone(), &work, Some(&d), None).unwrap();
    assert_eq!(again.matches("--settings").count(), 1, "{again}");

    // Memory off: Claude keeps each login's own memory.
    let off = delivery(&base, &lib_dir, false);
    let work2 = base.join("work2");
    std::fs::create_dir_all(&work2).unwrap();
    let line = deliver::line("claude".into(), &work2, Some(&off), None).unwrap();
    assert!(!line.contains("--settings"), "{line}");
    assert!(line.contains("--add-dir"), "{line}");
}

#[test]
fn codex_gets_its_options_and_the_user_skills_and_other_agents_nothing() {
    let base = temp("deliver-codex");
    let lib_dir = base.join("lib");
    write(&lib_dir.join(INSTRUCTIONS), "Hi.\n");
    skill(&lib_dir.join(SKILLS), "qa", "check");
    let d = delivery(&base, &lib_dir, true);
    let work = base.join("work");
    std::fs::create_dir_all(&work).unwrap();
    let line = deliver::line("codex".into(), &work, Some(&d), None).unwrap();
    assert!(
        line.starts_with("codex -c 'project_doc_fallback_filenames="),
        "{line}"
    );
    assert!(
        line.contains("-c 'developer_instructions=\"Hi.\\n"),
        "{line}"
    );
    assert!(
        base.join("home/.agents/skills/qa")
            .symlink_metadata()
            .is_ok()
    );
    let none = deliver::line("my-agent".into(), &work, Some(&d), None).unwrap();
    assert_eq!(none, "my-agent");
    // Without a Library, Codex still reads the repo's CLAUDE.md.
    let bare = deliver::line("codex".into(), &work, None, None).unwrap();
    assert_eq!(
        bare,
        "codex -c 'project_doc_fallback_filenames=[\"CLAUDE.md\"]'"
    );
}

#[test]
fn a_project_has_its_own_memory_and_reads_the_workspaces() {
    let base = temp("project");
    let lib_dir = base.join("lib");
    write(
        &lib_dir.join("workspaces/app/memory/MEMORY.md"),
        "- SHARED\n",
    );
    write(
        &lib_dir.join("workspaces/app/projects/Tax/memory/MEMORY.md"),
        "- TAX ONLY\n",
    );
    let lib = Library::at(&lib_dir);
    let of = |name: &str| Part {
        project: Some(Project {
            name: name.into(),
            description: Some("What it is".into()),
            repos: Vec::new(),
        }),
        ..part("app")
    };
    let state = base.join("state");
    let shop = view::build(&lib, Some(&of("Shop")), &state).unwrap();
    let tax = view::build(&lib, Some(&of("Tax")), &state).unwrap();
    let plain = view::build(&lib, Some(&part("app")), &state).unwrap();
    assert_eq!(
        shop.memory.unwrap(),
        lib.root().join("workspaces/app/projects/Shop/memory")
    );
    let text = |dir: &Path| std::fs::read_to_string(dir.join("CLAUDE.md")).unwrap();
    // Agents of two Projects at once read two views.
    assert_ne!(shop.dir, tax.dir);
    let read = text(&shop.dir);
    assert!(read.contains("## Project: Shop\n\nWhat it is\n"), "{read}");
    assert!(read.contains("- SHARED") && !read.contains("TAX ONLY"));
    assert!(!text(&plain.dir).contains("Project"));

    let codex = |name: &str| {
        let part = of(name);
        let memory = lib.memory_path(&part);
        codex::instructions(Some(&lib), Some(&part), Some(&memory), &base, None).unwrap()
    };
    let (shop, tax) = (codex("Shop"), codex("Tax"));
    assert!(tax.contains("- TAX ONLY") && tax.contains("- SHARED"));
    assert!(!shop.contains("TAX ONLY"), "{shop}");
    std::fs::remove_dir_all(base).unwrap();
}
