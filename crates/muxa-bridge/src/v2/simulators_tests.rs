use std::os::unix::fs::PermissionsExt;

use super::*;
use crate::v2::adopt::tests::temp;

const OLD: &str = "2026-01-01T00:00:00Z";

/// A Simulator with an id that ends in `n`.
fn sim(n: u32, name: &str, state: &str, available: bool, used: &str) -> serde_json::Value {
    serde_json::json!({
        "udid": udid(n), "name": name, "state": state, "isAvailable": available,
        "dataPathSize": 1000, "logPathSize": 24, "lastUsedAt": used,
    })
}

pub(crate) fn udid(n: u32) -> String {
    format!("7E57DEAD-0000-4000-8000-{n:012}")
}

/// A fake `xcrun` that lists `devices`, and logs what it deletes. It fails
/// to delete [`udid`] 9.
pub(crate) fn fake(root: &Path, devices: serde_json::Value) -> Simctl {
    let list = root.join("list.json");
    let listing = serde_json::json!({
        "devicetypes": [{"name": "iPhone 17e"}, {"name": "iPad Pro 11-inch (M5) (16GB)"}],
        "devices": devices,
    });
    std::fs::write(&list, listing.to_string()).unwrap();
    let program = root.join("xcrun");
    let script = format!(
        "#!/bin/sh\n\
         case \"$1 $2\" in\n\
         'simctl list') cat '{list}';;\n\
         'simctl delete') case \"$3\" in *9) echo 'Unable to delete' >&2; exit 1;; esac; echo \"$3\" >> '{root}/deleted';;\n\
         *) exit 2;;\n\
         esac\n",
        list = list.display(),
        root = root.display()
    );
    std::fs::write(&program, script).unwrap();
    std::fs::set_permissions(&program, std::fs::Permissions::from_mode(0o755)).unwrap();
    Simctl(program)
}

pub(crate) fn deleted(root: &Path) -> Vec<String> {
    let text = std::fs::read_to_string(root.join("deleted")).unwrap_or_default();
    text.lines().map(str::to_owned).collect()
}

fn config(root: &Path) -> Config {
    let file = root.join("workspaces.toml");
    let text = format!(
        "[[workspace]]\nname = \"w\"\nroot = \"{}\"\n",
        root.display()
    );
    std::fs::write(&file, text).unwrap();
    Config {
        state_dir: Some(root.join("state")),
        workspaces: Some(file),
        home: None,
    }
}

#[tokio::test]
async fn only_unusable_and_test_simulators_that_nothing_uses_go() {
    let root = temp("simulators");
    let config = config(&root);
    let now = jiff::Timestamp::now().to_string();
    let simctl = fake(
        &root,
        serde_json::json!({
            "com.apple.CoreSimulator.SimRuntime.iOS-27-0": [
                sim(1, "design-ipad iPhone 17", "Shutdown", false, OLD),
                sim(2, "iPhone 17e", "Shutdown", false, OLD),
            ],
            "com.apple.CoreSimulator.SimRuntime.iOS-27-2": [
                sim(3, "App-QA-1f", "Shutdown", true, OLD),
                sim(4, "App-QA-booted", "Booted", true, OLD),
                sim(5, "App-QA-today", "Shutdown", true, &now),
                sim(6, "iPad Pro 11-inch (M5)", "Shutdown", true, OLD),
                sim(7, "My phone", "Shutdown", true, OLD),
                sim(8, "App shots iphone-6.9 1", "Shutdown", true, OLD),
                sim(9, "App smoke", "Shutdown", true, OLD),
            ],
            "com.apple.CoreSimulator.SimRuntime.watchOS-13-0": [
                sim(10, "Watch QA", "Shutdown", false, OLD),
            ],
        }),
    );
    let plan = find(&simctl, &config).await.unwrap();
    let goes: Vec<&str> = plan
        .iter()
        .filter(|s| s.remove)
        .map(|s| s.name.as_str())
        .collect();
    assert_eq!(
        goes,
        [
            "design-ipad iPhone 17",
            "App-QA-1f",
            "App shots iphone-6.9 1",
            "App smoke"
        ]
    );
    let why = |n: u32| {
        let s = plan.iter().find(|s| s.udid == udid(n)).unwrap();
        s.why.clone()
    };
    assert!(why(2).contains("Apple default name") && why(2).contains("not installed"));
    assert!(why(4).contains("running"));
    assert!(why(5).contains("last day"));
    assert!(why(6).contains("Apple default name"));
    assert!(why(7).contains(&format!("simctl delete {}", udid(7))));
    assert!(deleted(&root).is_empty(), "a list deletes nothing");
    assert_eq!(plan[0].bytes, 1024);
    assert_eq!(plan[0].runtime, "iOS 27.0");

    let done = remove(&simctl, &config, plan).await.unwrap();
    assert_eq!(deleted(&root), [udid(1), udid(3), udid(8)]);
    let failed = done.iter().find(|s| s.udid == udid(9)).unwrap();
    assert!(!failed.remove && failed.why.contains("Unable to delete"));
}

#[tokio::test]
async fn a_shared_qa_simulator_and_one_a_process_names_stay() {
    let root = temp("simulators-used");
    let config = config(&root);
    let main = root.join("r");
    crate::v2::adopt::tests::repo(&main);
    let role = serde_json::json!({"devices": {"iphone": {"udid": udid(1)}}});
    std::fs::write(main.join(".ios-qa.local.json"), role.to_string()).unwrap();
    let mut user = std::process::Command::new("sh")
        .args(["-c", "sleep 60; :", &format!("id={}", udid(22))])
        .spawn()
        .unwrap();
    let simctl = fake(
        &root,
        serde_json::json!({"com.apple.CoreSimulator.SimRuntime.iOS-27-2": [
            sim(1, "Shared QA", "Shutdown", true, OLD),
            sim(22, "Running QA", "Shutdown", true, OLD),
        ]}),
    );
    let found = find(&simctl, &config).await;
    user.kill().unwrap();
    user.wait().unwrap();
    let found = found.unwrap();
    assert!(found.iter().all(|s| !s.remove), "{found:?}");
    assert!(found[0].why.contains("iOS QA config"));
    assert!(found[1].why.contains("process"));
}
