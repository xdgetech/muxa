# 0112: One Library for instructions, rules, skills and memory, across logins, agents and hosts

Status: accepted and built (2026-12-05); proposed 2026-12-04. It builds on ADR 0103 (subscriptions), ADR 0109 (several hosts) and ADR 0110 (spreading work). It changes ADR 0110 §2 for the Library only. It answers the open item "cross-host memory" of ADR 0053 §5.

## Context

- The user asked: "If I use several Claude Code accounts in muxa, does memory carry over? Can that work for agents other than Claude Code too?"
- A subscription is a login folder: `CLAUDE_CONFIG_DIR` or `CODEX_HOME` (ADR 0016, ADR 0103). Everything in that folder belongs to one login:
  - Claude Code: auto memory (`<config>/projects/<repo>/memory/`), user `CLAUDE.md`, `rules/`, `skills/`, `agents/`, settings and hooks, plugins, user MCP, claude.ai connectors, session history.
  - Codex: `config.toml`, MCP, history, sessions, memories.
- These are already shared, because the repo or muxa owns them:
  - the repo's `CLAUDE.md`, `AGENTS.md`, `.claude/skills` and `.mcp.json`;
  - a Task's `.muxa/TASK.md`;
  - a Bot's `soul.md` and `memory.md`, which go into the run's prompt (`routines/brief.rs`).
- Workspace skills load only because of a hand-written `--add-dir <root>/.muxa/skills` in the user's agent command. muxa has no code for skills, and Codex gets nothing.
- The Workspace memory of ADR 0053 was removed in C3 (`docs/plan.md`).
- Under ADR 0110, hosts never talk to each other and definitions are not synced.
- A related request (2026-12-02): a QA skill (spec-qa) that runs from Claude and Codex on every host.

### What the vendors document (checked 2026-12-04)

Versions: Claude Code 2.1.336 and codex-cli 0.172.0. "Local" means only `--help`, `--version`, `codex features list` and `ls` were run. L0 probes the rows marked "probe".

| Claim | Source | Status |
|---|---|---|
| `CLAUDE_CONFIG_DIR` moves `CLAUDE.md`, `rules/`, `skills/`, `agents/`, settings, plugins, `projects/<p>/` (transcripts and `memory/`) and `.claude.json`. The Keychain entry is keyed to the folder | code.claude.com/docs/en/claude-directory, /authentication | docs |
| Auto memory: `<config>/projects/<project>/memory/`, keyed by the git repo, so worktrees share it. The first 200 lines or 25 KB of `MEMORY.md` load at start | code.claude.com/docs/en/memory | docs |
| The `autoMemoryDirectory` setting moves auto memory. It is accepted from any scope, `--settings` included, and must be absolute or start with `~/` | code.claude.com/docs/en/memory | docs; L0 C3 passed (2026-12-04) |
| `--add-dir` loads `<dir>/.claude/skills`, `commands/` and `agents/`. With `CLAUDE_CODE_ADDITIONAL_DIRECTORIES_CLAUDE_MD=1` it also loads `CLAUDE.md` and `.claude/rules/*.md` | code.claude.com/docs/en/skills, /memory | docs; L0 C1 and C2 passed, symlinked skills included (2026-12-04) |
| A skill whose name clashes with an added dir's skill gets a prefix. A personal skill beats a project skill | code.claude.com/docs/en/skills | docs |
| `--resume` finds sessions in the same config dir only. `--settings`, `--add-dir` and `--mcp-config` are not restored on resume | code.claude.com/docs/en/sessions, /cli-reference | docs; resuming across config dirs not confirmed |
| Codex reads `CODEX_HOME/AGENTS.md`, then `AGENTS.md` from the git root down to the cwd, up to 32 KiB. `project_doc_fallback_filenames` adds other names | learn.chatgpt.com/docs/agent-configuration/agents-md | docs |
| Codex skills: `.agents/skills` from the cwd up to the repo root, and `$HOME/.agents/skills`. `$CODEX_HOME/skills` is deprecated. Symlinks are followed. `SKILL.md` needs `name` and `description`, as Claude's does | learn.chatgpt.com/docs/build-skills; codex source `host_roots.rs` | docs and source; L0 X3 passed, symlink included (2026-12-04) |
| `-c developer_instructions="…"` adds developer instructions | learn.chatgpt.com/docs/config-file/config-reference; local `codex --help` | docs; L0 X1 passed in `codex exec` (2026-12-04) |
| Codex `--add-dir` makes a folder writable. Nothing says it loads skills or `AGENTS.md` | local `codex --help` | not confirmed |
| Codex memories are off by default and live in `$CODEX_HOME/memories*`, so they are per login | learn.chatgpt.com/docs/customization/memories | docs; local flag `false` |

## Decision

### 1. What is shared and what stays per login

| Shared: the Library | Stays per login |
|---|---|
| Instructions, rules, skills, auto memory | Credentials (`.credentials.json`, `.claude.json`, the Keychain entry, `auth.json`), claude.ai connectors, user MCP, settings, hooks, plugins, `config.toml` |
| | Session history |

- **Session history stays.** `--resume` does not cross config dirs. A restart already keeps its login (ADR 0103 §5). A Task that changes login starts a new conversation with its `TASK.md`, as a moved Task does (ADR 0110).
- **Auto memory moves** into the Library (§5).
- **muxa writes nothing into a login folder.** The import (§6) only reads from it.

### 2. The Library: one folder per host, owned by muxa

```
~/.config/muxa/library/          ([library] path in workspaces.toml)
  INSTRUCTIONS.md                the user's instructions, at most 16 KiB
  rules/*.md
  skills/<name>/SKILL.md         the layout both agents read
  workspaces/<name>/             one per Workspace
    INSTRUCTIONS.md  rules/  skills/
    memory/MEMORY.md and topic files
  .gitattributes                 workspaces/*/memory/** merge=union
```

- A Workspace's part is keyed by the Workspace's name. `[[workspace]] library = "<name>"` picks another name, for example to pair two hosts' Workspaces of one repo (ADR 0110 §2).
- The Workspace's part sits in the user's Library, not in `<root>/.muxa/`. One git repo then carries all of it across hosts (§4).
- The repo's own files stay the repo's: `CLAUDE.md`, `AGENTS.md`, `.claude/skills` (ADR 0022).
- A Bot's `soul.md` and `memory.md` stay in `<root>/.muxa/bots/`. A Bot has one home host (ADR 0110 §3).
- `<root>/.muxa/skills/.claude/skills` is reported as a `problem`, with the move to `workspaces/<name>/skills/` as its fix. ADR 0053 did the same for `NOTES.md`. Settings shows the `--add-dir` to remove from the agent command.
- Library files are read like Soul files: bounded, UTF-8, regular files or links that stay inside the Library. Their contents never reach a log (invariant 4).

### 3. How each agent gets it

At every start, restart and resume, the host builds a **view**: `<state dir>/library-view/<workspace>/`.
- It is built in a temp folder and renamed into place.
- It holds symlinks into the Library and one joined instructions file.
- A Workspace item beats a user item with the same name.

**Claude Code.** The flags go through the one writer of ADR 0103 §6 (`v2/tasks.rs` `agent_line`, `status_line.rs`):
- `--add-dir <view>`. The view holds `.claude/skills/*`, `CLAUDE.md` (the user's and the Workspace's instructions, joined) and `.claude/rules/*`.
- `CLAUDE_CODE_ADDITIONAL_DIRECTORIES_CLAUDE_MD=1` in the agent's env, so the view's `CLAUDE.md` and rules load. It also loads the `CLAUDE.md` of any other folder the user adds with `--add-dir`.
- If L0 shows that the env does not load them, `--append-system-prompt-file <view>/CLAUDE.md` replaces it. A Bot talk's appended prompt is then joined into the same file.
- `autoMemoryDirectory = <library>/workspaces/<ws>/memory` in the settings file muxa writes for every Claude agent.
- The flags are added again on `--continue` and `--resume`, since Claude Code does not keep them.
- This covers Tasks, Routine runs, Bots and talks. The Capture assistant has no Workspace, so it gets the user's part and no memory.

ADR 0053 turned down `--add-dir` because muxa should not rewrite a user's command. muxa now appends `--settings`, `--mcp-config`, `--chrome` and the plan flag, so that reason no longer holds. Its other reason still does: muxa writes no `CLAUDE.md` or `AGENTS.md` into a repo.

**Codex.**
- `-c developer_instructions=<TOML string>` carries:
  1. the joined instructions and rules;
  2. the head of the Workspace's `MEMORY.md`, by Claude's rule (200 lines or 25 KB);
  3. the rule "save what later work should know as a file in `<memory dir>` and add one line for it to `MEMORY.md`";
  4. an index of the Workspace's skills and the repo's `.claude/skills`: each name, description and `SKILL.md` path.
- `-c 'project_doc_fallback_filenames=["CLAUDE.md"]'`, so a repo with only a `CLAUDE.md` still gives Codex its instructions.
- The user's skills are symlinks in `~/.agents/skills/<name>`, the documented user location. It is outside every login, so every Codex login sees them. muxa adds and removes only links that point into the Library. It never touches any other entry there.
- If L0 finds a Codex option that loads a skill from another folder, Workspace skills move from the index to that option.

### 4. Across hosts: the Library is a git repo the user owns

- Each host clones the user's private Library repo into the Library path. The app does not copy files, and hosts do not talk to each other (ADR 0110 §1).
- `[library] remote_sync = true` is a switch per host, off by default. When it is on, the daemon runs these steps every 15 minutes and on Sync now:
  1. Commit only `workspaces/*/memory/**`, as `memory: <host name> <date>`.
  2. `git pull --rebase`. Memory files merge line by line through `merge=union`.
  3. `git push`.
- muxa never commits instructions, rules or skills. The user edits and commits them.
- A pull that conflicts stops the sync. The host reports a `problem` ("Library sync stopped: resolve <files> on <host>") and leaves the files as they are.
- This is muxa's second push after ADR 0110's Move to. It goes only to the Library's own remote, and only while the switch is on. Settings says the repo must be private.

This changes ADR 0110 §2 for the Library only. Workspace definitions, Bots, connections and subscriptions are still not synced. The Library has no host paths and no secrets, and its memory merges by lines.

### 5. Where auto memory goes, so the next login or agent sees it

1. A Claude agent writes to `<library>/workspaces/<ws>/memory/`, whatever its login.
2. A Codex agent reads that file's head through its instructions and writes to the same folder.
3. The sync of §4 carries the folder to the other hosts.

Parallel Tasks already share one memory folder today: Claude keys it by the git repo, and every worktree of a repo has the same key. A shared folder adds no new race.

A `memory` switch on the Workspace, on by default, can turn this off. Claude then keeps its per-login memory, as today.

**Planted text.** An agent can write a planted line into the memory. The limits of ADR 0053 §4 apply: every external write still needs the user's approve of its exact text. What the host cannot check: that the text is true, and that an agent treats it as data.

### 6. Import, once per login

Settings › the subscription › **Bring in memory and skills**:
- It copies `<login>/projects/<key>/memory/*` for the Workspace's repos into that Workspace's memory. It joins the `MEMORY.md` indexes. A file name that already exists gets a `-<login>` suffix.
- It copies the login's `skills/`, `rules/` and `CLAUDE.md` into the user's Library.
- It never copies credentials, `.claude.json`, settings, hooks or plugins. It deletes nothing in the login.

### 7. Settings

- **Settings › Library**, per host (ADR 0109 §11):
  - the path; the remote, the last sync, ahead and behind, any problem; Sync now; the sync switch;
  - Instructions: the user's text, editable, at most 16 KiB;
  - Skills: each with its name, its scope (user or Workspace), and how each agent gets it: "Claude, Codex" or "Codex: by index";
  - Memory: per Workspace, the file count, the size, and `MEMORY.md`'s lines against 200.
- **A subscription's page:**
  - "Shared from the Library: instructions, rules, skills, memory";
  - "Only in this login: sign-in, connectors, MCP, settings, hooks, history";
  - Bring in memory and skills;
  - a warning when the login has a skill with a Library skill's name: "The login's copy wins in Claude Code."
- **Workspace › Agent › Library:** this Workspace's instructions, skills and memory, the `memory` switch and the `library` name.
- **Wire, additive:** `settings-view.library`, and the ops `library-instructions-set`, `library-import`, `library-sync` and `library-update`. `protocol/PROTOCOL-v2.md`, the Rust, Swift and Kotlin types and both demo servers change together.

### Build order

| Slice | What |
|---|---|
| L0 | `scripts/repro/shared-library.sh`, run by the developer on a real login, on a throwaway config dir. It checks the "probe" rows and Codex's skill folder options. For ADR 0114 it also checks, under its own `HC_SESSION`:<br>1. whether Codex sends OSC 7501 by itself;<br>2. whether `notify` fires at a turn's end in the TUI and in `codex exec`, and what its payload holds;<br>3. how `codex exec` exits under `approval_policy = "never"`;<br>4. `-c mcp_servers.<name>` tables with `env_vars`, `bearer_token_env_var`, `enabled_tools` patterns, and `enabled = false`;<br>5. `sandbox_mode`, `writable_roots` and `web_search` through `-c`.<br>The results go to `docs/findings/shared-library.md` and `session-backends.md`. L2, L3 and ADR 0114 wait for it |
| L1 | The Library loader and the view builder (`crates/muxa-bridge/src/library/`) |
| L2 | Claude delivery for Tasks, Routine runs, Bots, talks and the assistant |
| L3 | Codex delivery: `developer_instructions`, the skills index, `~/.agents/skills` |
| L4 | Import from a login. Problems for the old `.muxa/skills` and duplicate skills |
| L5 | Git sync on the daemon's timer |
| L6 | Wire, Settings in both apps, demo servers |
| L7 | Docs, and spec-qa as the first user skill. Its `SKILL.md` calls the `spec-qa` CLI, which each host installs |

## Consequences

- One copy of the user's instructions, rules, skills and memory reaches every login, Claude Code and Codex, and every host that clones the Library.
- Switching a Workspace to another login (ADR 0103) or to Codex (ADR 0113) keeps what the agents learned. It still loses the conversation.
- muxa adds a git sync and a second kind of push, both off by default.
- Every Claude agent's command line gains `--add-dir` and one env key. Every Codex agent's command line gains `-c` options. Their length grows with the instructions. The 16 KiB cap and the 25 KB memory head bound it.
- `CLAUDE_CODE_ADDITIONAL_DIRECTORIES_CLAUDE_MD=1` also loads the `CLAUDE.md` of folders the user adds by hand.
- A Library skill and a login skill with the same name: the login's wins in Claude Code. Settings warns.

## Alternatives not taken

- **Symlink the Library into each login folder.** It changes folders that Claude Code and Codex own. A login's own `CLAUDE.md` or skill would be replaced or would clash. A link left behind outlives muxa.
- **Write `CLAUDE.md` or `AGENTS.md` into the worktree.** It collides with the repo's files (ADR 0053 §2).
- **Sync through the app.** A phone is often offline. Two hosts writing while the app is away would need a merge in the app. Git already merges.
- **Sync through the daemon, host to host.** ADR 0110 §1 rules out host-to-host trust.
- **Resume a conversation on another login by its `.jsonl` path.** It is not documented across config dirs, and the transcript names the old login's tools and connectors.
- **Codex memories as the shared store.** They are off by default, per login, and in a format only Codex reads.

## Not decided

1. One memory per Workspace, or one per repo inside a Workspace. A Workspace's memory starts as one folder. Split it when `MEMORY.md` passes its 200 lines in real use.
2. Whether the Library repo should hold an `AGENTS.md` for other agents (Gemini, Cursor). Not until muxa runs one.
