//! The iOS Simulators nothing uses (ADR 0143): those whose runtime is gone,
//! and those a test or QA run made. simctl keeps no record of who made one,
//! so the name decides, and a name that says nothing keeps the Simulator.

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::time::Duration;

use muxa_protocol::v2::UnusedSimulator;
use serde::Deserialize;
use tokio::process::Command;

use crate::config::Config;

/// Creating or deleting one takes seconds; the first call after a boot more.
const LIMIT: Duration = Duration::from_secs(60);
/// A Simulator used this recently may belong to a run between two steps.
const RECENT: u64 = 86_400;
const XCODE: &str = "/Applications/Xcode.app/Contents/Developer";
const IOS: &str = "SimRuntime.iOS-";
/// Words in the names that test and QA scripts give.
const TEST_WORDS: [&str; 14] = [
    "qa",
    "test",
    "tests",
    "testing",
    "uitest",
    "uitests",
    "e2e",
    "smoke",
    "mock",
    "validation",
    "shot",
    "shots",
    "screenshot",
    "screenshots",
];
const APPLE_FAMILIES: [&str; 3] = ["iPhone", "iPad", "iPod"];

/// `xcrun simctl`, or a fake in tests.
pub struct Simctl(pub PathBuf);

impl Default for Simctl {
    fn default() -> Self {
        Simctl("xcrun".into())
    }
}

#[derive(Debug, Deserialize)]
struct Listing {
    #[serde(default)]
    devicetypes: Vec<DeviceType>,
    #[serde(default)]
    devices: BTreeMap<String, Vec<Device>>,
}

#[derive(Debug, Deserialize)]
struct DeviceType {
    name: String,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
struct Device {
    udid: String,
    name: String,
    state: String,
    #[serde(default)]
    is_available: bool,
    #[serde(default)]
    data_path: Option<PathBuf>,
    #[serde(default)]
    data_path_size: u64,
    #[serde(default)]
    log_path_size: u64,
    #[serde(default)]
    last_used_at: Option<String>,
}

/// What the rules look at beside the Simulator itself.
#[derive(Debug, Default)]
struct Uses {
    /// The text of the iOS QA configs, in lower case (ADR 0042).
    configs: String,
    /// Each process and its arguments, which never reach a log or the wire.
    processes: Vec<(u32, String)>,
    now: u64,
}

/// Every iOS Simulator, and whether it goes. The error says why the host
/// cannot tell; no Simulator goes then.
pub async fn find(simctl: &Simctl, config: &Config) -> Result<Vec<UnusedSimulator>, String> {
    let listing = simctl.list().await?;
    let uses = uses(config).await?;
    let types: Vec<String> = listing.devicetypes.into_iter().map(|t| t.name).collect();
    let mut out = Vec::new();
    for (runtime, devices) in listing.devices {
        let Some((_, version)) = runtime.split_once(IOS) else {
            continue;
        };
        for d in devices {
            let made = d.data_path.as_deref().and_then(made_at);
            let (remove, why) = judge(&d, made, &types, &uses);
            out.push(UnusedSimulator {
                bytes: d.data_path_size + d.log_path_size,
                udid: d.udid,
                name: d.name,
                runtime: format!("iOS {}", version.replace('-', ".")),
                available: d.is_available,
                remove,
                why,
            });
        }
    }
    Ok(out)
}

/// Deletes those of `plan` that still go now. One that fails stays in the
/// answer with why, and the others go on.
pub async fn remove(
    simctl: &Simctl,
    config: &Config,
    plan: Vec<UnusedSimulator>,
) -> Result<Vec<UnusedSimulator>, String> {
    let now = find(simctl, config).await?;
    let mut out = Vec::new();
    for mut s in plan {
        if s.remove {
            match now.iter().find(|n| n.udid == s.udid) {
                Some(n) if n.remove => {
                    if let Err(e) = simctl.delete(&s.udid).await {
                        s.remove = false;
                        s.why = format!("could not delete it: {e}");
                    }
                }
                Some(n) => {
                    s.remove = false;
                    s.why.clone_from(&n.why);
                }
                None => {
                    s.remove = false;
                    s.why = "it is gone already".into();
                }
            }
        }
        out.push(s);
    }
    Ok(out)
}

fn judge(d: &Device, made: Option<u64>, types: &[String], uses: &Uses) -> (bool, String) {
    let keep = |why: String| (false, why);
    let by_hand = format!("delete it with: xcrun simctl delete {}", d.udid);
    if d.state != "Shutdown" {
        return keep(format!("it is running ({})", d.state));
    }
    let udid = d.udid.to_lowercase();
    if uses.configs.contains(&udid) {
        return keep("an iOS QA config names it".into());
    }
    let by_name = format!("name={}", d.name);
    let user = uses
        .processes
        .iter()
        .find(|(_, args)| args.to_lowercase().contains(&udid) || args.contains(&by_name));
    if let Some((pid, _)) = user {
        return keep(format!("process {pid} uses it"));
    }
    let used = d.last_used_at.as_deref().map(|at| {
        // A time muxa cannot read counts as now.
        at.parse::<jiff::Timestamp>().map_or(uses.now, |t| {
            u64::try_from(t.as_second()).unwrap_or_default()
        })
    });
    if used
        .into_iter()
        .chain(made)
        .any(|at| uses.now.saturating_sub(at) < RECENT)
    {
        return keep("made or used in the last day".into());
    }
    let word = test_word(&d.name);
    if is_apple_name(&d.name, types, word.is_some()) {
        let gone = if d.is_available {
            ""
        } else {
            ", and its iOS version is not installed"
        };
        return keep(format!("it has an Apple default name{gone}; {by_hand}"));
    }
    if !d.is_available {
        return (true, "its iOS version is not installed".into());
    }
    match word {
        Some(w) => (
            true,
            format!("its name says a test or QA run made it ({w})"),
        ),
        None => keep(format!("its name does not say who made it; {by_hand}")),
    }
}

fn test_word(name: &str) -> Option<String> {
    name.split(|c: char| !c.is_alphanumeric())
        .map(str::to_lowercase)
        .find(|w| TEST_WORDS.contains(&w.as_str()))
}

/// The name of a device type, also without its `(M5)`; or, for a type this
/// Xcode no longer knows, a name that starts like one.
fn is_apple_name(name: &str, types: &[String], says_test: bool) -> bool {
    let base = |n: &str| n.split(" (").next().unwrap_or(n).trim().to_owned();
    let family = name.split_whitespace().next().unwrap_or_default();
    types.iter().any(|t| base(t) == base(name)) || (!says_test && APPLE_FAMILIES.contains(&family))
}

/// When the Simulator's folder was made, in Unix seconds.
fn made_at(data: &Path) -> Option<u64> {
    let made = std::fs::metadata(data.parent()?).ok()?.created().ok()?;
    Some(made.duration_since(std::time::UNIX_EPOCH).ok()?.as_secs())
}

async fn uses(config: &Config) -> Result<Uses, String> {
    let config = config.clone();
    tokio::task::spawn_blocking(move || {
        Ok(Uses {
            configs: qa_configs(&config)?,
            processes: processes()?,
            now: crate::records::now(),
        })
    })
    .await
    .map_err(|e| e.to_string())?
}

/// The shared Simulators of `docs/ios-qa.md`: every config a run may use.
/// Blocking.
fn qa_configs(config: &Config) -> Result<String, String> {
    let mut files: Vec<PathBuf> = Vec::new();
    for ws in config.load_workspaces()?.all() {
        let repos = ws.repo_list();
        files.extend(repos.iter().map(|r| r.join(".ios-qa.local.json")));
    }
    files.extend(std::env::var_os("IOS_QA_CONFIG").map(PathBuf::from));
    let base = std::env::var_os("XDG_CONFIG_HOME")
        .map(PathBuf::from)
        .or_else(|| config.home.as_ref().map(|h| h.join(".config")));
    files.extend(base.map(|b| b.join("ios-qa/config.json")));
    let mut text = String::new();
    for file in files {
        match std::fs::read_to_string(&file) {
            Ok(t) => text.push_str(&t.to_lowercase()),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
            Err(e) => return Err(format!("cannot read {}: {e}", file.display())),
        }
    }
    Ok(text)
}

/// Blocking.
fn processes() -> Result<Vec<(u32, String)>, String> {
    let out = std::process::Command::new("ps")
        .args(["-A", "-ww", "-o", "pid=,args="])
        .stdin(std::process::Stdio::null())
        .output()
        .map_err(|e| format!("cannot run ps: {e}"))?;
    if !out.status.success() {
        return Err(format!("ps exited with {}", out.status));
    }
    Ok(String::from_utf8_lossy(&out.stdout)
        .lines()
        .filter_map(|l| {
            let (pid, args) = l.trim_start().split_once(' ')?;
            Some((pid.parse().ok()?, args.to_owned()))
        })
        .collect())
}

impl Simctl {
    async fn list(&self) -> Result<Listing, String> {
        let text = self.run(&["simctl", "list", "-j"]).await.map_err(|e| {
            format!("this host has no iOS Simulators muxa can list; Xcode is needed ({e})")
        })?;
        serde_json::from_slice(&text).map_err(|e| format!("cannot read simctl's list: {e}"))
    }

    async fn delete(&self, udid: &str) -> Result<(), String> {
        // simctl also takes `all` and `unavailable` here.
        let is_id = udid.len() == 36 && udid.chars().all(|c| c.is_ascii_hexdigit() || c == '-');
        if !is_id {
            return Err(format!("{udid:?} is not a Simulator's id"));
        }
        self.run(&["simctl", "delete", udid]).await.map(drop)
    }

    /// With the chosen developer tools, else with Xcode in its usual place:
    /// the Command Line Tools alone have no simctl.
    async fn run(&self, args: &[&str]) -> Result<Vec<u8>, String> {
        match self.run_with(args, None).await {
            Err(_) if Path::new(XCODE).is_dir() => self.run_with(args, Some(XCODE)).await,
            other => other,
        }
    }

    async fn run_with(&self, args: &[&str], tools: Option<&str>) -> Result<Vec<u8>, String> {
        let mut cmd = Command::new(&self.0);
        cmd.args(args)
            .stdin(std::process::Stdio::null())
            .kill_on_drop(true);
        if let Some(dir) = tools {
            cmd.env("DEVELOPER_DIR", dir);
        }
        let out = tokio::time::timeout(LIMIT, cmd.output())
            .await
            .map_err(|_| format!("simctl did not finish in {} seconds", LIMIT.as_secs()))?
            .map_err(|e| format!("cannot run xcrun: {e}"))?;
        if out.status.success() {
            return Ok(out.stdout);
        }
        Err(super::git::last_line(&out.stderr)
            .unwrap_or_else(|| format!("simctl exited with {}", out.status)))
    }
}

#[cfg(test)]
#[path = "simulators_tests.rs"]
pub(crate) mod tests;
