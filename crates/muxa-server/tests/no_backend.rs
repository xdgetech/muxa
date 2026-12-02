//! A host without herdr-core (ADR 0111): the client is still greeted, the
//! host check works, and terminal requests fail with `backend`.

use muxa_backend::absent::Absent;
use muxa_protocol::v2::{Check, CheckState, Frame, HostCheck, Kind};
use muxa_server::{
    Config, Host, Inbox, PARK, Prepared, Services, Sessions, TaskError, TaskSpec, serve,
};
use serde_json::{Value, json};
use tokio::io::{AsyncReadExt, AsyncWriteExt, DuplexStream};

struct NoHc;

impl Host for NoHc {
    async fn prepare(&self, _: &TaskSpec) -> Result<Prepared, TaskError> {
        Err(TaskError::Invalid("no Tasks here".into()))
    }

    async fn host_check(&self) -> Result<HostCheck, TaskError> {
        Ok(HostCheck {
            checks: vec![Check {
                id: "hc".into(),
                state: CheckState::Fail,
                title: "The terminal engine is not installed".into(),
                detail: String::new(),
                fix: None,
            }],
            suggested_roots: vec![],
        })
    }
}

async fn send(io: &mut DuplexStream, msg: Value) {
    let frame = Frame::new(0, Kind::Data, msg.to_string().into_bytes());
    io.write_all(&frame.encode().unwrap()).await.unwrap();
}

async fn read(io: &mut DuplexStream, buf: &mut Vec<u8>) -> Value {
    loop {
        if let Some(f) = Frame::decode(buf).unwrap() {
            return serde_json::from_slice(&f.payload).unwrap();
        }
        let mut chunk = vec![0u8; 65536];
        let n = io.read(&mut chunk).await.unwrap();
        assert!(n > 0, "server closed the connection");
        buf.extend_from_slice(&chunk[..n]);
    }
}

#[tokio::test]
async fn a_host_without_herdr_core_greets_and_answers_the_host_check() {
    let (mut io, server_end) = tokio::io::duplex(1 << 20);
    tokio::spawn(async move {
        let (r, w) = tokio::io::split(server_end);
        let backend = Absent::new("hc is not installed");
        let (sessions, inbox) = (Sessions::new(), Inbox::memory());
        let services = Services {
            backend: &backend,
            host: &NoHc,
            sessions: &sessions,
            inbox: &inbox,
        };
        let config = Config {
            server: "muxa test".into(),
            backend: None,
            park: PARK,
            host: None,
        };
        serve(&services, r, w, &config).await
    });
    let mut buf = Vec::new();
    send(
        &mut io,
        json!({"type": "hello", "version": 2, "client": "test", "resume": null}),
    )
    .await;
    let welcome = read(&mut io, &mut buf).await;
    assert_eq!(welcome["type"], "welcome");
    assert_eq!(welcome["backend"], Value::Null);

    send(&mut io, json!({"type": "host-check", "id": 1})).await;
    let reply = read(&mut io, &mut buf).await;
    assert_eq!(
        (
            &reply["type"],
            &reply["id"],
            &reply["host_check"]["checks"][0]["state"]
        ),
        (&json!("reply"), &json!(1), &json!("fail")),
        "{reply}"
    );

    send(&mut io, json!({"type": "terminals", "id": 2})).await;
    let error = read(&mut io, &mut buf).await;
    assert_eq!(
        (&error["type"], &error["id"], &error["code"]),
        (&json!("error"), &json!(2), &json!("backend")),
        "{error}"
    );
    assert!(
        error["message"]
            .as_str()
            .unwrap()
            .contains("hc is not installed"),
        "{error}"
    );
}
