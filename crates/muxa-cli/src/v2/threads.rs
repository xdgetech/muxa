//! The Thread commands (ADR 0123).

use serde_json::{Value, json};

use super::client::State;
use super::open;

#[derive(Debug, PartialEq, Eq)]
pub enum Cmd {
    List { json: bool },
    Show { thread: String, json: bool },
    Done { thread: String, done: bool },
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
    }
    Ok(())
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
