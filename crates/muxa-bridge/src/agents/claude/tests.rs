use std::io::Write;

use super::*;
use crate::agents::log::MAX_ENTRIES;
use muxa_protocol::PromptKind;

const SAMPLE: &str = concat!(env!("CARGO_MANIFEST_DIR"), "/tests/data/claude-code");
const SESSION_ID: &str = "0b8c3c0e-1111-4a2b-9c3d-000000000001";

fn sample(name: &str) -> String {
    std::fs::read_to_string(format!("{SAMPLE}/{name}")).unwrap()
}

fn normalize(text: &str) -> Vec<ChatEntry> {
    let mut conv = Conversation::default();
    for line in text.lines() {
        conv.apply(line.as_bytes());
    }
    conv.log.all().to_vec()
}

/// The folder the sample session works in.
const FOLDER: &str = "/work/app";

/// A Claude Code data directory with one session file per (file, pid, kind).
struct Fixture {
    dir: PathBuf,
}

impl Fixture {
    fn new(name: &str) -> Self {
        let dir = std::env::temp_dir().join(format!("muxa-claude-{}-{name}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(dir.join("sessions")).unwrap();
        Self { dir }
    }

    fn session(&self, file: &str, pid: u32, id: &str, edit: impl Fn(&mut Value)) {
        let mut v: Value = serde_json::from_str(&sample("session.json")).unwrap();
        v["pid"] = pid.into();
        v["sessionId"] = id.into();
        edit(&mut v);
        std::fs::write(self.dir.join("sessions").join(file), v.to_string()).unwrap();
    }

    fn transcript(&self, id: &str, text: &str) -> PathBuf {
        let dir = self.dir.join("projects").join("-work-app");
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join(format!("{id}.jsonl"));
        std::fs::write(&path, text).unwrap();
        path
    }

    fn open(&self, procs: &Processes) -> Option<Box<dyn ChatSource>> {
        ClaudeAdapter::new(vec![self.dir.clone()])
            .open_folder(Path::new(FOLDER), procs)
            .unwrap()
    }
}

/// pids 200 and 300 run; 999 has exited.
fn procs() -> Processes {
    Processes::parse("1 0\n100 1\n200 100\n300 1\n")
}

fn session_id(source: Option<(PathBuf, SessionFile)>) -> Option<String> {
    source.map(|(_, s)| s.session_id)
}

#[test]
fn normalizes_the_sample_transcript() {
    let entries = normalize(&sample("transcript.jsonl"));
    let summary: Vec<(&str, ChatKind, &str)> = entries
        .iter()
        .map(|e| (e.id.as_str(), e.kind, e.text.as_str()))
        .collect();
    assert_eq!(
        summary,
        [
            ("u:u1", ChatKind::User, "Fix the failing test"),
            // Lines sharing message.id merge; thinking stays out.
            (
                "a:msg_1",
                ChatKind::Assistant,
                "Running the tests **first**."
            ),
            ("t:toolu_1", ChatKind::Tool, ""),
            // The sidechain reply and the meta line are skipped.
            (
                "a:msg_2",
                ChatKind::Assistant,
                "The test expects a trailing newline."
            ),
            ("t:toolu_2", ChatKind::Tool, ""),
            ("u:u4", ChatKind::Notice, "/model opus"),
            ("u:u6", ChatKind::Notice, "Interrupted"),
        ]
    );
    let bash = entries[2].tool.as_ref().unwrap();
    assert_eq!(
        (bash.name.as_str(), bash.summary.as_str()),
        ("Bash", "cargo test")
    );
    assert_eq!(
        bash.result.as_deref(),
        Some("test result: FAILED. 1 failed")
    );
    assert!(bash.error);
    let edit = entries[4].tool.as_ref().unwrap();
    assert_eq!(edit.summary, "src/lib.rs");
    assert_eq!(edit.result.as_deref(), Some("The file was updated."));
    assert!(!edit.error);
}

#[test]
fn a_result_updates_its_call_and_reports_the_change() {
    let mut conv = Conversation::default();
    let call = r#"{"type":"assistant","uuid":"a","message":{"id":"m","content":[{"type":"tool_use","id":"t1","name":"Read","input":{"file_path":"a.rs"}}]}}"#;
    let result = r#"{"type":"user","uuid":"u","message":{"content":[{"type":"tool_result","tool_use_id":"t1","content":"fn main"}]}}"#;
    assert_eq!(conv.apply(call.as_bytes())[0].id, "t:t1");
    let changed = conv.apply(result.as_bytes());
    assert_eq!(changed.len(), 1);
    assert_eq!(changed[0].id, "t:t1");
    assert_eq!(
        changed[0].tool.as_ref().unwrap().result.as_deref(),
        Some("fn main")
    );
    assert_eq!(conv.log.len(), 1);
}

#[test]
fn long_text_and_results_are_capped_on_a_char_boundary() {
    let text = "é".repeat(MAX_TEXT);
    let line =
        serde_json::json!({"type":"user","uuid":"u","message":{"content": text}}).to_string();
    let entries = normalize(&line);
    assert!(entries[0].text.len() <= MAX_TEXT + "…".len());
    assert!(entries[0].text.ends_with('…'));
}

#[test]
fn many_entries_keep_only_the_newest() {
    let lines: String = (0..MAX_ENTRIES * 2)
        .map(|i| {
            format!("{{\"type\":\"user\",\"uuid\":\"{i}\",\"message\":{{\"content\":\"p{i}\"}}}}\n")
        })
        .collect();
    let entries = normalize(&lines);
    assert!(entries.len() <= MAX_ENTRIES + MAX_ENTRIES / 5);
    assert_eq!(
        entries.last().unwrap().text,
        format!("p{}", MAX_ENTRIES * 2 - 1)
    );
}

/// Some instances leave `tmux` out, or empty: only the folder and the process count.
#[test]
fn an_instance_matches_by_folder_and_live_process() {
    let f = Fixture::new("folder");
    let no_tmux = |v: &mut Value| {
        v.as_object_mut().unwrap().remove("tmux");
    };
    // Live, but started in another folder.
    f.session("2.json", 200, "22222222-0000-0000-0000-000000000000", |v| {
        no_tmux(v);
        v["cwd"] = "/elsewhere".into();
    });
    assert!(f.open(&procs()).is_none());

    f.session("3.json", 200, SESSION_ID, |v| v["tmux"] = ":.".into());
    let found = session_in_folder(std::slice::from_ref(&f.dir), Path::new(FOLDER), &procs());
    assert_eq!(session_id(found.unwrap()).as_deref(), Some(SESSION_ID));

    let g = Fixture::new("folder-no-tmux-key");
    g.session("1.json", 300, SESSION_ID, no_tmux);
    assert!(g.open(&procs()).is_some());
}

#[test]
fn finds_only_the_live_interactive_instance_in_the_folder() {
    let f = Fixture::new("locate");
    // Exited: its pid no longer runs.
    f.session(
        "1.json",
        999,
        "11111111-0000-0000-0000-000000000000",
        |_| {},
    );
    // A background task, not the Task's agent.
    f.session("3.json", 200, "33333333-0000-0000-0000-000000000000", |v| {
        v["kind"] = "bg".into()
    });
    // An id that would escape the projects directory.
    f.session("5.json", 200, "../../etc", |_| {});
    assert!(f.open(&procs()).is_none());

    f.session("6.json", 200, SESSION_ID, |_| {});
    let dirs = std::slice::from_ref(&f.dir);
    let found = session_in_folder(dirs, Path::new(FOLDER), &procs()).unwrap();
    assert_eq!(session_id(found).as_deref(), Some(SESSION_ID));

    // Two live instances in the folder: the newest file wins.
    std::thread::sleep(std::time::Duration::from_millis(20));
    let newer = "77777777-0000-0000-0000-000000000000";
    f.session("7.json", 300, newer, |_| {});
    let found = session_in_folder(dirs, Path::new(FOLDER), &procs()).unwrap();
    assert_eq!(session_id(found).as_deref(), Some(newer));
    // One in another folder never wins, however new.
    std::thread::sleep(std::time::Duration::from_millis(20));
    f.session("8.json", 300, "88888888-0000-0000-0000-000000000000", |v| {
        v["cwd"] = "/elsewhere".into()
    });
    let found = session_in_folder(dirs, Path::new(FOLDER), &procs()).unwrap();
    assert_eq!(session_id(found).as_deref(), Some(newer));
}

#[test]
fn every_config_dir_is_searched_with_the_same_rules() {
    let default = Fixture::new("dirs-default");
    let company = Fixture::new("dirs-company");
    // The default dir holds a stale file for this folder, from an exited instance.
    default.session(
        "999.json",
        999,
        "33333333-0000-0000-0000-000000000000",
        |_| {},
    );
    // The workspace's dir holds the live one, and one for another folder.
    company.session("200.json", 200, SESSION_ID, |_| {});
    company.session(
        "201.json",
        200,
        "22222222-0000-0000-0000-000000000000",
        |v| v["cwd"] = "/elsewhere".into(),
    );
    company.transcript(SESSION_ID, &sample("transcript.jsonl"));
    let dirs = vec![default.dir.clone(), company.dir.clone()];

    let (dir, found) = session_in_folder(&dirs, Path::new(FOLDER), &procs())
        .unwrap()
        .unwrap();
    assert_eq!(found.session_id, SESSION_ID);
    assert_eq!(
        dir, company.dir,
        "the transcript is read where the session file is"
    );
    let adapter = ClaudeAdapter::new(dirs.clone());
    let mut source = adapter
        .open_folder(Path::new(FOLDER), &procs())
        .unwrap()
        .unwrap();
    let events = source.poll().unwrap();
    assert!(
        matches!(events.as_slice(), [ChatEvent::Reset { entries, .. }] if entries.len() == 7),
        "{events:?}"
    );
    assert_eq!(source.status().unwrap().state, AgentState::Running);

    // Only the default dir: nothing live matches, so nothing is reported.
    let only_default = ClaudeAdapter::new(vec![default.dir.clone()]);
    assert!(
        only_default
            .open_folder(Path::new(FOLDER), &procs())
            .unwrap()
            .is_none()
    );
}

#[test]
fn streams_new_lines_and_reports_status() {
    let f = Fixture::new("stream");
    f.session("200.json", 200, SESSION_ID, |_| {});
    let path = f.transcript(SESSION_ID, &sample("transcript.jsonl"));
    let mut source = f.open(&procs()).unwrap();

    let events = source.poll().unwrap();
    let [ChatEvent::Reset { entries, truncated }] = events.as_slice() else {
        panic!("expected one reset, got {events:?}")
    };
    assert_eq!(entries.len(), 7);
    assert!(!truncated);
    assert_eq!(source.status().unwrap().state, AgentState::Running);
    assert!(source.poll().unwrap().is_empty());

    let mut file = std::fs::OpenOptions::new()
        .append(true)
        .open(&path)
        .unwrap();
    writeln!(file, r#"{{"type":"assistant","uuid":"a9","message":{{"id":"msg_2","content":[{{"type":"text","text":"Fixed."}}]}}}}"#).unwrap();
    let events = source.poll().unwrap();
    let [ChatEvent::Upsert(entry)] = events.as_slice() else {
        panic!("expected one upsert, got {events:?}")
    };
    assert_eq!(entry.id, "a:msg_2");
    assert_eq!(entry.text, "The test expects a trailing newline.\n\nFixed.");
}

#[test]
fn a_new_session_id_resets_to_its_transcript() {
    let f = Fixture::new("clear");
    f.session("200.json", 200, SESSION_ID, |_| {});
    f.transcript(SESSION_ID, &sample("transcript.jsonl"));
    let mut source = f.open(&procs()).unwrap();
    source.poll().unwrap();

    // `/clear`: same process, new session, its transcript not written yet.
    std::thread::sleep(std::time::Duration::from_millis(20));
    let next = "99999999-0000-0000-0000-000000000000";
    f.session("200.json", 200, next, |v| v["status"] = "idle".into());
    let events = source.poll().unwrap();
    assert_eq!(
        events,
        [ChatEvent::Reset {
            entries: vec![],
            truncated: false
        }]
    );
    assert_eq!(source.status().unwrap().state, AgentState::Idle);
    assert!(
        source.poll().unwrap().is_empty(),
        "no reset again while waiting"
    );

    f.transcript(
        next,
        "{\"type\":\"user\",\"uuid\":\"n1\",\"message\":{\"content\":\"hello\"}}\n",
    );
    let events = source.poll().unwrap();
    let [ChatEvent::Reset { entries, .. }] = events.as_slice() else {
        panic!("expected a reset, got {events:?}")
    };
    assert_eq!(entries[0].text, "hello");
}

#[test]
fn an_exited_instance_ends_the_chat() {
    let f = Fixture::new("exit");
    f.session("200.json", 200, SESSION_ID, |_| {});
    let mut source = f.open(&procs()).unwrap();
    source.poll().unwrap();
    std::fs::remove_file(f.dir.join("sessions/200.json")).unwrap();
    assert!(matches!(source.poll(), Err(Error::Gone(_))));
}

/// A source over `transcript` whose session file says `waiting`.
fn waiting(f: &Fixture, transcript: &str) -> (Box<dyn ChatSource>, PathBuf) {
    f.session("200.json", 200, SESSION_ID, |v| {
        v["status"] = "waiting".into()
    });
    let path = f.transcript(SESSION_ID, &sample(transcript));
    let mut source = f.open(&procs()).unwrap();
    source.poll().unwrap();
    (source, path)
}

fn keys(prompt: &ChatPrompt) -> Vec<(&str, Vec<&str>, bool)> {
    prompt
        .options
        .iter()
        .map(|o| {
            let keys = o.keys.iter().map(String::as_str).collect();
            (o.label.as_str(), keys, o.cancel)
        })
        .collect()
}

#[test]
fn a_waiting_permission_offers_allow_and_deny() {
    let f = Fixture::new("permission");
    let (mut source, path) = waiting(&f, "waiting-permission.jsonl");
    let prompt = source.prompt().unwrap();
    assert_eq!(prompt.entry, "t:toolu_p1");
    assert_eq!(prompt.kind, PromptKind::Permission);
    assert_eq!(
        keys(&prompt),
        [("Allow", vec!["1"], false), ("Deny", vec!["Escape"], true)]
    );

    // Denied: the call gets an error result, and nothing waits any more.
    let mut file = std::fs::OpenOptions::new()
        .append(true)
        .open(&path)
        .unwrap();
    writeln!(file, r#"{{"type":"user","uuid":"u2","message":{{"role":"user","content":[{{"tool_use_id":"toolu_p1","type":"tool_result","content":"The user doesn't want to proceed","is_error":true}}]}}}}"#).unwrap();
    source.poll().unwrap();
    assert_eq!(source.prompt(), None);
}

#[test]
fn a_single_question_offers_its_options_by_number() {
    let f = Fixture::new("question");
    let (source, _) = waiting(&f, "waiting-question.jsonl");
    let prompt = source.prompt().unwrap();
    assert_eq!(prompt.kind, PromptKind::Question);
    assert_eq!(
        prompt.question.as_deref(),
        Some("Which format should the config use?")
    );
    assert_eq!(
        keys(&prompt),
        [("TOML", vec!["1"], false), ("JSON", vec!["2"], false)]
    );
}

#[test]
fn a_plan_offers_to_keep_planning() {
    let f = Fixture::new("plan");
    let (source, _) = waiting(&f, "waiting-plan.jsonl");
    let prompt = source.prompt().unwrap();
    assert_eq!(prompt.kind, PromptKind::Plan);
    assert_eq!(keys(&prompt), [("Keep planning", vec!["Escape"], true)]);
}

#[test]
fn no_prompt_unless_waiting_on_one_known_call() {
    let f = Fixture::new("noprompt");
    // Running, not waiting.
    f.session("200.json", 200, SESSION_ID, |_| {});
    f.transcript(SESSION_ID, &sample("waiting-permission.jsonl"));
    let mut source = f.open(&procs()).unwrap();
    source.poll().unwrap();
    assert_eq!(source.prompt(), None);

    // A subagent asks about its own calls, which the chat does not show.
    assert_eq!(prompt::prompt("t:1", "Task", &Value::Null), None);

    // Two calls open: which one asks is not known.
    let mut conv = Conversation::default();
    for line in sample("waiting-permission.jsonl").lines() {
        conv.apply(line.as_bytes());
    }
    conv.apply(br#"{"type":"assistant","uuid":"a3","message":{"id":"msg_1","content":[{"type":"tool_use","id":"toolu_p2","name":"Bash","input":{"command":"ls"}}]}}"#);
    assert_eq!(conv.open.len(), 2);
}

#[test]
fn a_question_with_unchecked_keys_shows_its_text_and_no_options() {
    // Several answers use keys not checked: the question goes to the terminal.
    let multi =
        sample("waiting-question.jsonl").replace(r#""multiSelect":false"#, r#""multiSelect":true"#);
    let f = Fixture::new("multiselect");
    f.session("200.json", 200, SESSION_ID, |v| {
        v["status"] = "waiting".into()
    });
    f.transcript(SESSION_ID, &multi);
    let mut source = f.open(&procs()).unwrap();
    source.poll().unwrap();
    let prompt = source.prompt().unwrap();
    assert_eq!(prompt.entry, "t:toolu_q1");
    assert_eq!(prompt.kind, PromptKind::Question);
    assert!(prompt.options.is_empty());
    assert_eq!(
        prompt.question.as_deref(),
        Some(
            "**Format**\n\nWhich format should the config use?\n- TOML: Like Cargo.toml\n- JSON: No comments"
        )
    );
    // The call's line in the chat names the question.
    let entries = source.entries();
    let tool = entries.last().unwrap().tool.as_ref().unwrap();
    assert_eq!(tool.summary, "Which format should the config use?");
}

#[test]
fn a_compaction_shows_as_a_notice_after_the_last_reply() {
    let entries = normalize(&sample("compacted.jsonl"));
    let kinds: Vec<_> = entries.iter().map(|e| (e.kind, e.text.as_str())).collect();
    assert_eq!(
        kinds,
        [
            (ChatKind::User, "Rename the config loader"),
            (ChatKind::Tool, ""),
            (
                ChatKind::Assistant,
                "Renamed `load` to `read` in `src/config.rs`. The tests pass."
            ),
            (ChatKind::Notice, "Conversation compacted"),
        ]
    );
}

#[test]
fn a_compaction_while_away_keeps_the_reply_last_live_and_on_reopen() {
    let all = sample("compacted.jsonl");
    let lines: Vec<&str> = all.lines().collect();
    let boundary = lines
        .iter()
        .position(|l| l.contains("compact_boundary"))
        .unwrap();
    let f = Fixture::new("compact");
    f.session("200.json", 200, SESSION_ID, |v| v["status"] = "idle".into());
    let path = f.transcript(SESSION_ID, &(lines[..boundary].join("\n") + "\n"));
    let mut source = f.open(&procs()).unwrap();
    source.poll().unwrap();

    // Claude Code compacts while idle: only a notice follows the reply.
    let mut file = std::fs::OpenOptions::new()
        .append(true)
        .open(&path)
        .unwrap();
    for line in &lines[boundary..] {
        writeln!(file, "{line}").unwrap();
    }
    let events = source.poll().unwrap();
    let [ChatEvent::Upsert(entry)] = events.as_slice() else {
        panic!("expected one upsert, got {events:?}")
    };
    assert_eq!(entry.kind, ChatKind::Notice);

    // Opened again later: the same history, the summary nowhere.
    let mut again = f.open(&procs()).unwrap();
    let events = again.poll().unwrap();
    let [ChatEvent::Reset { entries, .. }] = events.as_slice() else {
        panic!("expected a reset, got {events:?}")
    };
    assert_eq!(entries, &source.entries());
    assert!(entries.iter().all(|e| !e.text.contains("continued from")));
    assert_eq!(entries[entries.len() - 2].kind, ChatKind::Assistant);
}

#[test]
fn an_image_a_call_read_is_named_and_another_is_only_counted() {
    let call = |id: &str, name: &str| {
        serde_json::json!({"type": "assistant", "uuid": id, "message": {"id": id, "content": [
            {"type": "tool_use", "id": id, "name": name, "input": {"file_path": "shots/a.png"}}]}})
    };
    let result = |id: &str| {
        serde_json::json!({"type": "user", "uuid": format!("r{id}"), "message": {"content": [
            {"type": "tool_result", "tool_use_id": id, "content": [
                {"type": "image", "source": {"type": "base64", "data": "iVBORw0KGgo="}}]}]}})
    };
    let mut conv = Conversation::default();
    let mut images = |id: &str, name: &str| {
        conv.apply(call(id, name).to_string().as_bytes());
        let changed = conv.apply(result(id).to_string().as_bytes());
        changed[0].tool.clone().unwrap().images
    };
    let read = images("t1", "Read");
    assert_eq!(read.len(), 1);
    assert_eq!(read[0].path.as_deref(), Some("shots/a.png"));
    assert!(!read[0].made);
    let screenshot = images("t2", "mcp__browser__screenshot");
    assert_eq!((screenshot.len(), &screenshot[0].path), (1, &None));
}
