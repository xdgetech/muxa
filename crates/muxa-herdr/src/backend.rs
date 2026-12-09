//! herdr-core as a muxa session backend (ADR 0067).

use muxa_backend::{
    BackendError, Change, ChangeStream, Exit, Labels, Launch, ProgramStatus, Result,
    SessionBackend, Size, StreamEvent as BackendEvent, TerminalId, TerminalInfo, TerminalStream,
};
use std::collections::BTreeMap;

use serde_json::Value;

use crate::{
    Attach, AttachSpec, Client, Error, Event, EventFilter, Events, Name, RunSpec, Status,
    StreamEvent, Terminal,
};

/// A [`SessionBackend`] over one herdr-core connection.
#[derive(Clone)]
pub struct HerdrBackend {
    client: Client,
}

impl HerdrBackend {
    pub fn new(client: Client) -> Self {
        HerdrBackend { client }
    }

    pub fn client(&self) -> &Client {
        &self.client
    }
}

/// A terminal of this machine. herdr-core also lists the terminals of the
/// machines added to it (`hc machine add`) as `machine/t7`; those belong to
/// that machine's muxa, so this backend neither lists nor touches them.
fn is_local(address: &str) -> bool {
    !address.contains('/')
}

/// Codex 0.174 writes only the host's own clipboard unless `HERDR_ENV=1`
/// (or SSH) says a viewer is attached. With it, Codex also sends its copies as
/// OSC 52, which herdr-core passes to muxa's clients
/// (docs/findings/codex-clipboard.md). A launch's own value wins.
fn run_env(env: &BTreeMap<String, String>) -> BTreeMap<String, String> {
    let mut env = env.clone();
    env.entry("HERDR_ENV".into()).or_insert_with(|| "1".into());
    env
}

/// Refuses another machine's terminal before herdr-core would act on it.
fn local(id: &TerminalId) -> Result<&str> {
    let address = id.as_str();
    if is_local(address) {
        Ok(address)
    } else {
        Err(BackendError::NotFound(format!(
            "{address} is another machine's terminal"
        )))
    }
}

fn local_infos(all: Vec<Terminal>) -> Vec<TerminalInfo> {
    all.into_iter()
        .filter(|t| is_local(&t.address))
        .map(info)
        .collect()
}

fn err(op: &'static str) -> impl Fn(Error) -> BackendError {
    move |e| match e {
        Error::Closed => BackendError::Closed,
        Error::Rpc {
            kind: Some(k),
            message,
            ..
        } if k == "not_found" => BackendError::NotFound(message),
        Error::InvalidName(_) => BackendError::Invalid(e.to_string()),
        other => BackendError::failed(op, other),
    }
}

fn status(s: Option<Status>) -> Option<ProgramStatus> {
    s.map(|s| ProgramStatus {
        state: s.state,
        app: s.app,
    })
}

fn info(t: Terminal) -> TerminalInfo {
    let live = t.is_live();
    let exit = (!live).then(|| Exit {
        reason: t.reason.clone().unwrap_or_default(),
        code: t.exit_code,
        signal: None,
    });
    TerminalInfo {
        id: TerminalId::new(t.address),
        name: t.name,
        live,
        status: status(t.status),
        labels: t.labels,
        size: Size {
            cols: t.cols,
            rows: t.rows,
        },
        exit,
        pid: t.pid.filter(|_| live),
        status_since_ms: t.status_ms,
    }
}

fn exit_from(v: &Value) -> Exit {
    Exit {
        reason: v["reason"].as_str().unwrap_or_default().to_owned(),
        code: v["exit_code"].as_i64(),
        signal: v["signal"].as_i64(),
    }
}

impl SessionBackend for HerdrBackend {
    type Stream = HerdrStream;
    type Changes = HerdrChanges;

    async fn list(&self) -> Result<Vec<TerminalInfo>> {
        let all = self.client.list(false).await.map_err(err("list"))?;
        Ok(local_infos(all))
    }

    async fn get(&self, id: &TerminalId) -> Result<TerminalInfo> {
        self.client
            .get(local(id)?)
            .await
            .map(info)
            .map_err(err("get"))
    }

    async fn run(&self, launch: &Launch) -> Result<TerminalInfo> {
        // A Task's title is free text; herdr-core takes only a short slug,
        // unique among live terminals.
        let name = match launch.name.as_deref().and_then(Name::from_title) {
            Some(name) => {
                let live = self.client.list(false).await.map_err(err("run"))?;
                Some(name.free(|n| live.iter().any(|t| t.name.as_deref() == Some(n))))
            }
            None => None,
        };
        let spec = RunSpec {
            argv: launch.argv.clone(),
            cwd: launch
                .cwd
                .as_ref()
                .map(|p| p.to_string_lossy().into_owned()),
            name,
            labels: launch.labels.clone(),
            env: run_env(&launch.env),
            keep: false,
        };
        self.client.run(&spec).await.map(info).map_err(err("run"))
    }

    async fn attach(&self, id: &TerminalId, size: Size, history: u32) -> Result<HerdrStream> {
        let spec = AttachSpec {
            terminal: local(id)?.to_owned(),
            cols: size.cols,
            rows: size.rows,
            history,
            observe: false,
        };
        let attach = self.client.attach(&spec).await.map_err(err("attach"))?;
        Ok(HerdrStream { attach })
    }

    async fn read(&self, id: &TerminalId, lines: u32) -> Result<String> {
        self.client
            .read(local(id)?, lines)
            .await
            .map_err(err("read"))
    }

    async fn kill(&self, id: &TerminalId) -> Result<()> {
        self.client
            .kill(local(id)?)
            .await
            .map(drop)
            .map_err(err("kill"))
    }

    async fn remove(&self, id: &TerminalId) -> Result<()> {
        self.client.remove(local(id)?).await.map_err(err("remove"))
    }

    async fn subscribe(&self, labels: &Labels) -> Result<(Vec<TerminalInfo>, HerdrChanges)> {
        let filter = EventFilter {
            labels: labels.clone(),
            terminal: None,
        };
        let (_, terminals, events) = self
            .client
            .subscribe(&filter)
            .await
            .map_err(err("subscribe"))?;
        Ok((local_infos(terminals), HerdrChanges { events }))
    }
}

pub struct HerdrStream {
    attach: Attach,
}

impl TerminalStream for HerdrStream {
    async fn next(&mut self) -> Option<BackendEvent> {
        Some(match self.attach.next().await? {
            StreamEvent::Output(bytes) => BackendEvent::Output(bytes),
            StreamEvent::Resize { cols, rows } => BackendEvent::Resized(Size { cols, rows }),
            StreamEvent::Closed { reason } => BackendEvent::Closed(exit_from(&reason)),
        })
    }

    fn input(&self, bytes: &[u8]) -> Result<()> {
        self.attach.input(bytes).map_err(err("input"))
    }

    fn resize(&self, size: Size) -> Result<()> {
        self.attach
            .resize(size.cols, size.rows)
            .map_err(err("resize"))
    }

    fn detach(&self) -> Result<()> {
        self.attach.detach().map_err(err("detach"))
    }
}

pub struct HerdrChanges {
    events: Events,
}

impl ChangeStream for HerdrChanges {
    async fn next(&mut self) -> Option<Result<Change>> {
        loop {
            let event = match self.events.next().await? {
                Ok(event) => event,
                Err(e) => return Some(Err(err("events")(e))),
            };
            if let Some(change) = change(event) {
                return Some(change);
            }
        }
    }
}

/// Maps one herdr-core event; `None` for kinds muxa does not use (turn,
/// title, labels, foreground, heartbeat, ...) and for other machines'
/// terminals.
fn change(event: Event) -> Option<Result<Change>> {
    match event {
        Event::Missed { terminals, .. } => Some(Ok(Change::Resync(local_infos(terminals)))),
        Event::Heartbeat { .. } => None,
        Event::Change {
            kind,
            terminal,
            data,
            ..
        } => {
            let id = TerminalId::new(terminal.filter(|t| is_local(t))?);
            let change = match kind.as_str() {
                "created" | "restarted" => match serde_json::from_value::<Terminal>(data) {
                    Ok(t) => Change::Created(info(t)),
                    Err(e) => return Some(Err(BackendError::failed("events", e))),
                },
                "status" => Change::Status {
                    status: status(
                        serde_json::from_value(data["status"].clone())
                            .ok()
                            .flatten(),
                    ),
                    id,
                },
                "size" => Change::Resized {
                    size: Size {
                        cols: u16::try_from(data["cols"].as_u64()?).ok()?,
                        rows: u16::try_from(data["rows"].as_u64()?).ok()?,
                    },
                    id,
                },
                "lost" | "finished" => Change::Ended {
                    exit: exit_from(&data),
                    id,
                },
                "removed" => Change::Removed { id },
                _ => return None,
            };
            Some(Ok(change))
        }
    }
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    use super::*;

    fn ev(kind: &str, data: Value) -> Event {
        Event::Change {
            seq: 1,
            kind: kind.into(),
            terminal: Some("t21".into()),
            data,
        }
    }

    #[test]
    fn events_map_to_backend_changes() {
        let id = TerminalId::new("t21");
        let status = ev(
            "status",
            json!({"records": {}, "reported": true,
            "status": {"app": "probe", "state": "working"}}),
        );
        assert_eq!(
            change(status).unwrap().unwrap(),
            Change::Status {
                id: id.clone(),
                status: Some(ProgramStatus {
                    state: "working".into(),
                    app: Some("probe".into())
                })
            }
        );
        let size = ev("size", json!({"cols": 120, "rows": 40}));
        assert_eq!(
            change(size).unwrap().unwrap(),
            Change::Resized {
                id: id.clone(),
                size: Size {
                    cols: 120,
                    rows: 40
                }
            }
        );
        let ended = ev(
            "finished",
            json!({"reason": "killed", "exit_code": null, "signal": 1}),
        );
        assert_eq!(
            change(ended).unwrap().unwrap(),
            Change::Ended {
                id,
                exit: Exit {
                    reason: "killed".into(),
                    code: None,
                    signal: Some(1)
                }
            }
        );
    }

    fn terminal(address: &str) -> Terminal {
        serde_json::from_value(json!({
            "address": address, "state": "live", "labels": {"muxa.kind": "task"},
            "argv": ["sh"], "cwd": "/", "created_ms": 1, "cols": 80, "rows": 24
        }))
        .unwrap()
    }

    #[test]
    fn a_program_is_told_a_viewer_takes_its_clipboard_writes() {
        let given = BTreeMap::from([("GH_TOKEN".to_owned(), "x".to_owned())]);
        let env = run_env(&given);
        assert_eq!(env.get("HERDR_ENV").map(String::as_str), Some("1"));
        assert_eq!(env.get("GH_TOKEN").map(String::as_str), Some("x"));
        let own = BTreeMap::from([("HERDR_ENV".to_owned(), "0".to_owned())]);
        assert_eq!(
            run_env(&own).get("HERDR_ENV").map(String::as_str),
            Some("0")
        );
    }

    /// A machine added to herdr-core (`hc machine add`) lists its terminals
    /// as `machine/t7`. They are that machine's muxa's, never this one's.
    #[test]
    fn another_machines_terminals_are_left_out() {
        let listed = local_infos(vec![terminal("t9"), terminal("mac-mini/t9")]);
        assert_eq!(
            listed.iter().map(|t| t.id.as_str()).collect::<Vec<_>>(),
            ["t9"]
        );

        let remote = Event::Change {
            seq: 1,
            kind: "status".into(),
            terminal: Some("mac-mini/t21".into()),
            data: json!({"status": {"state": "working"}}),
        };
        assert!(change(remote).is_none());
        let missed = Event::Missed {
            seq: 2,
            terminals: vec![terminal("mac-mini/t3"), terminal("t4")],
        };
        match change(missed) {
            Some(Ok(Change::Resync(all))) => {
                assert_eq!(
                    all.iter().map(|t| t.id.as_str()).collect::<Vec<_>>(),
                    ["t4"]
                );
            }
            other => panic!("{other:?}"),
        }

        assert!(matches!(
            local(&TerminalId::new("mac-mini/t9")),
            Err(BackendError::NotFound(_))
        ));
        assert_eq!(local(&TerminalId::new("t1b")).unwrap(), "t1b");
    }

    #[test]
    fn unused_kinds_and_heartbeats_are_skipped() {
        assert!(change(ev("turn", json!({"state": "done", "turn": 1}))).is_none());
        assert!(change(Event::Heartbeat { seq: 3 }).is_none());
    }
}
