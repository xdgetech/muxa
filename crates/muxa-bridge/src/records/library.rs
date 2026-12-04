//! `[library]` and a Workspace's `library`/`memory` keys (ADR 0112): where
//! the host's Library is, whether it syncs, and which part a Workspace reads.

use std::path::{Path, PathBuf};

use serde::Deserialize;

/// Under the config folder, beside `workspaces.toml`.
const DEFAULT_DIR: &str = ".config/muxa/library";

/// The host's Library. It is used only while its folder exists.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct LibrarySettings {
    /// None when HOME is not set and no path is given.
    pub path: Option<PathBuf>,
    /// The daemon commits memory, pulls and pushes (ADR 0112 §4). Off by default.
    pub remote_sync: bool,
}

#[derive(Deserialize, Default)]
#[serde(deny_unknown_fields)]
pub(super) struct RawLibrary {
    path: Option<String>,
    #[serde(default)]
    remote_sync: bool,
}

impl RawLibrary {
    pub(super) fn check(self, home: Option<&Path>) -> Result<LibrarySettings, String> {
        let path = match self.path {
            Some(raw) => Some(
                super::workspaces::expand(&raw, home).map_err(|r| format!("library path {r}"))?,
            ),
            None => home.map(|h| h.join(DEFAULT_DIR)),
        };
        Ok(LibrarySettings {
            path,
            remote_sync: self.remote_sync,
        })
    }
}

/// A Workspace's part of the Library.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WorkspaceLibrary {
    /// The folder under `workspaces/`: `library = "<name>"`, else the
    /// Workspace's name. None when the name cannot be a folder.
    pub folder: Option<String>,
    /// Claude's auto memory goes to the Library (on by default). Off keeps
    /// each login's own memory.
    pub memory: bool,
}

impl Default for WorkspaceLibrary {
    fn default() -> Self {
        WorkspaceLibrary {
            folder: None,
            memory: true,
        }
    }
}

/// Pure. `library` and `memory` as read. `memory` was a table in the
/// removed assistant layer (ADR 0066): a table is ignored with a warning.
pub(super) fn workspace(
    name: &str,
    library: Option<String>,
    memory: Option<toml::Value>,
) -> Result<WorkspaceLibrary, String> {
    let folder = match library {
        Some(given) => {
            folder_name(&given).map_err(|r| format!("library {given:?} {r}"))?;
            Some(given)
        }
        None => folder_name(name).ok().map(|()| name.to_owned()),
    };
    let memory = match memory {
        None => true,
        Some(toml::Value::Boolean(on)) => on,
        Some(_) => {
            tracing::warn!(workspace = %name, "[workspace.memory] of the removed assistant is no longer used; remove it");
            true
        }
    };
    Ok(WorkspaceLibrary { folder, memory })
}

/// A name that is one plain folder: not empty, no `/`, not hidden.
pub fn folder_name(name: &str) -> Result<(), &'static str> {
    if name.is_empty() || name.len() > 64 {
        return Err("must be 1 to 64 bytes");
    }
    if name.starts_with('.') {
        return Err("may not start with a dot");
    }
    if name.contains(['/', '\\']) || name.chars().any(char::is_control) {
        return Err("may not hold a slash or a control character");
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_library_defaults_under_the_config_folder() {
        let home = Path::new("/home/u");
        let set = RawLibrary::default().check(Some(home)).unwrap();
        assert_eq!(
            set.path.as_deref(),
            Some(Path::new("/home/u/.config/muxa/library"))
        );
        assert!(!set.remote_sync);
        let raw = RawLibrary {
            path: Some("~/lib".into()),
            remote_sync: true,
        };
        let set = raw.check(Some(home)).unwrap();
        assert_eq!(set.path.as_deref(), Some(Path::new("/home/u/lib")));
        assert!(set.remote_sync);
        let bad = RawLibrary {
            path: Some("lib".into()),
            remote_sync: false,
        };
        assert!(bad.check(Some(home)).is_err());
    }

    #[test]
    fn a_workspace_reads_its_own_folder_and_shares_memory_by_default() {
        let w = workspace("app", None, None).unwrap();
        assert_eq!(w.folder.as_deref(), Some("app"));
        assert!(w.memory);
        let w = workspace("a/b", None, Some(toml::Value::Boolean(false))).unwrap();
        assert_eq!(w.folder, None);
        assert!(!w.memory);
        let w = workspace("a/b", Some("ab".into()), None).unwrap();
        assert_eq!(w.folder.as_deref(), Some("ab"));
        assert!(workspace("w", Some("../x".into()), None).is_err());
        assert!(workspace("w", Some(".hidden".into()), None).is_err());
        let old = toml::Value::Table(Default::default());
        assert!(workspace("w", None, Some(old)).unwrap().memory);
    }

    #[test]
    fn workspaces_toml_carries_the_library_keys() {
        let root = std::env::temp_dir();
        let text = format!(
            "[library]\npath = \"/srv/lib\"\nremote_sync = true\n\n\
             [[workspace]]\nname = \"w\"\nroot = \"{}\"\nlibrary = \"shared\"\nmemory = false\n",
            root.display()
        );
        let all = crate::records::Workspaces::parse(&text, Path::new("w.toml"), None).unwrap();
        assert_eq!(all.library().path.as_deref(), Some(Path::new("/srv/lib")));
        assert!(all.library().remote_sync);
        let ws = &all.all()[0].library;
        assert_eq!(ws.folder.as_deref(), Some("shared"));
        assert!(!ws.memory);
    }
}
