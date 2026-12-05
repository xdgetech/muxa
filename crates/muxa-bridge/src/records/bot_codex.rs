//! A Bot's Claude Code rules as a Codex policy (ADR 0114 §2). Pure. The
//! Codex side may only be stricter, except that Codex reads files through
//! its shell inside the sandbox.

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};

use muxa_protocol::settings::BotsOnCodex;

use crate::v2::mcp_codex::{ToolFilter, bare_key};

const CLAUDE_AI: &str = "mcp__claude_ai_";

/// What a Bot's agent gets on Codex.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct CodexPolicy {
    /// `-c` options, unquoted (`key=value`).
    pub options: Vec<String>,
    /// CLI flags before them: the sandbox and the approval policy.
    pub flags: Vec<String>,
    /// Per MCP server: which tools.
    pub tools: BTreeMap<String, ToolFilter>,
    /// Rules that have no Codex form, for Settings.
    pub not_applied: Vec<String>,
}

/// Why a Bot of `ws` stays on Claude; None: it can run on Codex.
pub fn stays_on_claude(ws: &super::Workspace) -> Option<String> {
    claude_only(ws.claude_connectors)
}

/// Why a Bot stays on Claude; None: it can run on Codex. It would lose the
/// claude.ai connectors its Workspace loads. Without them, rules that name
/// a connector allow nothing, on either agent.
fn claude_only(connectors: bool) -> Option<String> {
    connectors
        .then(|| "its Workspace loads claude.ai connectors, which Codex does not have".to_owned())
}

/// Pure. What Settings shows of a Workspace's Bots on Codex.
pub fn view(
    codex_configured: bool,
    connectors: bool,
    allow: &[String],
    deny: &[String],
) -> BotsOnCodex {
    let why = if codex_configured {
        claude_only(connectors)
    } else {
        Some("the Workspace has no Codex agent configured".into())
    };
    let not_applied = if why.is_none() {
        policy(allow, deny, Path::new("/"), None, true).not_applied
    } else {
        Vec::new()
    };
    BotsOnCodex {
        runs: why.is_none(),
        why,
        not_applied,
    }
}

/// The absolute path of a `Tool(/<path>/**)` rule.
fn rule_path<'a>(rule: &'a str, tool: &str) -> Option<&'a str> {
    let inner = rule
        .strip_prefix(tool)?
        .strip_prefix('(')?
        .strip_suffix(')')?;
    let path = inner.strip_suffix("/**").unwrap_or(inner);
    path.strip_prefix('/').filter(|p| p.starts_with('/'))
}

/// `allow` and `deny` are the Claude rules the Bot's agent would get (muxa's
/// and the Workspace's, as `bot_run::bot_rules` makes them). `dir` is its
/// folder, the cwd. `memory` is the Library's memory folder it may write.
/// `unattended`: a run or a team member, which asks nothing.
pub fn policy(
    allow: &[String],
    deny: &[String],
    dir: &Path,
    memory: Option<&Path>,
    unattended: bool,
) -> CodexPolicy {
    let mut out = CodexPolicy::default();
    let denied: Vec<PathBuf> = deny
        .iter()
        .filter_map(|r| rule_path(r, "Edit"))
        .map(PathBuf::from)
        .collect();
    let mut roots: Vec<PathBuf> = allow
        .iter()
        .filter_map(|r| rule_path(r, "Edit"))
        .map(PathBuf::from)
        .chain(memory.map(Path::to_path_buf))
        .filter(|p| p != dir && !denied.iter().any(|d| p.starts_with(d)))
        .collect();
    roots.dedup();
    let mut web_search = false;
    for rule in allow {
        if rule == "WebSearch" {
            web_search = true;
        } else if rule == "WebFetch" {
            out.not_applied
                .push(format!("{rule}: Codex has no fetch tool"));
        } else if rule.starts_with(CLAUDE_AI) {
            // Inert: a Bot on Codex has no claude.ai connectors.
        } else if let Some(rest) = rule.strip_prefix("mcp__") {
            mcp_allow(&mut out, rule, rest, unattended);
        }
    }
    for rule in deny {
        if let Some((server, tool)) = rule.strip_prefix("mcp__").and_then(|r| r.split_once("__")) {
            out.tools
                .entry(server.to_owned())
                .or_default()
                .disabled
                .push(tool.to_owned());
        }
    }
    out.flags = vec![
        "--sandbox".into(),
        "workspace-write".into(),
        "--ask-for-approval".into(),
        if unattended { "never" } else { "on-request" }.into(),
    ];
    let quoted: Vec<String> = roots
        .iter()
        .map(|r| crate::library::codex::toml_string(&r.to_string_lossy()))
        .collect();
    out.options = vec![
        format!(
            "sandbox_workspace_write.writable_roots=[{}]",
            quoted.join(", ")
        ),
        "sandbox_workspace_write.exclude_tmpdir_env_var=true".into(),
        "sandbox_workspace_write.exclude_slash_tmp=true".into(),
        "sandbox_workspace_write.network_access=false".into(),
        format!(
            "web_search={}",
            if web_search {
                "\"live\""
            } else {
                "\"disabled\""
            }
        ),
    ];
    out
}

fn mcp_allow(out: &mut CodexPolicy, rule: &str, rest: &str, unattended: bool) {
    match rest.split_once("__") {
        None => out.not_applied.push(format!(
            "{rule}: Codex runs only tools named one by one; allow mcp__{rest}__<tool> for each"
        )),
        Some((_, tool)) if tool.ends_with('*') => out
            .not_applied
            .push(format!("{rule}: Codex takes exact tool names only")),
        Some((server, tool)) if bare_key(tool) => {
            let f = out.tools.entry(server.to_owned()).or_default();
            f.enabled.get_or_insert_with(Vec::new).push(tool.to_owned());
            if unattended {
                f.approve.push(tool.to_owned());
            }
        }
        Some(_) => out
            .not_applied
            .push(format!("{rule}: the tool name cannot reach Codex")),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn s(v: &[&str]) -> Vec<String> {
        v.iter().map(|x| (*x).to_owned()).collect()
    }

    #[test]
    fn claude_rules_become_a_codex_policy_that_is_never_looser() {
        let allow = s(&[
            "Edit(//ws/routines/r-1/**)",
            "Edit(//code/app/**)",
            "Edit(//code/lib/**)",
            "Read(//ws/**)",
            "mcp__docs",
            "mcp__docs__search",
            "mcp__docs__get*",
            "WebSearch",
            "WebFetch",
            "Bash(make check)",
        ]);
        let deny = s(&["Edit(//code/lib/**)", "mcp__docs__delete"]);
        let p = policy(
            &allow,
            &deny,
            Path::new("/ws/routines/r-1"),
            Some(Path::new("/lib/workspaces/w/memory")),
            true,
        );
        assert_eq!(
            p.flags,
            [
                "--sandbox",
                "workspace-write",
                "--ask-for-approval",
                "never"
            ]
        );
        assert_eq!(
            p.options[0],
            "sandbox_workspace_write.writable_roots=[\"/code/app\", \"/lib/workspaces/w/memory\"]"
        );
        assert!(
            p.options
                .contains(&"sandbox_workspace_write.exclude_tmpdir_env_var=true".into())
        );
        assert!(
            p.options
                .contains(&"sandbox_workspace_write.network_access=false".into())
        );
        assert!(p.options.contains(&"web_search=\"live\"".into()));
        let docs = &p.tools["docs"];
        assert_eq!(docs.enabled.as_deref(), Some(&["search".to_owned()][..]));
        assert_eq!(docs.approve, ["search"]);
        assert_eq!(docs.disabled, ["delete"]);
        assert_eq!(p.not_applied.len(), 3, "{:?}", p.not_applied);

        let talk = policy(&s(&["Edit(//t/**)"]), &[], Path::new("/t"), None, false);
        assert_eq!(talk.flags[3], "on-request");
        assert_eq!(talk.options[0], "sandbox_workspace_write.writable_roots=[]");
        assert!(talk.options.contains(&"web_search=\"disabled\"".into()));
    }

    #[test]
    fn settings_says_why_bots_stay_on_claude() {
        assert!(!view(false, false, &[], &[]).runs);
        let off = view(true, true, &[], &[]);
        assert!(!off.runs && off.why.unwrap().contains("connectors"));
        let on = view(
            true,
            false,
            &s(&["WebFetch", "mcp__claude_ai_Slack__slack_read_*"]),
            &[],
        );
        assert!(on.runs);
        assert_eq!(on.not_applied.len(), 1, "{:?}", on.not_applied);
    }
}
