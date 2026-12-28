//! `disk` and `disk clean` (ADR 0102 §5): the host's Task places, other
//! worktrees and build folders, and their removal; and `disk clean --unused
//! --simulators` (ADR 0142). A dry run unless `--yes`.

use serde_json::{Value, json};

use super::client::State;
use super::open;

#[derive(Debug, PartialEq, Eq)]
pub enum Disk {
    Report {
        json: bool,
    },
    Clean {
        paths: Vec<String>,
        yes: bool,
        force: bool,
        json: bool,
    },
    Unused {
        worktrees: bool,
        simulators: bool,
        yes: bool,
        force: bool,
        json: bool,
    },
}

/// The request for `d`. Pure.
pub fn request(d: &Disk) -> Value {
    match d {
        Disk::Report { .. } => json!({"type": "disk"}),
        Disk::Clean {
            paths, yes, force, ..
        } => json!({"type": "disk-clean", "paths": paths, "force": force, "dry_run": !yes}),
        // A type of its own: an older host refuses it, where it would ignore
        // a new field of `disk-clean` and remove other rows.
        Disk::Unused {
            worktrees,
            simulators,
            yes,
            force,
            ..
        } => json!({"type": "disk-unused", "worktrees": worktrees, "simulators": simulators,
                    "force": force, "dry_run": !yes}),
    }
}

pub async fn run(bridge: &str, d: &Disk) -> Result<(), String> {
    let (mut c, _child) = open(bridge, State::default()).await?;
    let reply = c.request(request(d)).await.map_err(|e| refused(d, e))?;
    match d {
        Disk::Report { json: true } => println!("{}", reply["rows"]),
        Disk::Report { json: false } => {
            let rows = reply["rows"].as_array().cloned().unwrap_or_default();
            for r in &rows {
                println!("{}", row(r));
            }
            println!("{}", total(&rows));
        }
        Disk::Clean { json: true, .. } => println!("{reply}"),
        Disk::Clean { json: false, .. } => print!("{}", cleaned(&reply)),
        Disk::Unused { json: true, .. } => println!("{reply}"),
        Disk::Unused { json: false, .. } => print!("{}", unused(&reply, d)),
    }
    Ok(())
}

fn refused(d: &Disk, e: String) -> String {
    if matches!(d, Disk::Unused { .. }) && e.contains("unknown variant") {
        return "this host's muxa-bridge does not know --unused and --simulators yet. \
                Nothing was removed. Update muxa on the host, then try again"
            .into();
    }
    e
}

/// The answer of `disk-unused`: what goes, what stays and why, and the
/// totals. Pure.
fn unused(reply: &Value, d: &Disk) -> String {
    let dry = reply["dry_run"].as_bool().unwrap_or(true);
    let goes = if dry { "would remove" } else { "removed" };
    let (mut out, mut freed) = (String::new(), 0);
    let mut counts = Vec::new();
    let mut section = |title: &str, rows: &[Value], line: fn(&Value) -> (u64, String)| {
        if rows.is_empty() {
            return;
        }
        out.push_str(&format!("{title}\n"));
        let mut gone = 0;
        // What goes comes first; the host's order stays inside each part.
        for remove in [true, false] {
            for r in rows
                .iter()
                .filter(|r| (r["remove"].as_bool() == Some(true)) == remove)
            {
                let (bytes, text) = line(r);
                if remove {
                    gone += 1;
                    freed += bytes;
                }
                let verb = if remove { goes } else { "kept" };
                let bytes = (bytes > 0).then_some(bytes);
                out.push_str(&format!("  {verb:<12} {:>6}  {text}\n", size(bytes)));
            }
        }
        counts.push(format!("{gone} of {} {}", rows.len(), title.to_lowercase()));
    };
    let list = |key: &str| reply[key].as_array().cloned().unwrap_or_default();
    section("Worktrees", &list("worktrees"), worktree_line);
    section("Simulators", &list("simulators"), simulator_line);
    if let Some(why) = reply["simulators_off"].as_str() {
        out.push_str(&format!("Simulators: none looked at. {why}\n"));
    }
    let what = if counts.is_empty() {
        "nothing".to_owned()
    } else {
        counts.join(", ")
    };
    out.push_str(&format!("{goes} {what}: {}\n", size(Some(freed))));
    if dry {
        out.push_str(&format!(
            "Dry run: nothing changed. Remove them with: {}\n",
            command(d)
        ));
    } else if freed > 0 {
        out.push_str("The host deletes the files in the background; the space comes back soon.\n");
    }
    out
}

fn worktree_line(r: &Value) -> (u64, String) {
    let bytes = r["bytes"].as_u64().unwrap_or(0) + r["build_bytes"].as_u64().unwrap_or(0);
    let mut text = r["path"].as_str().unwrap_or("?").to_owned();
    if let Some(l) = r["losses"].as_object() {
        let n = |key: &str| l.get(key).and_then(Value::as_u64).unwrap_or(0);
        let verb = if r["remove"].as_bool() == Some(true) {
            "loses"
        } else {
            "holds"
        };
        text.push_str(&format!("\n{:23}{verb} {} files", "", n("files")));
        if n("deleted") > 0 {
            let deleted = n("deleted");
            text.push_str(&format!(" ({deleted} more only deleted, still in git)"));
        }
        text.push_str(&format!("; {} commits not pushed", n("commits")));
        if let Some(branch) = r["branch"].as_str().filter(|_| verb == "loses") {
            text.push_str(&format!("; branch {branch} stays"));
        }
    }
    if let Some(why) = r["why"].as_str() {
        text.push_str(&format!("\n{:23}{why}", ""));
    }
    (bytes, text)
}

fn simulator_line(r: &Value) -> (u64, String) {
    let s = |key: &str| r[key].as_str().unwrap_or("?");
    let text = format!("{} ({}): {}", s("name"), s("runtime"), s("why"));
    (r["bytes"].as_u64().unwrap_or(0), text)
}

/// The command that does what the dry run `d` showed.
fn command(d: &Disk) -> String {
    let mut out = "muxa-cli disk clean".to_owned();
    if let Disk::Unused {
        worktrees,
        simulators,
        force,
        ..
    } = d
    {
        for (on, flag) in [
            (worktrees, " --unused"),
            (simulators, " --simulators"),
            (force, " --force"),
        ] {
            if *on {
                out.push_str(flag);
            }
        }
    }
    out + " --yes"
}

/// One line per row: size, build size, kind, state, path. Pure.
fn row(r: &Value) -> String {
    let state = match (r["held"].as_str(), r["cleanable"].as_bool()) {
        (Some(h), _) => format!("held ({h})"),
        (None, Some(true)) => "cleanable".to_owned(),
        _ => match (r["clean"].as_bool(), r["merged"].as_bool()) {
            (Some(false), _) => "uncommitted".to_owned(),
            (_, Some(false)) => "unmerged".to_owned(),
            _ => "kept".to_owned(),
        },
    };
    // A Task folder always has the same reason.
    let why = r["why"]
        .as_str()
        .filter(|_| r["kind"] != "task-folder")
        .map(|w| format!("  ({w})"))
        .unwrap_or_default();
    format!(
        "{:>8} {:>8}  {:<15} {:<12} {}{why}",
        size(r["bytes"].as_u64()),
        size(r["build_bytes"].as_u64()),
        r["kind"].as_str().unwrap_or("?"),
        state,
        r["path"].as_str().unwrap_or("?"),
    )
}

fn total(rows: &[Value]) -> String {
    let sum = |key: &str, only: bool| -> u64 {
        rows.iter()
            .filter(|r| !only || r["cleanable"].as_bool() == Some(true))
            .map(|r| r[key].as_u64().unwrap_or(0) + r["build_bytes"].as_u64().unwrap_or(0))
            .sum()
    };
    format!(
        "{} in {} rows; {} cleanable. Remove with: muxa-cli disk clean --yes",
        size(Some(sum("bytes", false))),
        rows.len(),
        size(Some(sum("bytes", true))),
    )
}

fn cleaned(reply: &Value) -> String {
    let dry = reply["dry_run"].as_bool().unwrap_or(true);
    let verb = if dry { "would remove" } else { "removed" };
    let mut out = String::new();
    for p in reply["removed"].as_array().into_iter().flatten() {
        out.push_str(&format!("{verb} {}\n", p.as_str().unwrap_or("?")));
    }
    for k in reply["kept"].as_array().into_iter().flatten() {
        out.push_str(&format!(
            "kept {}: {}\n",
            k["path"].as_str().unwrap_or("?"),
            k["why"].as_str().unwrap_or("?")
        ));
    }
    if dry {
        out.push_str("Dry run: nothing changed. Add --yes to remove.\n");
    }
    out
}

/// Bytes as `1.2G`, `340M`, `12K`. Pure.
fn size(bytes: Option<u64>) -> String {
    let Some(b) = bytes else { return "-".into() };
    const UNITS: [(u64, &str); 3] = [(1 << 30, "G"), (1 << 20, "M"), (1 << 10, "K")];
    for (scale, unit) in UNITS {
        if b >= scale {
            let n = b as f64 / scale as f64;
            return if n < 10.0 {
                format!("{n:.1}{unit}")
            } else {
                format!("{n:.0}{unit}")
            };
        }
    }
    format!("{b}B")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn clean_is_a_dry_run_until_yes() {
        let dry = Disk::Clean {
            paths: vec![],
            yes: false,
            force: false,
            json: false,
        };
        assert_eq!(
            request(&dry),
            json!({"type": "disk-clean", "paths": [], "force": false, "dry_run": true})
        );
        let real = Disk::Clean {
            paths: vec!["/w/r-x".into()],
            yes: true,
            force: true,
            json: false,
        };
        assert_eq!(
            request(&real),
            json!({"type": "disk-clean", "paths": ["/w/r-x"], "force": true, "dry_run": false})
        );
    }

    fn all(yes: bool, force: bool) -> Disk {
        Disk::Unused {
            worktrees: true,
            simulators: true,
            yes,
            force,
            json: false,
        }
    }

    #[test]
    fn unused_is_a_request_of_its_own_that_an_older_host_refuses() {
        assert_eq!(
            request(&all(false, false)),
            json!({"type": "disk-unused", "worktrees": true, "simulators": true,
                   "force": false, "dry_run": true})
        );
        assert_eq!(request(&all(true, true))["dry_run"], false);
        let old = "bad message: unknown variant `disk-unused`, expected one of `hello`".to_owned();
        assert!(refused(&all(true, true), old).contains("Nothing was removed. Update muxa"));
    }

    #[test]
    fn unused_says_what_goes_what_it_loses_and_what_stays() {
        let reply = json!({"dry_run": true,
            "worktrees": [
                {"path": "/w/held", "bytes": 1024, "remove": false, "why": "a paused Task works there"},
                {"path": "/w/r-x", "branch": "x", "bytes": 2_u64 << 30, "build_bytes": 1_u64 << 30, "remove": true,
                 "losses": {"files": 2, "deleted": 651, "commits": 3}}],
            "simulators": [
                {"udid": "U", "name": "App-QA-1", "runtime": "iOS 27.2", "bytes": 1 << 30, "remove": true, "why": "its name says so"}]});
        let text = unused(&reply, &all(false, true));
        assert_eq!(
            text,
            "Worktrees\n  \
             would remove   3.0G  /w/r-x\n                       \
             loses 2 files (651 more only deleted, still in git); 3 commits not pushed; branch x stays\n  \
             kept           1.0K  /w/held\n                       \
             a paused Task works there\n\
             Simulators\n  \
             would remove   1.0G  App-QA-1 (iOS 27.2): its name says so\n\
             would remove 1 of 2 worktrees, 1 of 1 simulators: 4.0G\n\
             Dry run: nothing changed. Remove them with: \
             muxa-cli disk clean --unused --simulators --force --yes\n"
        );
        let off = json!({"dry_run": false, "worktrees": [], "simulators": [],
                         "simulators_off": "Xcode is needed"});
        assert_eq!(
            unused(&off, &all(true, false)),
            "Simulators: none looked at. Xcode is needed\nremoved nothing: 0B\n"
        );
    }

    #[test]
    fn rows_and_sizes_read_well() {
        assert_eq!(size(Some(3 << 30)), "3.0G");
        assert_eq!(size(Some(340 << 20)), "340M");
        assert_eq!(size(None), "-");
        let r = json!({"path": "/w/.worktrees/r-x", "kind": "task-worktree", "bytes": 2048,
                       "clean": true, "merged": false, "cleanable": false});
        assert_eq!(
            row(&r),
            "    2.0K        -  task-worktree   unmerged     /w/.worktrees/r-x"
        );
        let out = cleaned(
            &json!({"dry_run": true, "removed": ["/a"], "kept": [{"path": "/b", "why": "held"}]}),
        );
        assert!(out.starts_with("would remove /a\nkept /b: held\nDry run"));
    }
}
