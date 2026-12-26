//! The Thread and Workspace Bot commands (ADRs 0123, 0124).

use serde_json::{Value, json};

use super::client::State;
use super::open;

#[derive(Debug, PartialEq, Eq)]
pub enum Cmd {
    List {
        json: bool,
    },
    Show {
        thread: String,
        json: bool,
    },
    Done {
        thread: String,
        done: bool,
    },
    Message {
        workspace: String,
        text: String,
        thread: Option<String>,
    },
    Bots {
        json: bool,
    },
}

pub async fn run(bridge: &str, cmd: Cmd) -> Result<(), String> {
    let (mut c, _child) = open(bridge, State::default()).await?;
    match cmd {
        Cmd::List { json } => {
            let reply = c.request(json!({"type": "threads"})).await?;
            if json {
                println!("{}", reply["threads"]);
            } else {
                for t in reply["threads"].as_array().into_iter().flatten() {
                    println!("{}", row(t));
                }
            }
        }
        Cmd::Show { thread, json } => {
            let reply = c
                .request(json!({"type": "thread", "thread": thread}))
                .await?;
            if json {
                println!("{reply}");
            } else {
                println!("{}", row(&reply["thread"]));
                for e in reply["log"].as_array().into_iter().flatten() {
                    let text = e["text"].as_str().unwrap_or_default();
                    println!("{}: {text}", e["kind"].as_str().unwrap_or_default());
                }
            }
        }
        Cmd::Done { thread, done } => {
            c.request(json!({"type": "thread-done", "thread": thread, "done": done}))
                .await?;
            println!("{} {thread}", if done { "done" } else { "reopened" });
        }
        Cmd::Message {
            workspace,
            text,
            thread,
        } => {
            let mut msg =
                json!({"type": "workspace-message", "workspace": workspace, "text": text});
            if let Some(t) = thread {
                msg["thread"] = json!(t);
            }
            let reply = c.request(msg).await?;
            println!("sent {}", reply["terminal"]["id"].as_str().unwrap_or("?"));
        }
        Cmd::Bots { json } => {
            let reply = c.request(json!({"type": "workspace-bots"})).await?;
            if json {
                println!("{}", reply["bots"]);
                return Ok(());
            }
            for b in reply["bots"].as_array().into_iter().flatten() {
                for a in b["actions"].as_array().into_iter().flatten() {
                    println!("{}", action(b, a));
                }
            }
        }
    }
    Ok(())
}

fn action(bot: &Value, a: &Value) -> String {
    let text = |v: &Value| v.as_str().unwrap_or_default().to_owned();
    let result = a["error"]
        .as_str()
        .map_or_else(|| text(&a["terminal"]), |e| format!("refused: {e}"));
    let (workspace, kind, title) = (text(&bot["workspace"]), text(&a["kind"]), text(&a["title"]));
    format!("{workspace}\t{kind}\t{title}\t{result}")
}

fn row(t: &Value) -> String {
    let tasks = t["tasks"].as_array().map_or(0, Vec::len);
    let state = if t["done"] == true { "done" } else { "open" };
    format!(
        "{}\t{state}\t{tasks}\t{}",
        t["id"].as_str().unwrap_or("?"),
        t["title"].as_str().unwrap_or_default()
    )
}
