use std::io::Write;
use std::time::Duration;

use super::rollouts::Rollouts;
use super::*;

const SAMPLE: &str = concat!(
    env!("CARGO_MANIFEST_DIR"),
    "/tests/data/codex/rollout.jsonl"
);

fn sample() -> String {
    std::fs::read_to_string(SAMPLE).unwrap()
}

fn normalize(text: &str) -> Conversation {
    let mut conv = Conversation::default();
    for line in text.lines() {
        conv.apply(line.as_bytes());
    }
    conv
}

/// The folder Codex works in.
const FOLDER: &str = "/work/app";

/// pid 200 is Codex, started a minute ago.
fn procs() -> Processes {
    Processes::parse(
        "1 0 10:00 /sbin/launchd\n100 1 05:00 -zsh\n200 100 01:00 /opt/homebrew/bin/codex\n",
    )
}

/// The host as these tests see it: pid 200 works in `cwd`.
fn cwds_in(cwd: &'static str) -> Cwds {
    Arc::new(move |pids: &[u32]| {
        Ok(pids
            .iter()
            .filter(|p| **p == 200)
            .map(|p| (*p, PathBuf::from(cwd)))
            .collect())
    })
}

fn adapter(dirs: Vec<PathBuf>, cwd: &'static str) -> CodexAdapter {
    CodexAdapter {
        rollouts: Arc::new(Rollouts::new(dirs)),
        list: || Ok(procs()),
        cwds: cwds_in(cwd),
    }
}

fn started() -> SystemTime {
    started_in(Path::new(FOLDER), &procs(), cwds_in(FOLDER).as_ref())
        .unwrap()
        .unwrap()
}

fn find_rollout(
    dirs: &[PathBuf],
    cwd: &Path,
    started: SystemTime,
) -> Result<Option<PathBuf>, Error> {
    Rollouts::new(dirs.to_vec()).find(cwd, started)
}

/// A Codex data directory with its rollouts.
struct Fixture {
    dir: PathBuf,
}

impl Fixture {
    fn new(name: &str) -> Self {
        let dir = std::env::temp_dir().join(format!("muxa-codex-{}-{name}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        Self { dir }
    }

    /// The sample with its cwd set to `cwd`, at `sessions/2026/12/30/<name>`.
    fn rollout(&self, name: &str, cwd: &str) -> PathBuf {
        self.rollout_at("2026/12/30", name, cwd)
    }

    /// The same at `sessions/<day>/<name>`, `day` as "YYYY/MM/DD".
    fn rollout_at(&self, day: &str, name: &str, cwd: &str) -> PathBuf {
        let day = self.dir.join("sessions").join(day);
        std::fs::create_dir_all(&day).unwrap();
        let mut lines: Vec<String> = sample().lines().map(str::to_owned).collect();
        let mut meta: Value = serde_json::from_str(&lines[0]).unwrap();
        meta["payload"]["cwd"] = cwd.into();
        lines[0] = meta.to_string();
        let path = day.join(name);
        std::fs::write(&path, lines.join("\n") + "\n").unwrap();
        path
    }

    fn source(&self, list: impl Fn() -> Result<Processes, Error> + Send + 'static) -> CodexSource {
        let started = started();
        let path =
            find_rollout(std::slice::from_ref(&self.dir), Path::new(FOLDER), started).unwrap();
        CodexSource::new(
            Arc::new(Rollouts::new(vec![self.dir.clone()])),
            PathBuf::from(FOLDER),
            started,
            path,
            Box::new(list),
            cwds_in(FOLDER),
        )
    }
}

impl Drop for Fixture {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.dir);
    }
}

#[test]
fn normalizes_the_sample_rollout() {
    let conv = normalize(&sample());
    let summary: Vec<(&str, ChatKind, &str)> = conv
        .log
        .all()
        .iter()
        .map(|e| (e.id.as_str(), e.kind, e.text.as_str()))
        .collect();
    assert_eq!(
        summary,
        [
            (
                "m:msg_user_2",
                ChatKind::User,
                "Why does the parser test fail?"
            ),
            ("m:msg_asst_1", ChatKind::Assistant, "I will run the test."),
            ("t:call_exec_1", ChatKind::Tool, ""),
            ("t:call_shell_1", ChatKind::Tool, ""),
            (
                "m:msg_asst_2",
                ChatKind::Assistant,
                "The test expects a trailing newline."
            ),
        ],
        "developer messages, AGENTS.md, environment context and reasoning are left out"
    );
    let exec = conv.log.get("t:call_exec_1").unwrap().tool.clone().unwrap();
    assert_eq!(exec.name, "exec");
    assert_eq!(exec.summary, "cargo test -p parser");
    assert_eq!(
        exec.result.as_deref(),
        Some("test result: FAILED. 1 failed")
    );
    let shell = conv
        .log
        .get("t:call_shell_1")
        .unwrap()
        .tool
        .clone()
        .unwrap();
    assert_eq!(shell.summary, "cat src/parser.rs");
    assert_eq!(shell.result.as_deref(), Some("fn parse() {}"));
    assert_eq!(
        conv.turn,
        Some(Agent {
            state: AgentState::Idle,
            since: Some(1_792_135_828)
        })
    );
}

#[test]
fn a_prompt_that_starts_with_a_tag_is_kept() {
    assert!(injected(
        "<environment_context>\n  <cwd>/a</cwd>\n</environment_context>"
    ));
    assert!(injected("# AGENTS.md instructions for /a\n\nx"));
    assert!(!injected("<div> is not closed here"));
    assert!(!injected("Why is <b>bold</b> broken?"));
}

#[test]
fn turn_events_set_the_state() {
    let started = r#"{"type":"event_msg","payload":{"type":"task_started","started_at":10}}"#;
    let aborted =
        r#"{"type":"event_msg","payload":{"type":"turn_aborted","reason":"interrupted"}}"#;
    let conv = normalize(started);
    assert_eq!(
        conv.turn.as_ref().map(|a| (a.state, a.since)),
        Some((AgentState::Running, Some(10)))
    );
    let conv = normalize(&format!("{started}\n{aborted}"));
    assert_eq!(
        conv.turn.as_ref().map(|a| (a.state, a.since)),
        Some((AgentState::Idle, None))
    );
}

#[test]
fn finds_the_newest_rollout_in_the_folder() {
    let f = Fixture::new("find");
    f.rollout("rollout-a.jsonl", "/elsewhere");
    let own = f.rollout("rollout-b.jsonl", FOLDER);
    let folder = Path::new(FOLDER);
    assert_eq!(
        find_rollout(std::slice::from_ref(&f.dir), folder, started()).unwrap(),
        Some(own.clone())
    );

    // A rollout from before the process started belongs to an earlier run.
    let later = SystemTime::now() + Duration::from_secs(60);
    assert_eq!(
        find_rollout(std::slice::from_ref(&f.dir), folder, later).unwrap(),
        None
    );

    let mut source = adapter(vec![f.dir.clone()], FOLDER)
        .open_folder(folder, &procs())
        .unwrap()
        .unwrap();
    source.poll().unwrap();
    assert_eq!(source.status().map(|a| a.state), Some(AgentState::Idle));
    let shell = Processes::parse("100 1 05:00 -zsh\n");
    assert!(
        adapter(vec![f.dir.clone()], FOLDER)
            .open_folder(folder, &shell)
            .unwrap()
            .is_none(),
        "no codex process, no agent"
    );
    assert!(
        adapter(vec![f.dir.clone()], "/elsewhere")
            .open_folder(folder, &procs())
            .unwrap()
            .is_none(),
        "a codex working in another folder is not this folder's agent"
    );
}

#[test]
fn a_running_codex_has_a_chat_before_its_first_rollout() {
    let f = Fixture::new("no-rollout-yet");
    f.rollout("rollout-a.jsonl", "/elsewhere");
    let mut source = adapter(vec![f.dir.clone()], FOLDER)
        .open_folder(Path::new(FOLDER), &procs())
        .unwrap()
        .unwrap();
    assert_eq!(
        source.poll().unwrap(),
        [ChatEvent::Reset {
            entries: vec![],
            truncated: false
        }]
    );
    assert_eq!(source.status(), None);
}

#[test]
fn every_codex_home_is_searched_and_the_newest_wins() {
    let default = Fixture::new("homes-default");
    let company = Fixture::new("homes-company");
    default.rollout("rollout-a.jsonl", "/elsewhere");
    let own = company.rollout("rollout-b.jsonl", FOLDER);
    let started = started();
    let homes = vec![default.dir.clone(), company.dir.clone()];
    let folder = Path::new(FOLDER);
    assert_eq!(
        find_rollout(&homes, folder, started).unwrap(),
        Some(own.clone())
    );
    // The same cwd in both homes: the newer file wins.
    std::thread::sleep(Duration::from_millis(20));
    let newer = default.rollout("rollout-c.jsonl", FOLDER);
    assert_eq!(find_rollout(&homes, folder, started).unwrap(), Some(newer));
    let mut source = adapter(vec![default.dir.clone()], FOLDER)
        .open_folder(folder, &procs())
        .unwrap()
        .unwrap();
    source.poll().unwrap();
    assert!(source.status().is_some());
}

#[test]
fn streams_new_lines_and_reports_status() {
    let f = Fixture::new("stream");
    let path = f.rollout("rollout-b.jsonl", FOLDER);
    let mut source = f.source(|| Ok(procs()));

    let events = source.poll().unwrap();
    let [ChatEvent::Reset { entries, truncated }] = events.as_slice() else {
        panic!("expected one reset, got {events:?}")
    };
    assert_eq!(entries.len(), 5);
    assert!(!truncated);
    assert_eq!(source.status().unwrap().state, AgentState::Idle);
    assert!(source.poll().unwrap().is_empty());

    let mut file = std::fs::OpenOptions::new()
        .append(true)
        .open(&path)
        .unwrap();
    writeln!(
        file,
        r#"{{"type":"event_msg","payload":{{"type":"task_started","started_at":1792135900}}}}"#
    )
    .unwrap();
    writeln!(file, r#"{{"type":"response_item","payload":{{"type":"message","id":"msg_user_3","role":"user","content":[{{"type":"input_text","text":"Fix it."}}]}}}}"#).unwrap();
    let events = source.poll().unwrap();
    let [ChatEvent::Upsert(entry)] = events.as_slice() else {
        panic!("expected one upsert, got {events:?}")
    };
    assert_eq!(entry.text, "Fix it.");
    assert_eq!(source.status().unwrap().state, AgentState::Running);
}

#[test]
fn the_first_rollout_is_picked_up_when_codex_writes_it() {
    let f = Fixture::new("first");
    let mut source = f.source(|| Ok(procs()));
    let events = source.poll().unwrap();
    assert_eq!(
        events,
        [ChatEvent::Reset {
            entries: vec![],
            truncated: false
        }]
    );
    for _ in 1..CHECK_EVERY {
        assert!(
            source.poll().unwrap().is_empty(),
            "no reset again while waiting"
        );
    }
    f.rollout("rollout-b.jsonl", FOLDER);
    let events = source.poll().unwrap();
    let [ChatEvent::Reset { entries, .. }] = events.as_slice() else {
        panic!("expected a reset, got {events:?}")
    };
    assert_eq!(entries.len(), 5);
}

#[test]
fn an_exited_codex_ends_the_chat() {
    let f = Fixture::new("exit");
    f.rollout("rollout-b.jsonl", FOLDER);
    let mut source = f.source(|| Ok(Processes::parse("100 1 05:00 -zsh\n")));
    assert!(matches!(source.poll(), Err(Error::Gone(_))));
}

#[test]
fn completion_state_does_not_distinguish_same_second_native_turns() {
    let complete = |turn: &str, ordinal: u64| {
        serde_json::json!({
            "ordinal": ordinal,
            "type": "event_msg",
            "payload": {"type": "task_complete", "turn_id": turn, "completed_at": 20}
        })
        .to_string()
    };
    let first = normalize(&complete("old-turn", 10));
    let next = normalize(&complete("close-out-turn", 12));
    assert_eq!(first.turn, next.turn);
    assert_eq!(first.turn.unwrap().since, Some(20));
    // A close-out must use an ordered native observation, not this summary alone.
    assert!(first.log.all().is_empty());
    assert!(next.log.all().is_empty());
}

#[test]
fn abort_and_undated_completion_are_idle_without_completion_time() {
    for event in ["turn_aborted", "task_complete"] {
        let line = serde_json::json!({"type":"event_msg", "payload":{"type":event,"turn_id":"synthetic-turn"}}).to_string();
        let conv = normalize(&line);
        assert_eq!(
            conv.turn,
            Some(Agent {
                state: AgentState::Idle,
                since: None
            })
        );
    }
    let mut conv =
        normalize(r#"{"type":"event_msg","payload":{"type":"task_complete","completed_at":20}}"#);
    conv.apply(br#"{"type":"event_msg","payload":{"type":"task_started","started_at":21}}"#);
    assert_eq!(
        conv.turn,
        Some(Agent {
            state: AgentState::Running,
            since: Some(21)
        })
    );
}

#[test]
fn a_subagent_rollout_in_the_folder_is_not_the_chat() {
    let f = Fixture::new("subagent");
    let own = f.rollout("rollout-a.jsonl", FOLDER);
    // Codex's approval reviewer writes its own rollout in the folder, later.
    std::thread::sleep(Duration::from_millis(20));
    for (name, source) in [
        (
            "rollout-b.jsonl",
            serde_json::json!({"subagent": {"other": "guardian"}}),
        ),
        ("rollout-c.jsonl", serde_json::json!({"subagent": "review"})),
    ] {
        let path = f.rollout(name, FOLDER);
        let text = std::fs::read_to_string(&path).unwrap();
        let (first, rest) = text.split_once('\n').unwrap();
        let mut meta: Value = serde_json::from_str(first).unwrap();
        meta["payload"]["source"] = source;
        meta["payload"]["parent_thread_id"] = "01a19faa-0000-7000-8000-000000000009".into();
        std::fs::write(&path, format!("{meta}\n{rest}")).unwrap();
    }
    assert_eq!(
        find_rollout(std::slice::from_ref(&f.dir), Path::new(FOLDER), started()).unwrap(),
        Some(own)
    );
}

#[test]
fn a_question_waits_in_the_terminal_until_answered() {
    let f = Fixture::new("asking");
    let path = f.rollout("rollout-a.jsonl", FOLDER);
    let mut source = f.source(|| Ok(procs()));
    source.poll().unwrap();
    assert_eq!(source.prompt(), None);

    let asking = std::fs::read_to_string(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/tests/data/codex/asking.jsonl"
    ))
    .unwrap();
    let mut file = std::fs::OpenOptions::new()
        .append(true)
        .open(&path)
        .unwrap();
    write!(file, "{asking}").unwrap();
    let events = source.poll().unwrap();
    let Some(ChatEvent::Upsert(call)) = events.last() else {
        panic!("expected the call, got {events:?}")
    };
    assert_eq!(
        call.tool.as_ref().unwrap().summary,
        "How should clients trust the server?"
    );
    let prompt = source.prompt().unwrap();
    assert_eq!(prompt.entry, "t:call_q9");
    assert_eq!(prompt.kind, PromptKind::Question);
    assert!(prompt.options.is_empty(), "Codex's keys are not checked");
    assert_eq!(
        prompt.question.as_deref(),
        Some(
            "**Sharing**\n\nHow should clients trust the server?\n- Device certificate (Recommended): Made on the device.\n- Admin certificate: Supplied by an admin.\n\n**Cloud**\n\nKeep the cloud sign-in?\n- Disable it: Until it is safe."
        )
    );

    // Answered in the terminal: Codex writes the call's output.
    writeln!(file, r#"{{"type":"response_item","payload":{{"type":"function_call_output","call_id":"call_q9","output":"{{\"answers\":{{}}}}"}}}}"#).unwrap();
    source.poll().unwrap();
    assert_eq!(source.prompt(), None);

    // A turn that ends drops a question left open.
    write!(file, "{asking}").unwrap();
    source.poll().unwrap();
    assert!(source.prompt().is_some());
    writeln!(
        file,
        r#"{{"type":"event_msg","payload":{{"type":"turn_aborted"}}}}"#
    )
    .unwrap();
    source.poll().unwrap();
    assert_eq!(source.prompt(), None);
}

#[test]
fn a_conversation_started_weeks_ago_and_used_today_is_found() {
    let f = Fixture::new("long");
    let own = f.rollout_at("2026/01/05", "rollout-own.jsonl", FOLDER);
    let since = std::fs::metadata(&own).unwrap().modified().unwrap();
    std::thread::sleep(Duration::from_millis(20));
    // Newer days, and more newer rollouts of other folders than one could read.
    for day in 1..=20 {
        for i in 0..5 {
            f.rollout_at(
                &format!("2026/02/{day:02}"),
                &format!("rollout-{i}.jsonl"),
                "/elsewhere",
            );
        }
    }
    assert_eq!(
        find_rollout(std::slice::from_ref(&f.dir), Path::new(FOLDER), since).unwrap(),
        Some(own)
    );
}

#[test]
fn a_first_line_still_being_written_is_read_again() {
    let f = Fixture::new("half-line");
    let path = f.rollout("rollout-a.jsonl", FOLDER);
    let whole = std::fs::read_to_string(&path).unwrap();
    std::fs::write(&path, &whole[..40]).unwrap();
    let rollouts = Rollouts::new(vec![f.dir.clone()]);
    let find = || rollouts.find(Path::new(FOLDER), started()).unwrap();
    assert_eq!(find(), None);
    std::fs::write(&path, &whole).unwrap();
    assert_eq!(find(), Some(path));
}

#[test]
fn a_new_conversation_takes_over_from_a_long_one() {
    let f = Fixture::new("new");
    f.rollout_at("2026/01/05", "rollout-old.jsonl", FOLDER);
    let mut source = f.source(|| Ok(procs()));
    source.poll().unwrap();
    std::thread::sleep(Duration::from_millis(20));
    let new = f.rollout_at("2026/02/01", "rollout-new.jsonl", FOLDER);
    let text = std::fs::read_to_string(&new).unwrap();
    let first = text.split_once('\n').unwrap().0;
    std::fs::write(
        &new,
        format!(
            "{first}\n{}\n",
            r#"{"type":"response_item","payload":{"type":"message","id":"n1","role":"user","content":[{"type":"input_text","text":"Start over."}]}}"#
        ),
    )
    .unwrap();
    let events: Vec<ChatEvent> = (0..CHECK_EVERY)
        .flat_map(|_| source.poll().unwrap())
        .collect();
    let [ChatEvent::Reset { entries, .. }] = events.as_slice() else {
        panic!("expected a reset, got {events:?}")
    };
    assert_eq!(entries.len(), 1);
    assert_eq!(entries[0].text, "Start over.");
}

#[test]
fn messages_before_a_lot_of_tool_output_are_shown() {
    let f = Fixture::new("tool-output");
    let path = f.rollout("rollout-a.jsonl", FOLDER);
    let mut file = std::fs::OpenOptions::new()
        .append(true)
        .open(&path)
        .unwrap();
    // 6 MiB: more than the first part read, and than one poll reads.
    for i in 0..6 {
        let call = serde_json::json!({"type": "response_item", "payload": {
            "type": "function_call", "call_id": format!("big{i}"), "name": "shell", "arguments": "{}"}});
        let output = serde_json::json!({"type": "response_item", "payload": {
            "type": "function_call_output", "call_id": format!("big{i}"), "output": "x".repeat(1 << 20)}});
        writeln!(file, "{call}\n{output}").unwrap();
    }
    let mut source = f.source(|| Ok(procs()));
    let events = source.poll().unwrap();
    let [ChatEvent::Reset { entries, .. }] = events.as_slice() else {
        panic!("expected one reset, got {events:?}")
    };
    assert!(entries.iter().any(|e| e.kind == ChatKind::User));
    assert_eq!(entries.last().unwrap().id, "t:big5");
    assert!(source.poll().unwrap().is_empty(), "nothing is left to read");
}

const CONVERSATION: &str = "01a00000-0000-7000-8000-000000000001";

/// A call of `exec` with the script `input`, then its output.
fn exec(call: &str, input: &str, output: Value) -> String {
    let call_line = serde_json::json!({"type": "response_item", "payload": {
        "type": "custom_tool_call", "call_id": call, "name": "exec", "input": input}});
    let output_line = serde_json::json!({"type": "response_item", "payload": {
        "type": "custom_tool_call_output", "call_id": call, "output": output}});
    format!("{call_line}\n{output_line}\n")
}

fn text(text: &str) -> Value {
    serde_json::json!({"type": "input_text", "text": text})
}

fn image() -> Value {
    serde_json::json!({"type": "input_image", "image_url": "data:image/png;base64,iVBORw0KGgo="})
}

fn images_of(conv: &Conversation, call: &str) -> Vec<(Option<String>, bool)> {
    let tool = conv.log.get(&format!("t:{call}")).unwrap().tool.clone();
    let images = tool.unwrap().images;
    images.into_iter().map(|i| (i.path, i.made)).collect()
}

fn with_images(lines: &str) -> Conversation {
    let rollout = format!("/home/u/.codex/sessions/2026/12/30/rollout-x-{CONVERSATION}.jsonl");
    let mut conv = Conversation::of(Path::new(&rollout));
    for line in lines.lines() {
        conv.apply(line.as_bytes());
    }
    conv
}

#[test]
fn a_generated_image_is_named_by_its_file_and_its_bytes_stay_in_the_rollout() {
    let dir = format!("/home/u/.codex/generated_images/{CONVERSATION}");
    let saved = format!("Generated images are saved to {dir} as {dir}/exec-1.png by default.");
    let output = serde_json::json!([text("Script completed"), image(), text(&saved)]);
    let conv = with_images(&exec("c1", "await tools.image_gen__imagegen({})", output));
    assert_eq!(
        images_of(&conv, "c1"),
        [(Some(format!("{dir}/exec-1.png")), true)]
    );
    let sent = serde_json::to_string(&conv.log.recent()).unwrap();
    assert!(!sent.contains("base64"), "{sent}");

    // A list of the folder holds no image.
    let listed = serde_json::json!([text(&format!("{dir}/exec-1.png"))]);
    let conv = with_images(&exec("c2", "ls", listed));
    assert_eq!(images_of(&conv, "c2"), []);
}

#[test]
fn an_opened_image_has_a_path_only_when_the_call_names_it() {
    let one = r#"const r=await tools.view_image({path:"Output/a.png",detail:"original"});"#;
    let two = r"for (const p of ['a.png','b.png']) await tools.view_image({path:p})";
    let built = "await tools.view_image({path:`${base}/a.png`})";
    let output = |n: usize| Value::Array(vec![image(); n]);
    let lines = [
        exec("one", one, output(1)),
        exec("more", one, output(2)),
        exec("two", two, output(2)),
        exec("built", built, output(1)),
    ]
    .concat();
    let conv = with_images(&lines);
    assert_eq!(
        images_of(&conv, "one"),
        [(Some("Output/a.png".to_owned()), false)]
    );
    let unknown = (None, false);
    assert_eq!(images_of(&conv, "more"), [unknown.clone(), unknown.clone()]);
    assert_eq!(images_of(&conv, "two"), [unknown.clone(), unknown.clone()]);
    assert_eq!(images_of(&conv, "built"), [unknown]);
}

#[test]
fn a_source_knows_the_folder_of_its_own_generated_images() {
    let f = Fixture::new("made-images");
    f.rollout(&format!("rollout-x-{CONVERSATION}.jsonl"), FOLDER);
    let mut source = f.source(|| Ok(procs()));
    source.poll().unwrap();
    let own = f.dir.join("generated_images").join(CONVERSATION);
    assert_eq!(source.made_images(), Some(own));
    assert_eq!(made_images(Path::new("/c/sessions/rollout-a.jsonl")), None);
}
