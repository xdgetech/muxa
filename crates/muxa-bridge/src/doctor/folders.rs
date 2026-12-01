//! Checks of the folders muxa writes and reads: the state dir, the
//! workspaces file, each Workspace's root and the build disk.

use std::io::ErrorKind;
use std::path::Path;

use muxa_protocol::v2::Check;

use super::{fail, ok, warn};
use crate::records::Workspaces;

/// The state dir exists or can be made, and takes a file.
pub fn state_dir(dir: Option<&Path>) -> Check {
    let id = "state-dir";
    let Some(dir) = dir else {
        return fail(id, "muxa has no state folder")
            .detail("HOME is not set, and no --state-dir was given.")
            .build();
    };
    let probe = dir.join(format!(".muxa-check-{}", std::process::id()));
    let written = std::fs::create_dir_all(dir)
        .and_then(|()| std::fs::write(&probe, b""))
        .and_then(|()| std::fs::remove_file(&probe));
    match written {
        Ok(()) => ok(id, "The state folder is writable")
            .detail(dir.display().to_string())
            .build(),
        Err(e) => fail(id, "muxa cannot write its state folder")
            .detail(format!("{}: {e}", dir.display()))
            .build(),
    }
}

/// The workspaces file loads, and how many Workspaces it has.
pub fn workspaces(loaded: &Result<Workspaces, String>) -> Check {
    let id = "workspaces";
    match loaded {
        Err(e) => fail(id, "The workspaces file has a problem")
            .detail(e.clone())
            .build(),
        Ok(w) if w.all().is_empty() => warn(id, "No Workspace yet")
            .detail("A Workspace is a folder of repos your agents work in.")
            .fix("Add your first Workspace in the app.", None::<&str>)
            .build(),
        Ok(w) => {
            let n = w.all().len();
            let noun = if n == 1 { "Workspace" } else { "Workspaces" };
            ok(id, format!("{n} {noun}")).build()
        }
    }
}

/// Each Workspace's root can be listed. On macOS a refused listing is a
/// privacy setting, not the file mode.
pub fn roots(workspaces: &Workspaces, bridge: &Path) -> Vec<Check> {
    workspaces
        .all()
        .iter()
        .filter_map(|w| root(&w.name, &w.root, bridge))
        .collect()
}

/// None when the root can be read: a row per Workspace would only repeat
/// the count.
fn root(name: &str, dir: &Path, bridge: &Path) -> Option<Check> {
    let id = format!("workspace-root:{name}");
    let err = std::fs::read_dir(dir).err()?;
    let title = format!("muxa cannot read {}", dir.display());
    let row = match err.kind() {
        ErrorKind::NotFound => fail(&id, format!("{} does not exist", dir.display()))
            .detail(format!("The root of the Workspace {name}."))
            .fix("Mount the disk, or change the Workspace's folder.", None::<&str>),
        ErrorKind::PermissionDenied if cfg!(target_os = "macos") => fail(&id, title)
            .detail(format!("macOS keeps the Workspace {name}'s folder private."))
            .fix(
                format!(
                    "In System Settings › Privacy & Security › Full Disk Access, add {}, then restart muxa.",
                    bridge.display()
                ),
                None::<&str>,
            ),
        _ => fail(&id, title).detail(err.to_string()),
    };
    Some(row.build())
}

/// The build disk (ADR 0102), when one is set: mounted and writable.
pub fn build_disk(dir: Option<&Path>) -> Option<Check> {
    let dir = dir?;
    let id = "build-disk";
    let row = if !dir.is_dir() {
        warn(id, "The build disk is not mounted")
            .detail(format!(
                "{} does not exist. Builds go into the worktrees until it is back.",
                dir.display()
            ))
            .build()
    } else if rustix::fs::access(dir, rustix::fs::Access::WRITE_OK).is_err() {
        fail(id, "muxa cannot write the build disk")
            .detail(dir.display().to_string())
            .build()
    } else {
        ok(id, "The build disk is ready")
            .detail(dir.display().to_string())
            .build()
    };
    Some(row)
}

/// Linux has no Keychain: a connection's secret cannot reach its agents.
pub fn secrets(workspaces: &Workspaces) -> Option<Check> {
    if cfg!(target_os = "macos") {
        return None;
    }
    let using = workspaces
        .all()
        .iter()
        .filter(|w| !w.connections.is_empty())
        .count();
    (using > 0).then(|| {
        warn("secrets", "Connections have no secret store here")
            .detail("muxa keeps connection secrets in the macOS Keychain. On this host, agents start without them.")
            .build()
    })
}

#[cfg(test)]
mod tests {
    use muxa_protocol::v2::CheckState;

    use super::*;

    fn temp(name: &str) -> std::path::PathBuf {
        let dir = std::env::temp_dir().join(format!("muxa-folders-{}-{name}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        dir
    }

    #[test]
    fn the_state_dir_is_made_and_written() {
        let dir = temp("state").join("tasks");
        assert_eq!(state_dir(Some(&dir)).state, CheckState::Ok);
        assert!(dir.is_dir());
        assert_eq!(std::fs::read_dir(&dir).unwrap().count(), 0, "probe left");
        std::fs::remove_dir_all(dir.parent().unwrap()).unwrap();
        assert_eq!(state_dir(None).state, CheckState::Fail);
    }

    #[test]
    fn no_workspace_is_a_warning_and_a_broken_file_fails() {
        assert_eq!(
            workspaces(&Ok(Workspaces::default())).state,
            CheckState::Warn
        );
        assert_eq!(workspaces(&Err("bad toml".into())).state, CheckState::Fail);
    }

    #[test]
    fn a_missing_root_fails_and_a_readable_one_says_nothing() {
        let dir = temp("root");
        let missing = root("Work", &dir, Path::new("/b")).unwrap();
        assert_eq!(
            (missing.id.as_str(), missing.state),
            ("workspace-root:Work", CheckState::Fail)
        );
        std::fs::create_dir_all(&dir).unwrap();
        assert!(root("Work", &dir, Path::new("/b")).is_none());
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_build_disk_that_is_gone_is_a_warning() {
        let dir = temp("build");
        assert_eq!(build_disk(Some(&dir)).unwrap().state, CheckState::Warn);
        std::fs::create_dir_all(&dir).unwrap();
        assert_eq!(build_disk(Some(&dir)).unwrap().state, CheckState::Ok);
        assert!(build_disk(None).is_none());
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
