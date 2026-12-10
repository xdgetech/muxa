//! The Workspace's MCP servers for Codex (ADR 0114 §3): `-c mcp_servers.*`
//! options on the command line, so nothing is written into the login's
//! `CODEX_HOME`. Secrets stay in the env: the options name variables only.

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};

use crate::library::codex::toml_string;
use crate::records::Workspace;
use crate::records::connections::Connection;
use crate::records::mcp::{McpServer, Transport};
use crate::records::workers::LaunchCommand;

/// Bytes read of a login's `config.toml`, for its server names only.
const MAX_CONFIG: usize = 1024 * 1024;

/// Which tools of one server a Bot gets (ADR 0114 §2).
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct ToolFilter {
    /// None: every tool.
    pub enabled: Option<Vec<String>>,
    pub disabled: Vec<String>,
    /// Tools that run without asking, under `approval_policy = "never"`.
    pub approve: Vec<String>,
}

/// Pure. A tool or header name that can stand in a `-c` key path.
pub fn bare_key(name: &str) -> bool {
    !name.is_empty()
        && name
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-')
}

fn list(items: &[String]) -> String {
    let quoted: Vec<String> = items.iter().map(|i| toml_string(i)).collect();
    format!("[{}]", quoted.join(", "))
}

/// Pure. `-c` options (`key=value`, unquoted) for `servers`, and one that
/// turns off each of `login_servers` the Workspace does not list. A header
/// that is exactly `${VAR}`, or `Bearer ${VAR}` for `Authorization`, names
/// its variable; any other `${…}` header cannot reach Codex and is refused.
pub fn options(
    servers: &[McpServer],
    known: &[Connection],
    login_servers: &[String],
    filters: &BTreeMap<String, ToolFilter>,
) -> Result<Vec<String>, String> {
    let mut out = Vec::new();
    for s in servers {
        let at = format!("mcp_servers.{}", s.name);
        match &s.transport {
            Transport::Stdio { command, args } => {
                out.push(format!("{at}.command={}", toml_string(command)));
                out.push(format!("{at}.args={}", list(args)));
                for (k, v) in &s.env {
                    out.push(format!("{at}.env.{k}={}", toml_string(v)));
                }
                let vars: Vec<String> = s
                    .connections
                    .iter()
                    .filter_map(|c| known.iter().find(|k| &k.name == c))
                    .map(|k| k.env.clone())
                    .collect();
                if !vars.is_empty() {
                    out.push(format!("{at}.env_vars={}", list(&vars)));
                }
            }
            Transport::Http { url } => {
                out.push(format!("{at}.url={}", toml_string(url)));
                for (name, value) in &s.headers {
                    out.push(header(&at, &s.name, name, value)?);
                }
            }
            Transport::Sse { .. } => {
                return Err(format!(
                    "MCP server {:?} is an SSE server, which Codex cannot use; use its HTTP url",
                    s.name
                ));
            }
        }
        if let Some(f) = filters.get(&s.name) {
            if let Some(enabled) = &f.enabled {
                out.push(format!("{at}.enabled_tools={}", list(enabled)));
            }
            if !f.disabled.is_empty() {
                out.push(format!("{at}.disabled_tools={}", list(&f.disabled)));
            }
            for tool in f.approve.iter().filter(|t| bare_key(t)) {
                out.push(format!("{at}.tools.{tool}.approval_mode=\"approve\""));
            }
        }
    }
    for name in login_servers {
        if bare_key(name) && !servers.iter().any(|s| &s.name == name) {
            out.push(format!("mcp_servers.{name}.enabled=false"));
        }
    }
    Ok(out)
}

fn header(at: &str, server: &str, name: &str, value: &str) -> Result<String, String> {
    let var = |v: &str| {
        v.strip_prefix("${")
            .and_then(|r| r.strip_suffix('}'))
            .filter(|r| bare_key(r))
            .map(str::to_owned)
    };
    if name.eq_ignore_ascii_case("authorization")
        && let Some(v) = value.strip_prefix("Bearer ").and_then(var)
    {
        return Ok(format!("{at}.bearer_token_env_var={}", toml_string(&v)));
    }
    if !bare_key(name) {
        return Err(format!(
            "MCP server {server:?}: header {name:?} cannot reach Codex"
        ));
    }
    if let Some(v) = var(value) {
        return Ok(format!("{at}.env_http_headers.{name}={}", toml_string(&v)));
    }
    if value.contains("${") {
        return Err(format!(
            "MCP server {server:?}: header {name:?} must be a plain value or exactly ${{VAR}} for Codex"
        ));
    }
    Ok(format!("{at}.http_headers.{name}={}", toml_string(value)))
}

/// Pure. `word` for `sh`, quoted only when it must be.
fn shell_word(word: &str) -> String {
    let plain = !word.is_empty()
        && word
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"-_=./".contains(&b));
    if plain {
        word.to_owned()
    } else {
        format!("'{}'", word.replace('\'', "'\\''"))
    }
}

/// Pure. The options as shell words.
pub fn shell_words(options: &[String]) -> Vec<String> {
    options
        .iter()
        .map(|o| format!("-c '{}'", o.replace('\'', "'\\''")))
        .collect()
}

/// Blocking. A Codex `command` with the Workspace's MCP servers, while muxa
/// owns them: the Workspace lists servers, or `own` (a Bot, whose servers
/// are only the Workspace's). Any other agent as it is.
pub fn command(
    command: LaunchCommand,
    ws: &Workspace,
    login_home: Option<&Path>,
    filters: &BTreeMap<String, ToolFilter>,
    own: bool,
) -> Result<LaunchCommand, String> {
    if !crate::launch::is_codex(&command) || !(own || super::mcp::managed(ws)) {
        return Ok(command);
    }
    let login = login_home.map(login_servers).unwrap_or_default();
    let opts = options(&super::mcp::chosen(ws), &ws.connections, &login, filters)?;
    Ok(with(command, &[], &opts))
}

/// Pure. `command` with `flags` and then `-c` `options`.
pub fn with(command: LaunchCommand, flags: &[String], options: &[String]) -> LaunchCommand {
    match command {
        LaunchCommand::Shell(line) => LaunchCommand::Shell(
            std::iter::once(line)
                .chain(flags.iter().map(|f| shell_word(f)))
                .chain(shell_words(options))
                .collect::<Vec<_>>()
                .join(" "),
        ),
        LaunchCommand::Native { program, mut args } => {
            args.extend(flags.iter().cloned());
            for o in options {
                args.extend(["-c".to_owned(), o.clone()]);
            }
            LaunchCommand::Native { program, args }
        }
    }
}

/// The login's folder: `CODEX_HOME`, else `~/.codex`.
pub fn codex_home(env_home: Option<&str>, home: Option<&Path>) -> Option<PathBuf> {
    env_home
        .map(PathBuf::from)
        .or_else(|| home.map(|h| h.join(".codex")))
}

/// Blocking. The names under `[mcp_servers]` in the login's `config.toml`;
/// none when it cannot be read. Only names: no env or token is kept.
pub fn login_servers(codex_home: &Path) -> Vec<String> {
    let Ok(text) = crate::library::read_bounded(&codex_home.join("config.toml"), MAX_CONFIG) else {
        return Vec::new();
    };
    let Ok(table) = toml::from_str::<toml::Table>(&text) else {
        return Vec::new();
    };
    table
        .get("mcp_servers")
        .and_then(toml::Value::as_table)
        .map(|t| t.keys().cloned().collect())
        .unwrap_or_default()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::records::connections::Access;

    fn server(name: &str, transport: Transport) -> McpServer {
        McpServer {
            name: name.into(),
            transport,
            env: BTreeMap::new(),
            headers: BTreeMap::new(),
            connections: Vec::new(),
            enabled: true,
        }
    }

    #[test]
    fn servers_become_options_with_variable_names_never_values() {
        let mut stdio = server(
            "docs",
            Transport::Stdio {
                command: "docs-mcp".into(),
                args: vec!["--port".into(), "1".into()],
            },
        );
        stdio.env.insert("MODE".into(), "ro".into());
        stdio.connections.push("sentry".into());
        let mut http = server(
            "web",
            Transport::Http {
                url: "https://web.example/mcp".into(),
            },
        );
        http.headers
            .insert("Authorization".into(), "Bearer ${WEB_TOKEN}".into());
        http.headers.insert("X-Team".into(), "${TEAM}".into());
        http.headers.insert("X-Plain".into(), "a".into());
        let known = vec![Connection {
            name: "sentry".into(),
            env: "SENTRY_TOKEN".into(),
            account: None,
            access: Access::default(),
        }];
        let mut filters = BTreeMap::new();
        filters.insert(
            "docs".to_owned(),
            ToolFilter {
                enabled: Some(vec!["search".into()]),
                disabled: vec!["delete".into()],
                approve: vec!["search".into()],
            },
        );
        let got = options(
            &[stdio, http],
            &known,
            &["sentry-login".into(), "docs".into()],
            &filters,
        )
        .unwrap();
        assert_eq!(
            got,
            [
                "mcp_servers.docs.command=\"docs-mcp\"",
                "mcp_servers.docs.args=[\"--port\", \"1\"]",
                "mcp_servers.docs.env.MODE=\"ro\"",
                "mcp_servers.docs.env_vars=[\"SENTRY_TOKEN\"]",
                "mcp_servers.docs.enabled_tools=[\"search\"]",
                "mcp_servers.docs.disabled_tools=[\"delete\"]",
                "mcp_servers.docs.tools.search.approval_mode=\"approve\"",
                "mcp_servers.web.url=\"https://web.example/mcp\"",
                "mcp_servers.web.bearer_token_env_var=\"WEB_TOKEN\"",
                "mcp_servers.web.http_headers.X-Plain=\"a\"",
                "mcp_servers.web.env_http_headers.X-Team=\"TEAM\"",
                "mcp_servers.sentry-login.enabled=false",
            ]
        );
        assert_eq!(
            shell_words(&got[..1]),
            ["-c 'mcp_servers.docs.command=\"docs-mcp\"'"]
        );
        let sse = server(
            "old",
            Transport::Sse {
                url: "https://x".into(),
            },
        );
        assert!(options(&[sse], &[], &[], &BTreeMap::new()).is_err());
        let mut mixed = server(
            "m",
            Transport::Http {
                url: "https://x".into(),
            },
        );
        mixed.headers.insert("X-Key".into(), "k=${KEY}".into());
        assert!(options(&[mixed], &[], &[], &BTreeMap::new()).is_err());
    }

    #[test]
    fn the_login_servers_are_read_by_name_only() {
        let dir = std::env::temp_dir().join(format!("muxa-mcp-codex-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(
            dir.join("config.toml"),
            "model = \"x\"\n[mcp_servers.sentry]\ncommand = \"s\"\nenv = { TOKEN = \"secret\" }\n[mcp_servers.linear]\nurl = \"https://l\"\n",
        )
        .unwrap();
        let mut names = login_servers(&dir);
        names.sort();
        assert_eq!(names, ["linear", "sentry"]);
        assert!(login_servers(&dir.join("none")).is_empty());
        let _ = std::fs::remove_dir_all(&dir);
    }
}
