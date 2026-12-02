//! The host check (ADR 0111): what a host still needs before its first Task.
//! `muxa-bridge doctor --json` prints it, and `host-check` answers it.

use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct HostCheck {
    pub checks: Vec<Check>,
    /// Folders under the home folder that hold git repos and no Workspace
    /// uses yet, for the first Workspace.
    pub suggested_roots: Vec<SuggestedRoot>,
}

impl HostCheck {
    /// The worst state of all checks: `ok` when there are none.
    pub fn worst(&self) -> CheckState {
        self.checks
            .iter()
            .map(|c| c.state)
            .max()
            .unwrap_or(CheckState::Ok)
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Check {
    /// Stable: `daemon`, `hc`, `git`, `claude`, `codex`, `state-dir`,
    /// `workspace-root:<name>`, `build-disk`, `keychain`, `remote-login`,
    /// `linger`, `workspaces`.
    pub id: String,
    pub state: CheckState,
    pub title: String,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub detail: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub fix: Option<Fix>,
}

/// Ordered: `ok` < `warn` < `fail`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum CheckState {
    Ok,
    Warn,
    Fail,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Fix {
    pub text: String,
    /// A command for the user to copy and run on the host. The apps never run it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub command: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SuggestedRoot {
    /// As the user would type it: `~/Projects`.
    pub path: String,
    /// Git repos directly inside it.
    pub repos: u32,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_wire_form_leaves_out_what_is_empty() {
        let check = HostCheck {
            checks: vec![Check {
                id: "git".into(),
                state: CheckState::Ok,
                title: "git 2.47".into(),
                detail: String::new(),
                fix: None,
            }],
            suggested_roots: vec![SuggestedRoot {
                path: "~/Projects".into(),
                repos: 12,
            }],
        };
        assert_eq!(
            serde_json::to_string(&check).unwrap(),
            r#"{"checks":[{"id":"git","state":"ok","title":"git 2.47"}],"suggested_roots":[{"path":"~/Projects","repos":12}]}"#
        );
    }

    #[test]
    fn the_worst_state_wins() {
        let row = |state| Check {
            id: "x".into(),
            state,
            title: String::new(),
            detail: String::new(),
            fix: None,
        };
        let mut check = HostCheck {
            checks: vec![row(CheckState::Ok), row(CheckState::Warn)],
            suggested_roots: vec![],
        };
        assert_eq!(check.worst(), CheckState::Warn);
        check.checks.push(row(CheckState::Fail));
        assert_eq!(check.worst(), CheckState::Fail);
    }
}
