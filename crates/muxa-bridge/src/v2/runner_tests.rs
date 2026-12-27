use std::path::{Path, PathBuf};

use muxa_backend::fake::FakeBackend;
use muxa_backend::{Exit, SessionBackend};
use serde_json::json;

use super::*;

struct Host {
    base: PathBuf,
    runner: Runner,
}

impl Host {
    fn new(name: &str) -> Host {
        Host::with(name, "")
    }

    /// `extra` is added to the workspace's `.muxa/routines.toml`.
    fn with(name: &str, extra: &str) -> Host {
        Host::with_workspace(name, extra, "")
    }

    /// `workspace` is added to the workspace's table in `workspaces.toml`.
    fn with_workspace(name: &str, extra: &str, workspace: &str) -> Host {
        let base = std::env::temp_dir().join(format!("muxa-runner-{}-{name}", std::process::id()));
        let _ = std::fs::remove_dir_all(&base);
        std::fs::create_dir_all(base.join("root/.muxa")).unwrap();
        std::fs::create_dir_all(base.join("state")).unwrap();
        let base = base.canonicalize().unwrap();
        std::fs::write(base.join("root/.muxa/brief.md"), "Read the sources.\n").unwrap();
        std::fs::write(
            base.join("root/.muxa/routines.toml"),
            format!(
                "[[routine]]\nname = \"Brief\"\ninstructions = \"brief.md\"\nenabled = true\n{extra}"
            ),
        )
        .unwrap();
        std::fs::write(
            base.join("workspaces.toml"),
            format!(
                "[[workspace]]\nname = \"w\"\nroot = \"{}\"\n[workspace.routines]\nenabled = true\n{workspace}\
                 [[worker]]\nname = \"Cx\"\nagent = \"codex\"\n",
                base.join("root").display()
            ),
        )
        .unwrap();
        let config = Arc::new(crate::config::Config {
            state_dir: Some(base.join("state")),
            workspaces: Some(base.join("workspaces.toml")),
            home: None,
        });
        Host {
            runner: Runner::new(config, "claude".into()),
            base,
        }
    }

    fn state(&self) -> RoutineState {
        self.state_of("Brief")
    }

    fn state_of(&self, name: &str) -> RoutineState {
        RoutineStore::open(&self.base.join("state"))
            .unwrap()
            .get("w", name)
            .unwrap()
    }

    async fn started(&self, backend: &FakeBackend) -> TerminalInfo {
        self.runner
            .start(backend, "w", "Brief", When::Now(now()))
            .await
            .unwrap();
        backend.list().await.unwrap().into_iter().next().unwrap()
    }
}

impl Drop for Host {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.base);
    }
}

fn write_output(t: &TerminalInfo, output: serde_json::Value) {
    let dir = PathBuf::from(&t.labels["muxa.dir"]).join(".muxa/routine");
    std::fs::create_dir_all(&dir).unwrap();
    std::fs::write(dir.join("output.json"), output.to_string()).unwrap();
}

fn good() -> serde_json::Value {
    json!({"version": 1, "items": [{"kind": "briefing", "key": "k1", "title": "News", "body": "b"}]})
}

#[tokio::test]
async fn a_run_starts_its_agent_in_its_folder_with_the_prompt() {
    let h = Host::new("start");
    let backend = FakeBackend::new();
    let t = h.started(&backend).await;
    let launch = &backend.launches()[0];
    assert_eq!(launch.argv[..2], ["/bin/sh", "-c"]);
    let dir = launch.cwd.clone().unwrap();
    // A workspace without [[workspace.mcp]]: the agent keeps its own login's servers.
    assert_eq!(launch.argv[2], "claude -- 'Read .muxa/TASK.md and start.'");
    assert!(!dir.join(".muxa/mcp.json").exists());
    assert!(
        dir.starts_with(h.base.join("root/routines")),
        "{}",
        dir.display()
    );
    let brief = std::fs::read_to_string(dir.join(".muxa/TASK.md")).unwrap();
    assert!(brief.starts_with("# Brief now-"), "{brief}");
    assert!(brief.contains("Read the sources."));
    assert_eq!(t.labels["muxa.kind"], "routine");
    let open = h.state().running.unwrap();
    assert_eq!(open.task.as_deref(), Some(t.labels["muxa.run"].as_str()));
    // One open run per Routine.
    assert!(matches!(
        h.runner
            .start(&backend, "w", "Brief", When::Now(now()))
            .await,
        Err(StartError::Busy(_))
    ));
}

#[tokio::test]
async fn a_good_output_publishes_and_ends_the_agent() {
    let h = Host::new("publish");
    let backend = FakeBackend::new();
    let t = h.started(&backend).await;
    write_output(&t, good());
    h.runner.turn_ended(&backend, &t).await;
    let state = h.state();
    assert!(state.running.is_none());
    assert_eq!(state.last_success.unwrap().published, 1);
    assert_eq!(state.entries[0].entry.title, "News");
    assert!(!backend.get(&t.id).await.unwrap().live, "the agent ended");
}

#[tokio::test]
async fn a_bad_output_types_the_fix_prompt_then_gives_up() {
    let h = Host::new("retry");
    let backend = FakeBackend::new();
    let t = h.started(&backend).await;
    write_output(&t, json!({"version": 1, "items": [{"kind": "nope"}]}));
    h.runner.turn_ended(&backend, &t).await;
    // The prompt is long: its Return goes alone, or Claude Code reads it as pasted.
    assert_eq!(
        backend.inputs(&t.id),
        vec![fail_prompt(1).into_bytes(), b"\r".to_vec()]
    );
    assert!(h.state().running.is_some(), "still open");
    for _ in 1..MAX_ATTEMPTS {
        h.runner.turn_ended(&backend, &t).await;
    }
    let state = h.state();
    assert!(state.running.is_none());
    assert_eq!(
        state.last_failure.unwrap().reason,
        format!("The output check failed {MAX_ATTEMPTS} times.")
    );
    assert!(!backend.get(&t.id).await.unwrap().live);
}

#[tokio::test]
async fn an_agent_that_ends_or_is_gone_fails_the_run() {
    let h = Host::new("ended");
    let backend = FakeBackend::new();
    let t = h.started(&backend).await;
    backend
        .end(
            &t.id,
            Exit {
                reason: "exited".into(),
                code: Some(0),
                signal: None,
            },
        )
        .unwrap();
    h.runner.agent_ended(&t).await;
    assert_eq!(
        h.state().last_failure.unwrap().reason,
        "The agent ended without a publish."
    );

    // A run whose agent is not live any more fails at the next tick.
    let t = h.started(&backend).await;
    let _ = t;
    let other = FakeBackend::new();
    h.runner.tick(&other).await;
    assert_eq!(
        h.state().last_failure.unwrap().reason,
        "The run's agent is gone."
    );
}

#[tokio::test]
async fn the_tick_starts_a_scheduled_run_once() {
    let h = Host::with(
        "tick",
        "[[routine]]\nname = \"Daily\"\ninstructions = \"brief.md\"\n\
         at = \"00:00\"\ntimezone = \"UTC\"\nenabled = true\n",
    );
    let backend = FakeBackend::new();
    // The first look records the latest past occurrence without running it.
    h.runner.tick(&backend).await;
    assert!(backend.launches().is_empty());
    let before = jiff::Zoned::now()
        .with_time_zone(jiff::tz::TimeZone::UTC)
        .date()
        .checked_sub(jiff::Span::new().days(2))
        .unwrap();
    RoutineStore::open(&h.base.join("state"))
        .unwrap()
        .update::<_, StateError>("w", "Daily", |s| {
            s.last_occurrence = Some(before.to_string());
            Ok(())
        })
        .unwrap();
    h.runner.tick(&backend).await;
    h.runner.tick(&backend).await;
    let launches = backend.launches();
    assert_eq!(launches.len(), 1, "one run for the missed days");
    let t = backend.list().await.unwrap().into_iter().next().unwrap();
    assert!(t.labels[OCCURRENCE].ends_with("T00:00"), "{:?}", t.labels);
    assert_eq!(t.labels[ROUTINE], "Daily");
    assert!(!t.labels.contains_key(BOT), "a Routine with no Bot");
    assert!(h.state_of("Daily").running.is_some());
}

#[tokio::test]
async fn a_codex_routine_runs_in_a_sandbox_that_writes_its_folder() {
    let h = Host::with(
        "codex",
        "[[routine]]\nname = \"Codex\"\ninstructions = \"brief.md\"\n\
         worker = \"Cx\"\nenabled = true\n",
    );
    let backend = FakeBackend::new();
    h.runner
        .start(&backend, "w", "Codex", When::Now(now()))
        .await
        .unwrap();
    let launches = backend.launches();
    assert_eq!(launches.len(), 1);
    let line = launches[0].argv.join(" ");
    assert!(line.contains("codex"), "{line}");
    assert!(
        line.contains("--sandbox workspace-write --ask-for-approval on-request"),
        "{line}"
    );
}

#[tokio::test]
async fn a_publish_removes_the_previous_published_runs_folder() {
    let h = Host::new("prune");
    let backend = FakeBackend::new();
    let first = h.started(&backend).await;
    write_output(&first, good());
    h.runner.turn_ended(&backend, &first).await;
    backend.remove(&first.id).await.unwrap();
    let second = h.started(&backend).await;
    write_output(&second, good());
    h.runner.turn_ended(&backend, &second).await;
    assert_eq!(h.state().last_success.unwrap().task, second.labels[RUN]);
    assert!(!Path::new(&first.labels["muxa.dir"]).exists());
    assert!(Path::new(&second.labels["muxa.dir"]).exists());
}

#[test]
fn a_worker_gets_the_prompt_as_its_last_argument() {
    let native = LaunchCommand::Native {
        program: "claude",
        args: vec!["--agent".into(), "reviewer".into()],
    };
    // `--` ends Claude Code's options, so a list flag cannot take the prompt.
    assert_eq!(
        argv(&native, "go"),
        ["claude", "--agent", "reviewer", "--", "go"]
    );
    assert_eq!(
        argv(&LaunchCommand::Shell("c".into()), "it's"),
        ["/bin/sh", "-c", "c 'it'\\''s'"]
    );
}

#[tokio::test]
async fn a_run_gets_every_mcp_server_of_its_workspace_whatever_it_names() {
    let h = Host::with_workspace(
        "mcp",
        "mcp = [\"docs\"]\n",
        "[[workspace.mcp]]\nname = \"docs\"\ncommand = \"docs-mcp\"\n\
         [[workspace.mcp]]\nname = \"web\"\nurl = \"https://web.example/mcp\"\n",
    );
    let backend = FakeBackend::new();
    h.started(&backend).await;
    let launch = &backend.launches()[0];
    let dir = launch.cwd.clone().unwrap();
    assert!(
        launch.argv[2].contains("--strict-mcp-config -- 'Read .muxa/TASK.md and start.'"),
        "{}",
        launch.argv[2]
    );
    let config = std::fs::read_to_string(dir.join(".muxa/mcp.json")).unwrap();
    assert_eq!(
        serde_json::from_str::<serde_json::Value>(&config).unwrap(),
        json!({"mcpServers": {
            "docs": {"type": "stdio", "command": "docs-mcp", "args": [], "env": {}},
            "web": {"type": "http", "url": "https://web.example/mcp"},
        }})
    );
    let usage = crate::usage::read(&h.base.join("state")).unwrap().of("w");
    assert_eq!(
        usage.mcp.keys().collect::<Vec<_>>(),
        ["docs", "web"],
        "the run's start is noted for the servers it got"
    );
}

#[tokio::test]
async fn a_bot_run_carries_its_soul_and_memory_and_may_not_edit_muxa() {
    let h = Host::with(
        "bot",
        "bot = \"pr-watch\"\n[[bot]]\nname = \"pr-watch\"\nenabled = true\n",
    );
    let folder = h.base.join("root/.muxa/bots/pr-watch");
    std::fs::create_dir_all(&folder).unwrap();
    std::fs::write(folder.join("soul.md"), "I watch the PRs.\n").unwrap();
    std::fs::write(folder.join("memory.md"), "PR 12 was seen.\n").unwrap();
    let backend = FakeBackend::new();
    h.started(&backend).await;
    let launch = &backend.launches()[0];
    let dir = launch.cwd.clone().unwrap();
    let brief = std::fs::read_to_string(dir.join(".muxa/TASK.md")).unwrap();
    assert!(brief.contains("I watch the PRs.") && brief.contains("PR 12 was seen."));
    assert!(launch.argv[2].contains("--settings"), "{:?}", launch.argv);
    let settings = std::fs::read_to_string(dir.join(".muxa/claude-settings.json")).unwrap();
    let muxa = h.base.join("root/.muxa");
    assert!(
        settings.contains(&format!("Edit(/{}/**)", muxa.display())),
        "{settings}"
    );
}

#[tokio::test]
async fn a_routine_of_a_turned_off_bot_does_not_start() {
    let h = Host::with(
        "bot-off",
        "bot = \"b\"\n[[bot]]\nname = \"b\"\nenabled = false\n",
    );
    let backend = FakeBackend::new();
    let refused = h
        .runner
        .start(&backend, "w", "Brief", When::Now(now()))
        .await;
    assert!(matches!(refused, Err(StartError::Bad(_))), "{refused:?}");
    assert!(backend.launches().is_empty());
}

const TEAM: &str = "bot = \"lead\"\n\
    [[bot]]\nname = \"lead\"\nenabled = true\nmembers = [\"scout\"]\n\
    [[bot]]\nname = \"scout\"\ndescription = \"Reads the issues\"\nenabled = true\n";

#[tokio::test]
async fn a_lead_hands_off_and_runs_again_with_its_members_results() {
    let h = Host::with("team", TEAM);
    let backend = FakeBackend::new();
    let lead = h.started(&backend).await;
    assert_eq!(
        lead.labels["muxa.bot"], "lead",
        "a Bot's run carries its Bot"
    );
    let brief =
        std::fs::read_to_string(PathBuf::from(&lead.labels["muxa.dir"]).join(".muxa/TASK.md"))
            .unwrap();
    assert!(brief.contains("## Your team") && brief.contains("scout: Reads the issues"));
    write_output(
        &lead,
        json!({"version": 1, "items": [], "handoffs": [{"to": "scout", "brief": "Read issue 7."}]}),
    );
    h.runner.turn_ended(&backend, &lead).await;
    assert_eq!(h.state().last_success.unwrap().published, 0);

    let launches = backend.launches();
    assert_eq!(launches.len(), 2, "the member started");
    let member = &launches[1];
    assert_eq!(member.labels["muxa.kind"], "handoff");
    assert_eq!(member.labels["muxa.bot"], "scout");
    assert_eq!(member.labels["muxa.lead"], "lead");
    let member_dir = member.cwd.clone().unwrap();
    assert!(member_dir.starts_with(&lead.labels["muxa.dir"]));
    let task = std::fs::read_to_string(member_dir.join(".muxa/TASK.md")).unwrap();
    assert!(task.contains("Read issue 7.") && task.contains("result.json"));

    std::fs::write(
        member_dir.join(".muxa/result.json"),
        r#"{"summary": "Issue 7 is a crash on start.", "memory": "Issue 7 seen."}"#,
    )
    .unwrap();
    let member_t = backend
        .list()
        .await
        .unwrap()
        .into_iter()
        .find(|t| t.labels.get("muxa.kind").map(String::as_str) == Some("handoff"))
        .unwrap();
    super::super::team::member_done(&h.runner, &backend, &member_t).await;
    assert!(
        !backend.get(&member_t.id).await.unwrap().live,
        "the member ended"
    );
    let memory = std::fs::read_to_string(h.base.join("root/.muxa/bots/scout/memory.md")).unwrap();
    assert_eq!(memory, "Issue 7 seen.");

    let launches = backend.launches();
    assert_eq!(launches.len(), 3, "the lead's next step started");
    let next = launches[2].cwd.clone().unwrap();
    let brief = std::fs::read_to_string(next.join(".muxa/TASK.md")).unwrap();
    assert!(brief.contains("This is step 2 of 3"), "{brief}");
    assert!(brief.contains("Issue 7 is a crash on start."));
    assert_eq!(
        std::fs::read_to_string(next.join(".muxa/team-step")).unwrap(),
        "2"
    );
}

#[tokio::test]
async fn only_a_lead_hands_off_and_never_in_its_last_step() {
    let h = Host::new("no-team");
    let backend = FakeBackend::new();
    let t = h.started(&backend).await;
    write_output(
        &t,
        json!({"version": 1, "handoffs": [{"to": "scout", "brief": "x"}]}),
    );
    h.runner.turn_ended(&backend, &t).await;
    assert!(h.state().last_success.is_none(), "refused: not a lead");

    let h = Host::with("last-step", TEAM);
    let backend = FakeBackend::new();
    h.runner
        .start_with(
            &backend,
            "w",
            "Brief",
            When::Now(now()),
            Some(RunExtra {
                step: 3,
                ..RunExtra::default()
            }),
        )
        .await
        .unwrap();
    let t = backend.list().await.unwrap().into_iter().next().unwrap();
    write_output(
        &t,
        json!({"version": 1, "handoffs": [{"to": "scout", "brief": "x"}]}),
    );
    h.runner.turn_ended(&backend, &t).await;
    assert!(h.state().last_success.is_none(), "refused: the last step");
    assert_eq!(backend.launches().len(), 1, "no member started");
}

#[tokio::test]
async fn a_run_for_a_review_may_read_the_tasks_places() {
    let h = Host::new("review");
    let backend = FakeBackend::new();
    let place = h.base.join("root/tasks/fix-1");
    let extra = RunExtra {
        text: "## The Task to review\n".into(),
        read_dirs: vec![place.clone()],
        step: 1,
    };
    h.runner
        .start_with(&backend, "w", "Brief", When::Now(now()), Some(extra))
        .await
        .unwrap();
    let dir = backend.launches()[0].cwd.clone().unwrap();
    let settings: serde_json::Value = serde_json::from_str(
        &std::fs::read_to_string(dir.join(".muxa/claude-settings.json")).unwrap(),
    )
    .unwrap();
    let path = place.to_string_lossy().into_owned();
    assert_eq!(settings["permissions"]["additionalDirectories"][0], path);
    assert_eq!(
        settings["permissions"]["deny"][0],
        format!("Edit(/{path}/**)")
    );
    let brief = std::fs::read_to_string(dir.join(".muxa/TASK.md")).unwrap();
    assert!(brief.contains("## The Task to review"));
}

#[tokio::test]
async fn a_bots_run_may_call_its_workspaces_mcp_servers() {
    let h = Host::with_workspace(
        "bot-mcp",
        "bot = \"b\"\n[[bot]]\nname = \"b\"\nenabled = true\n",
        "[[workspace.mcp]]\nname = \"docs\"\ncommand = \"docs-mcp\"\n",
    );
    let backend = FakeBackend::new();
    let t = h.started(&backend).await;
    let dir = PathBuf::from(&t.labels["muxa.dir"]);
    let settings = std::fs::read_to_string(dir.join(".muxa/claude-settings.json")).unwrap();
    let v: serde_json::Value = serde_json::from_str(&settings).unwrap();
    let allow = v["permissions"]["allow"].as_array().unwrap();
    assert!(
        allow.contains(&json!("mcp__docs")),
        "dontAsk refuses a server's tools unless a rule allows them: {allow:?}"
    );
}

/// ADR 0117: a Bot gets neither the server that is off nor a rule for it,
/// and with every server off it still runs strict.
#[tokio::test]
async fn a_bots_run_never_gets_a_server_that_is_off() {
    let h = Host::with_workspace(
        "bot-mcp-off",
        "bot = \"b\"\n[[bot]]\nname = \"b\"\nenabled = true\n",
        "[[workspace.mcp]]\nname = \"docs\"\ncommand = \"docs-mcp\"\nenabled = false\n",
    );
    let backend = FakeBackend::new();
    let t = h.started(&backend).await;
    let dir = PathBuf::from(&t.labels["muxa.dir"]);
    let settings = std::fs::read_to_string(dir.join(".muxa/claude-settings.json")).unwrap();
    let v: serde_json::Value = serde_json::from_str(&settings).unwrap();
    let allow = v["permissions"]["allow"].as_array().unwrap();
    assert!(!allow.contains(&json!("mcp__docs")), "{allow:?}");
    let config = std::fs::read_to_string(dir.join(".muxa/mcp.json")).unwrap();
    let config: serde_json::Value = serde_json::from_str(&config).unwrap();
    assert_eq!(config, json!({"mcpServers": {}}));
    assert!(!t.labels.contains_key("muxa.mcp"), "{:?}", t.labels);
    let brief = std::fs::read_to_string(dir.join(".muxa/TASK.md")).unwrap();
    assert!(
        brief.contains("No MCP servers load for you here"),
        "{brief}"
    );
}

#[tokio::test]
async fn a_bots_run_is_claude_code_with_its_workspaces_bot_rules() {
    let h = Host::with_workspace(
        "bot-rules",
        "bot = \"b\"\n[[bot]]\nname = \"b\"\nenabled = true\ncommands = [\"/x/collect.sh delivery:*\"]\n",
        "[workspace.agent]\ncommand = \"claude\"\n[workspace.bots]\nallow = [\"WebSearch\"]\ndeny = [\"Bash\"]\n",
    );
    let backend = FakeBackend::new();
    let t = h.started(&backend).await;
    let line = &backend.launches()[0].argv[2];
    assert!(
        line.starts_with("claude --permission-mode dontAsk --mcp-config "),
        "{line}"
    );
    assert!(
        line.contains("--strict-mcp-config"),
        "a Bot gets nothing beyond its Workspace's servers, even with none: {line}"
    );
    let dir = PathBuf::from(&t.labels["muxa.dir"]);
    let settings = std::fs::read_to_string(dir.join(".muxa/claude-settings.json")).unwrap();
    let v: serde_json::Value = serde_json::from_str(&settings).unwrap();
    let root = dir.parent().and_then(Path::parent).unwrap();
    assert_eq!(
        v["permissions"]["allow"],
        json!([
            format!("Edit(/{}/**)", dir.display()),
            format!("Read(/{}/**)", root.display()),
            "WebSearch",
            "Bash(/x/collect.sh delivery:*)"
        ]),
        "dontAsk refuses the rest: the run writes its output in its folder and reads its Workspace, \
         then the Workspace's rules and the Bot's own command"
    );
    assert!(
        line.contains("--permission-mode dontAsk"),
        "a run answers no prompt: {line}"
    );
    let deny = v["permissions"]["deny"].as_array().unwrap();
    assert!(deny.contains(&json!("Bash")), "{deny:?}");
    assert!(deny.len() > 1, "muxa's own deny rule stays: {deny:?}");
}

/// ADR 0103: a run takes its Workspace's first login, a Bot's run its own
/// list's, with the login's variable and a `muxa.subscription` label.
#[tokio::test]
async fn a_run_gets_its_login_and_a_bot_run_its_bots_login() {
    let h = Host::with(
        "login",
        "[[routine]]\nname = \"Watch\"\ninstructions = \"brief.md\"\nenabled = true\nbot = \"triage\"\n\
         [[bot]]\nname = \"triage\"\nenabled = true\nsubscriptions = [\"spare\"]\n",
    );
    let home = |n: &str| h.base.join(n).to_string_lossy().into_owned();
    std::fs::write(
        h.base.join("workspaces.toml"),
        format!(
            "[[subscription]]\nname = \"work\"\nagent = \"claude-code\"\nhome = \"{}\"\n\
             [[subscription]]\nname = \"spare\"\nagent = \"claude-code\"\nhome = \"{}\"\n\
             [[workspace]]\nname = \"w\"\nroot = \"{}\"\nsubscriptions = [\"work\", \"spare\"]\n\
             [workspace.routines]\nenabled = true\n",
            home(".claude-work"),
            home(".claude-spare"),
            h.base.join("root").display()
        ),
    )
    .unwrap();
    let backend = FakeBackend::new();
    let plain = h.started(&backend).await;
    assert_eq!(plain.labels[SUBSCRIPTION], "work");
    assert_eq!(
        backend.launches()[0].env.get("CLAUDE_CONFIG_DIR"),
        Some(&home(".claude-work"))
    );
    h.runner
        .start(&backend, "w", "Watch", When::Now(now()))
        .await
        .unwrap();
    let launches = backend.launches();
    let bot = launches
        .iter()
        .find(|l| l.labels.get(BOT).map(String::as_str) == Some("triage"))
        .unwrap();
    assert_eq!(bot.labels[SUBSCRIPTION], "spare");
    assert_eq!(
        bot.env.get("CLAUDE_CONFIG_DIR"),
        Some(&home(".claude-spare"))
    );
    // Each records its login's usage through its status line, beside the
    // Bot's permission rules.
    for (launch, name) in [(&launches[0], "work"), (bot, "spare")] {
        let dir = launch.cwd.clone().unwrap();
        let settings = std::fs::read_to_string(dir.join(".muxa/claude-settings.json")).unwrap();
        let value: serde_json::Value = serde_json::from_str(&settings).unwrap();
        let line = value["statusLine"]["command"].as_str().unwrap();
        assert!(
            line.contains(&format!("statusline --subscription '{name}'")),
            "{line}"
        );
        assert!(
            launch.argv.join(" ").contains("--settings"),
            "{:?}",
            launch.argv
        );
    }
    let bot_settings = bot.cwd.clone().unwrap().join(".muxa/claude-settings.json");
    assert!(
        std::fs::read_to_string(bot_settings)
            .unwrap()
            .contains("permissions")
    );
}

/// ADR 0103 §9: from 95% new runs take the next login; when every login is
/// full, a scheduled run waits unclaimed, and Run now still starts.
#[tokio::test]
async fn a_full_login_is_skipped_and_scheduled_runs_wait_when_all_are_full() {
    let h = Host::new("full");
    let home = |n: &str| h.base.join(n).to_string_lossy().into_owned();
    std::fs::write(
        h.base.join("workspaces.toml"),
        format!(
            "[[subscription]]\nname = \"work\"\nagent = \"claude-code\"\nhome = \"{}\"\n\
             [[subscription]]\nname = \"spare\"\nagent = \"claude-code\"\nhome = \"{}\"\n\
             [[workspace]]\nname = \"w\"\nroot = \"{}\"\nsubscriptions = [\"work\", \"spare\"]\n\
             [workspace.routines]\nenabled = true\n",
            home(".claude-work"),
            home(".claude-spare"),
            h.base.join("root").display()
        ),
    )
    .unwrap();
    let state = h.base.join("state");
    let at = now();
    let full = |name: &str, percent: f64| {
        let w = crate::limits::Window {
            minutes: 300,
            used_percent: percent,
            resets_at: at + 3600,
        };
        crate::limits::record(&state, name, &[w], at).unwrap();
    };
    full("work", 97.0);
    let backend = FakeBackend::new();
    let t = h.started(&backend).await;
    assert_eq!(t.labels[SUBSCRIPTION], "spare");
    end_terminal(&backend, &t.id).await;
    h.runner.agent_ended(&t).await;

    full("spare", 99.0);
    let slot = jiff::civil::date(2026, 11, 25).at(9, 0, 0, 0);
    let waited = h
        .runner
        .start(&backend, "w", "Brief", When::Scheduled(slot))
        .await;
    assert!(
        matches!(waited, Err(StartError::Waiting(u)) if u == at + 3600),
        "{waited:?}"
    );
    assert!(h.state().running.is_none(), "a waiting run is not claimed");
    let listed = crate::routines::list(&h.runner.config()).unwrap();
    let mut info = listed.routines[0].clone();
    info.next_due = Some(at - 60);
    let waits = waits(&h.runner.config(), &[info], &h.runner.fallback());
    assert_eq!(
        waits.get(&("w".to_owned(), "Brief".to_owned())),
        Some(&(at + 3600))
    );
    // The user's own Run now starts, on the first login.
    let started = h
        .runner
        .start(&backend, "w", "Brief", When::Now(now()))
        .await;
    assert!(started.is_ok(), "{started:?}");
    assert_eq!(
        backend.launches().last().unwrap().labels[SUBSCRIPTION],
        "work"
    );
}

/// A scheduled Bot uses the available agent and applies its permission policy.
#[tokio::test]
async fn a_scheduled_bot_run_falls_back_in_both_directions() {
    let h = Host::with(
        "fallback",
        "[[routine]]\nname = \"Watch\"\ninstructions = \"brief.md\"\nenabled = true\nbot = \"triage\"\n\
         [[bot]]\nname = \"triage\"\nenabled = true\nsubscriptions = [\"work\"]\n",
    );
    let home = |n: &str| h.base.join(n).to_string_lossy().into_owned();
    let settings = h.base.join("workspaces.toml");
    let config = format!(
        "[[subscription]]\nname = \"work\"\nagent = \"claude-code\"\nhome = \"{}\"\n\
             [[subscription]]\nname = \"chatgpt\"\nagent = \"codex\"\nhome = \"{}\"\n\
             [[workspace]]\nname = \"w\"\nroot = \"{}\"\nsubscriptions = [\"work\", \"chatgpt\"]\n\
             [workspace.agent]\nfallback = \"codex\"\n\
             [workspace.routines]\nenabled = true\n",
        home(".claude-work"),
        home(".codex"),
        h.base.join("root").display()
    );
    std::fs::write(&settings, &config).unwrap();
    let at = now();
    let w = crate::limits::Window {
        minutes: 300,
        used_percent: 97.0,
        resets_at: at + 3600,
    };
    crate::limits::record(&h.base.join("state"), "work", std::slice::from_ref(&w), at).unwrap();
    let backend = FakeBackend::new();
    let slot = jiff::civil::date(2026, 11, 25).at(9, 0, 0, 0);
    h.runner
        .start(&backend, "w", "Watch", When::Scheduled(slot))
        .await
        .unwrap();
    let launch = backend.launches().pop().unwrap();
    assert_eq!(launch.labels[AGENT], "codex");
    assert_eq!(launch.labels[FALLBACK], (at + 3600).to_string());
    assert_eq!(launch.labels[SUBSCRIPTION], "chatgpt");
    assert_eq!(launch.env.get("CODEX_HOME"), Some(&home(".codex")));
    let line = &launch.argv[2];
    assert!(line.starts_with("codex "), "{line}");
    assert!(
        line.contains("--sandbox workspace-write --ask-for-approval never"),
        "{line}"
    );
    assert!(line.contains("exclude_tmpdir_env_var=true"), "{line}");
    assert!(line.contains(" -c tui.disable_paste_burst=true"), "{line}");
    assert!(!line.contains("dontAsk"), "{line}");
    let terminal = backend.list().await.unwrap().pop().unwrap();
    write_output(&terminal, good());
    h.runner.turn_ended(&backend, &terminal).await;

    std::fs::write(
        settings,
        config.replace(
            "fallback = \"codex\"",
            "command = \"codex\"\nfallback = \"claude-code\"",
        ),
    )
    .unwrap();
    let routines = h.base.join("root/.muxa/routines.toml");
    let pinned = std::fs::read_to_string(&routines).unwrap();
    std::fs::write(&routines, pinned.replace("[\"work\"]", "[\"chatgpt\"]")).unwrap();
    let state = h.base.join("state");
    let available = crate::limits::Window {
        used_percent: 40.0,
        ..w
    };
    crate::limits::record(&state, "work", &[available], at).unwrap();
    crate::limits::record(&state, "chatgpt", &[w], at).unwrap();
    let next_slot = jiff::civil::date(2026, 11, 26).at(9, 0, 0, 0);
    h.runner
        .start(&backend, "w", "Watch", When::Scheduled(next_slot))
        .await
        .unwrap();
    let launch = backend.launches().pop().unwrap();
    assert_eq!(launch.labels[AGENT], "claude-code");
    assert_eq!(launch.labels[FALLBACK], (at + 3600).to_string());
    assert_eq!(launch.labels[SUBSCRIPTION], "work");
    assert_eq!(
        launch.env.get("CLAUDE_CONFIG_DIR"),
        Some(&home(".claude-work"))
    );
    let line = &launch.argv[2];
    assert!(
        line.starts_with("claude --permission-mode dontAsk "),
        "{line}"
    );
}
