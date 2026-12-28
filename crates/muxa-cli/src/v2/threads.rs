//! The Thread and Workspace Bot commands (ADRs 0123 to 0126).

use serde_json::{Value, json};

use super::client::State;
use super::{Conn, file_data, open};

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
        /// Closes Tasks that work or hold work too (ADR 0131).
        force: bool,
    },
    Reopen {
        thread: String,
    },
    /// ADR 0126: to another Project, or to none.
    Move {
        thread: String,
        project: Option<String>,
    },
    /// ADR 0125: the plan as `revision` shows it.
    ApprovePlan {
        thread: String,
        revision: u32,
    },
    StopPlan {
        thread: String,
    },
    /// ADR 0132: a file of the Thread's outputs.
    Output {
        thread: String,
        terminal: String,
        path: String,
    },
    /// ADR 0132.
    TaskMessage {
        terminal: String,
        text: String,
    },
    Message {
        workspace: String,
        text: String,
        thread: Option<String>,
        project: Option<String>,
        images: Vec<String>,
    },
    /// ADR 0128.
    File {
        text: String,
        images: Vec<String>,
    },
    Filings {
        json: bool,
    },
    FilingSend {
        filing: String,
        workspace: String,
        project: Option<String>,
    },
    FilingDrop {
        filing: String,
    },
    Bots {
        json: bool,
    },
    /// ADR 0141.
    Read {
        workspace: String,
        thread: Option<String>,
        project: Option<String>,
    },
    /// ADR 0127.
    Stats {
        json: bool,
    },
}

/// `m7  choose  Acme / Shop app, Home  why`: where a message went or may go.
fn filing(f: &Value) -> String {
    let place = |p: &Value| {
        let workspace = p["workspace"].as_str().unwrap_or("?");
        match p["project"].as_str() {
            Some(project) => format!("{workspace} / {project}"),
            None => workspace.to_owned(),
        }
    };
    let choices = f["choices"].as_array().into_iter().flatten();
    let places: Vec<String> = f
        .get("place")
        .into_iter()
        .chain(choices)
        .map(place)
        .collect();
    let text = |key: &str| f[key].as_str().unwrap_or_default().to_owned();
    let row = [text("id"), text("state"), places.join(", "), text("error")];
    row.join("  ").trim_end().to_owned()
}

/// Gives the host each file (ADR 0134, 0136) and names them in `msg`.
async fn keep_images(c: &mut Conn, files: &[String], msg: &mut Value) -> Result<(), String> {
    if files.is_empty() {
        return Ok(());
    }
    let mut kept = Vec::new();
    for file in files {
        let (name, data) = file_data(file)?;
        let reply = c
            .request(json!({"type": "message-image", "name": name, "data": data}))
            .await?;
        kept.push(reply["image"].clone());
    }
    msg["images"] = kept.into();
    Ok(())
}

/// The period `stats` prints.
const STATS_DAYS: u32 = 30;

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
                for line in plan(&reply["thread"]["plan"]) {
                    println!("{line}");
                }
                for e in reply["log"].as_array().into_iter().flatten() {
                    let text = e["text"].as_str().unwrap_or_default();
                    println!("{}: {text}", e["kind"].as_str().unwrap_or_default());
                }
                for o in reply["outputs"].as_array().into_iter().flatten() {
                    let terminal = o["terminal"].as_str().unwrap_or_default();
                    for f in o["files"].as_array().into_iter().flatten() {
                        println!("output: {terminal} {}", f.as_str().unwrap_or_default());
                    }
                    for l in o["links"].as_array().into_iter().flatten() {
                        println!("output: {}", l["url"].as_str().unwrap_or_default());
                    }
                }
            }
        }
        Cmd::Done { thread, force } => {
            let worktree = if force { "force" } else { "remove" };
            c.request(json!({"type": "thread-done", "thread": thread, "done": true, "worktree": worktree}))
                .await?;
            println!("done {thread}");
        }
        Cmd::Reopen { thread } => {
            c.request(json!({"type": "thread-done", "thread": thread, "done": false}))
                .await?;
            println!("reopened {thread}");
        }
        Cmd::Move { thread, project } => {
            let msg = json!({"type": "thread-project", "thread": thread, "project": project});
            c.request(msg).await?;
            println!("moved {thread}");
        }
        Cmd::ApprovePlan { thread, revision } => {
            c.request(json!({"type": "plan-approve", "thread": thread, "revision": revision}))
                .await?;
            println!("approved {thread}");
        }
        Cmd::StopPlan { thread } => {
            c.request(json!({"type": "plan-stop", "thread": thread}))
                .await?;
            println!("stopped {thread}");
        }
        Cmd::Output {
            thread,
            terminal,
            path,
        } => {
            let msg = json!({"type": "thread-output", "thread": thread, "terminal": terminal, "path": path});
            let content = &c.request(msg).await?["content"];
            match (content["text"].as_str(), content["data"].as_str()) {
                (Some(text), _) => print!("{text}"),
                (None, Some(data)) => println!("{path}: {} bytes in base64", data.len()),
                (None, None) => println!("{path}: a binary file"),
            }
        }
        Cmd::TaskMessage { terminal, text } => {
            let msg = json!({"type": "task-message", "terminal": terminal, "text": text});
            let reply = c.request(msg).await?;
            println!("sent {}", reply["terminal"]["id"].as_str().unwrap_or("?"));
        }
        Cmd::Message {
            workspace,
            text,
            thread,
            project,
            images,
        } => {
            let mut msg =
                json!({"type": "workspace-message", "workspace": workspace, "text": text});
            keep_images(&mut c, &images, &mut msg).await?;
            if let Some(t) = thread {
                msg["thread"] = json!(t);
            }
            if let Some(p) = project {
                msg["project"] = json!(p);
            }
            let reply = c.request(msg).await?;
            println!("sent {}", reply["terminal"]["id"].as_str().unwrap_or("?"));
        }
        Cmd::File { text, images } => {
            let mut msg = json!({"type": "message-file", "text": text});
            keep_images(&mut c, &images, &mut msg).await?;
            let reply = c.request(msg).await?;
            println!("{}", filing(&reply["filing"]));
        }
        Cmd::Filings { json } => {
            let reply = c.request(json!({"type": "filings"})).await?;
            if json {
                println!("{}", reply["filings"]);
            } else {
                for f in reply["filings"].as_array().into_iter().flatten() {
                    println!("{}", filing(f));
                }
            }
        }
        Cmd::FilingSend {
            filing: id,
            workspace,
            project,
        } => {
            let mut msg = json!({"type": "filing-send", "filing": id, "workspace": workspace});
            if let Some(p) = project {
                msg["project"] = json!(p);
            }
            println!("{}", filing(&c.request(msg).await?["filing"]));
        }
        Cmd::FilingDrop { filing } => {
            c.request(json!({"type": "filing-drop", "filing": filing}))
                .await?;
            println!("forgot {filing}");
        }
        Cmd::Stats { json } => {
            let msg = json!({"type": "stats", "days": STATS_DAYS});
            let reply = c.request(msg).await?;
            if json {
                println!("{}", reply["stats"]);
            } else {
                println!("{}", stats(&reply["stats"]));
            }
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
                for t in b["talks"].as_array().into_iter().flatten() {
                    println!("{}", talk(b, t));
                }
            }
        }
        Cmd::Read {
            workspace,
            thread,
            project,
        } => {
            let msg = json!({"type": "workspace-read", "workspace": workspace,
                             "thread": thread, "project": project});
            c.request(msg).await?;
            println!("read {workspace}");
        }
    }
    Ok(())
}

/// Where the user's last message from one place stands, as a row of [`action`].
fn talk(bot: &Value, t: &Value) -> String {
    let text = |v: &Value| v.as_str().unwrap_or_default().to_owned();
    let place = [&t["thread"], &t["project"]].into_iter().map(text);
    let place = place.collect::<String>();
    let (workspace, state) = (text(&bot["workspace"]), text(&t["state"]));
    format!("{workspace}\ttalk\t{place}\t{state}")
}

fn stats(s: &Value) -> String {
    let n = |key: &str| s[key].as_u64().unwrap_or(0);
    let share = |part: u64, of: u64| match (part * 100).checked_div(of) {
        Some(percent) => format!("{part} of {of} ({percent}%)"),
        None => "none yet".to_owned(),
    };
    let (tasks, threads) = (n("tasks"), n("threads"));
    let each = match threads {
        0 => "none yet".to_owned(),
        _ => format!("{:.1}", n("interventions") as f64 / threads as f64),
    };
    format!(
        "last {} days\nTasks finished without Focus\t{}\nTasks started by the Bot\t{}\n\
         times you stepped in, for each done Thread\t{each}",
        n("days"),
        share(n("unopened"), tasks),
        share(n("by_bot"), tasks),
    )
}

fn action(bot: &Value, a: &Value) -> String {
    let text = |v: &Value| v.as_str().unwrap_or_default().to_owned();
    let result = a["error"]
        .as_str()
        .map_or_else(|| text(&a["terminal"]), |e| format!("refused: {e}"));
    let (workspace, kind, title) = (text(&bot["workspace"]), text(&a["kind"]), text(&a["title"]));
    format!("{workspace}\t{kind}\t{title}\t{result}")
}

fn plan(p: &Value) -> Vec<String> {
    let Some(steps) = p["steps"].as_array() else {
        return Vec::new();
    };
    let text = |v: &Value| v.as_str().unwrap_or_default().to_owned();
    let head = format!(
        "plan revision {}: {} {}",
        p["revision"],
        text(&p["state"]),
        text(&p["why"])
    );
    let steps = steps.iter().map(|s| {
        let (id, state, title) = (text(&s["id"]), text(&s["state"]), text(&s["title"]));
        // The user approves the agent with the step.
        let on = s["agent"].as_str().map(|a| format!("\ton {a}"));
        format!("  {id}\t{state}\t{title}{}", on.unwrap_or_default())
    });
    std::iter::once(head.trim_end().to_owned())
        .chain(steps)
        .collect()
}

fn row(t: &Value) -> String {
    let tasks = t["tasks"].as_array().map_or(0, Vec::len);
    let state = if t["done"] == true { "done" } else { "open" };
    let on = t["agent"].as_str().map(|a| format!("\ton {a}"));
    format!(
        "{}\t{state}\t{tasks}\t{}{}",
        t["id"].as_str().unwrap_or("?"),
        t["title"].as_str().unwrap_or_default(),
        on.unwrap_or_default()
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_thread_shows_the_agent_the_user_picked() {
        let mut t = json!({"id": "th1", "title": "Login", "tasks": []});
        assert_eq!(row(&t), "th1\topen\t0\tLogin");
        t["agent"] = json!("codex");
        assert_eq!(row(&t), "th1\topen\t0\tLogin\ton codex");
    }

    #[test]
    fn a_talk_names_its_place() {
        let bot = json!({"workspace": "app"});
        let row = |t: Value| talk(&bot, &t);
        assert_eq!(
            row(json!({"project": "Shop", "state": "working"})),
            "app\ttalk\tShop\tworking"
        );
        assert_eq!(
            row(json!({"thread": "th1", "state": "unread"})),
            "app\ttalk\tth1\tunread"
        );
        assert_eq!(row(json!({"state": "queued"})), "app\ttalk\t\tqueued");
    }

    #[test]
    fn stats_are_shares() {
        let s = json!({"days": 30, "tasks": 4, "unopened": 3, "by_bot": 1, "threads": 2, "interventions": 5});
        let text = stats(&s);
        assert!(text.contains("without Focus\t3 of 4 (75%)"), "{text}");
        assert!(text.ends_with("\t2.5"), "{text}");
        assert!(stats(&json!({"days": 30})).contains("none yet"));
    }
}
