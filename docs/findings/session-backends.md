# Session backends: verified facts

ADR 0067 relies on these facts. Checked on a Mac on 2026-11-21: herdr-core 0.1.21, Rex 0.1.0-preview.21.

"Script" means `scripts/repro/herdr-core-api.sh` checks it. "Docs" means herdr-core's own documentation says it and nothing here checked it.

## herdr-core

| Fact | Source |
|---|---|
| herdr-core is Apache-2.0. Its API is JSON-RPC 2.0 over a Unix socket, or over stdin and stdout with `hc connect` (also `ssh host hc connect`). `hc schema` prints it as OpenRPC. | Docs (herdr.dev/core), `hc schema` |
| `hc machine add` links another machine. `list` and `subscribe` then return this machine's terminals, then each connected machine's as `machine/t7`, with their labels. A terminal has no field for its machine; only the address says so. `HerdrBackend` lists and touches only addresses without `/`. Otherwise a host's muxa shows another host's Tasks as its own, and could act on them. | `hc schema` (`ListResult.terminals`, `SubscribeResult.terminals`); seen on the developer's laptop with the mini added (2026-12-02) |
| `hello` with `framed: true` switches to frames: `[channel u32 LE][kind u8][len u32 LE][payload]`. Channel 0 carries JSON-RPC. `hello` lists the features `attach` and `events`. | Script (DATA, CREDIT, CLOSE, RESIZE used) |
| The other frame kinds are FOCUS, FACTS and AUTOMATIC_INPUT. | Docs (`schema/README.md`) |
| `terminal.run` takes argv, `cwd`, a `name` and labels, and returns once the program runs. | Script |
| `terminal.run` refuses a `name` that a live terminal already has: JSON-RPC error -32000, `a live terminal is already named "…"`. Names are at most 32 characters, so a long Task title and its shell's `<title>-sh` cut to the same name. `HerdrBackend` adds `-2`, `-3`… within the 32. | Seen on the developer's host (2026-11-25); the backend contract checks it |
| `terminal.attach` with `cols` and `rows` opens a stream. It starts with a first paint that holds the current screen and the latest OSC 7501 report. The program's raw output follows. | Script |
| The first paint also holds the history asked for and the title. | Docs |
| A program's OSC 52 (a clipboard write) reaches a live viewer unchanged. A later attach's first paint leaves it out (`codex-clipboard.md`). | Script (2026-12-09) |
| Bytes sent as DATA on the stream reach the program. | Script |
| The size given to `attach` is the program's size. A RESIZE frame changes it, and the program sees the new size. | Script |
| "The last active viewer sets the size"; an `observe` viewer never does. | Docs |
| A stream starts with 256 KiB of credit. The viewer returns CREDIT for the bytes it consumed. A viewer more than 4 MiB behind gets a fresh paint instead of the backlog. | Docs |
| A program's OSC 7501 report (`ESC ] 7501 ; state=done:app=x ESC \`) shows in `terminal.get` as `status`. | Script |
| herdr-core never infers a state from the screen. | Docs |
| `terminal.get` and `terminal.list` report the program's `pid` while it runs, and `status_ms`: when its OSC 7501 state last changed, in ms since the Unix epoch. The host resource report (ADR 0105) groups processes by the pid and shows an idle agent's time from `status_ms`. | Script, `hc schema` (0.1.21) |
| Claude Code (2.1.330) sends OSC 7501 by itself, with no hooks: herdr-core shows `reported: true` and `status: {app: "claude-code", state: "working"}` for a running session, and `done` after a turn. Its `msg` is the current activity text, so it counts as conversation content (invariant 5). | Seen by hand on running sessions |
| `events.subscribe` with a label filter sends events on their own channel. The first is `created`; `status` and `size` follow. | Script |
| The full event list: `created`, `lost`, `restarted`, `keep`, `finished`, `removed`, `status`, `turn`, `title`, `labels`, `size`, `doc`, with a `heartbeat` every 15 s and `missed` plus a snapshot for a subscriber that fell behind. | Docs |
| `terminal.kill` ends the program, and the stream closes with `{"reason":"killed"}`. `terminal.rm` then removes it. | Script, `make test-herdr` |
| An agent run through a `/bin/sh -c '…'` wrapper does not end on the signal when killed: the wrapper exits with code 129 (128 + SIGHUP), so the exit has a code, not a signal. muxa marks the agents it ends itself (pause, close) and makes no Failed item for them. | Seen on the developer's host: every pause made a Failed item "exited with code 129" (2026-11-29) |
| herdr-core has no panes or splits. The Herdr app groups terminals by the labels `herdr.space` and `herdr.tab`. | Docs (Herdr app) |

Not checked: programs surviving `hc server restart` (the docs say "programs keep running"), what survives a reboot, and two viewers changing the size in turn. Codex sends OSC 7501 by itself, `done` included (`docs/findings/shared-library.md`, T2, 2026-12-04).

The script uses the user's own herdr-core. It adds two labelled terminals and removes them. Run it by hand with `MUXA_REPRO_HERDR=1`; CI skips it.

### Sessions and versions

| Fact | Source |
|---|---|
| `HC_SESSION=<name>` (or `hc connect --session <name>`) reaches a separate core with its own state folder, `~/.local/state/herdr-core/<name>/`. Any `hc` command for a session that has no core starts one, even `hc server status`. `HC_SESSION=<name> hc server stop` stops only that core. The `default` session's core and its terminals are not touched. | Seen on the developer's host (0.1.21, 2026-12-02) |
| Each release has `releases.herdr.dev/core/<version>/manifest.json` with a `generation` number and a URL and sha256 for each target; `core/latest.json` names the latest (0.1.23, generation 1, on 2026-12-02). `hc update` refuses a release of another generation without `--force`. On macOS the build is a signed `Herdr Core.app`. | herdr's `install.sh`, `hc update --help` |

Not checked: whether `hc connect` of one version attaches to a core of another version in the same generation. A probe needs a second version's build, run under its own `HC_SESSION`. It was not run (2026-12-02). Until it is, the host check reports another version as a warning, and `install.sh` keeps an `hc` it finds.

## Rex

Checked by hand with the CLI bundled in the macOS app.

| Fact |
|---|
| `rex new <label> --cwd <dir> --keep-open --json -- <cmd>` returns the session id and its block ids. `rex capture -s <session> --trim` prints the screen. `rex block call <method>` reaches each terminal's methods: `process` (pid, cwd, last exit), `size` (size, owner, each client's wanted size), `program_status`, `write`, `resize`, `list_dir`, `download_begin`. |
| `rex api list` documents about 90 control methods, with input and output schemas from `rex api describe`. |
| The live output stream is `data.connect`, a one-time ticket for the `rex.data.terminal.v1` subprotocol. Its frame format is not documented, and `rex block stream` answers `command "rex block stream" is not implemented`. |
| A terminal's size applies when the caller owns the block or no client does (from `rex api describe`). |
| `client.key` gives the server's Lua key bindings the first chance at a key (from `rex api describe`). |
| Built-in Tailscale is off by default. With `allow_tailnet_members: false`, only the Tailscale user who signed the server in may connect (from `rex api describe`). |
| Rex documents the same OSC 7501 format. A report in a wrong format was ignored; a correct one was not tried. |
| Rex lists clients for macOS, iOS (testers only) and the web. There is no Android client. |

## tmux

ADR 0067 replaces tmux. Its facts stay in `docs/findings/tmux-control-mode.md` until the tmux code is removed.
