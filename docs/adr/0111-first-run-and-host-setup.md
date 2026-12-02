# 0111: First run and host setup

Status: accepted (2026-12-02; proposed 2026-12-01). It extends ADR 0067 (herdr-core), ADR 0070 (the Mac app) and ADR 0074 (Settings from the apps).

## Context

muxa needs a host before any app does more than Try the Demo. There are two patterns:

- **Without a remote:** one Mac is the host and the client. The Mac app reaches "This Mac" through `server.sock`.
- **With a remote:** an always-on Mac mini or Linux machine is the host. An iPad, iPhone, Android device or Mac connects over SSH, often through Tailscale.

A new user cannot set up either pattern without reading the source (checked 2026-12-01):

1. **The host builds from source.** `make install` needs the repo and a Rust toolchain. There is no prebuilt binary, release workflow, install script or Homebrew formula.
2. **herdr-core has no pointer.** The README says only "`hc` on the `PATH`". ADR 0067 says muxa pins the herdr-core version it was tested with, but nothing pins it. herdr-core is Apache-2.0 and has its own installer (`releases.herdr.dev/core/install.sh`).
3. **Every failure looks the same.** The apps say "The connection was lost: the connection closed" in all of these cases:
   - Without `hc`, the daemon closes the client's socket without a frame (`crates/muxa-bridge/src/v2/mod.rs`, `accept`).
   - Without the daemon, `muxa-bridge connect` writes the reason to stderr, and both apps drop stderr.
   - Without `muxa-bridge`, the SSH command exits with 127.
4. **The daemon's `PATH` is the one from `daemon install`.** An `hc`, `claude` or `codex` installed later in a new folder is not found until the next `daemon install`.
5. **The first remote connection does not check the host.**
   - Logging in with the password once and adding a restricted key works.
   - The key's forced command is the fixed path `~/.local/bin/muxa-bridge`, so a Homebrew install breaks it.
   - The key is added before anything checks that the bridge exists.
6. **The Mac hides the host it could be.** "This Mac" is shown only when `server.sock` exists. A Mac without the daemon gets no hint.
7. **A host with no Workspace explains nothing.**
   - The Inbox says "Nothing to do." and Tasks says "No Tasks run".
   - The agent is a free-text "Agent command".
   - Android's Start Task still says to edit `workspaces.toml` on the host.
   - A missing agent CLI shows as a Failed item, "It exited with code 127."
   - A logged-out agent shows its login screen only inside the Task's terminal.
8. **The Mac app's distribution is not decided.** ADR 0070 does not say whether it ships through the App Store. The app is not sandboxed.

## Decision

### Distribution

1. **The Mac app ships outside the Mac App Store**: signed with Developer ID, notarized, as a DMG and a Homebrew cask.
   - A sandboxed app passes its sandbox to every child process. The daemon, `hc`, the agents and their shells would then be unable to read the user's repos.
   - A client-only App Store build can follow later. It is not part of 1.0.
2. **The Mac app carries the host.**
   - `muxa-bridge` and the pinned `hc` live in `Contents/Helpers`, signed with the app.
   - "Set up This Mac" registers a LaunchAgent from the bundle with `SMAppService.agent`. macOS lists it in Login Items, where the user can turn it off.
   - The app's LaunchAgent has the CLI's label, `tech.xdge.muxa.daemon`, so the host check and `daemon restart` find either one.
   - When the CLI's `tech.xdge.muxa.daemon` plist already exists, the app offers to replace it. It does not run a second daemon. Set Up runs the bundled `muxa-bridge daemon uninstall` first, then registers its own.
   - The daemon runs the `hc` beside its own binary when `MUXA_HC` is not set, else the `hc` on its `PATH`. The same rule finds the `hc` that `install.sh` put in `~/.local/bin`.
   - The app does not set `HOME`, `PATH` or `SHELL` for the LaunchAgent. The daemon takes the home folder from the password database when `HOME` is missing, and `PATH` from the login shell (item 5).
3. **A headless host gets one install line.**

   ```
   curl -fsSL https://github.com/xdgetech/muxa/releases/latest/download/install.sh | sh
   ```

   It works on macOS (arm64, x86_64) and Linux (x86_64, arm64):
   1. It puts `muxa-bridge` and `muxa-cli` in `~/.local/bin`, the apps' default path.
   2. It puts the pinned `hc` there when no `hc` is found.
   3. It runs `muxa-bridge daemon install`.
   4. It runs `muxa-bridge doctor`.

   A Homebrew tap installs the same binaries. Its formula comes with each release, and its caveats give the pinned `hc` line, `daemon install` and `doctor`. `make install` stays for developers.
4. **herdr-core is pinned.**
   - One constant names the tested version.
   - Another version is a warning in the host check, not a refusal.
   - `MUXA_HC` still picks the binary.

### The host check

5. **The daemon reads `PATH` when it starts.** It asks the user's login shell once (`$SHELL -lc 'printf %s "$PATH"'`) and adds what is new to the recorded `PATH`. A program installed later is found after a restart. `daemon install` records `SHELL` beside `HOME` and `PATH`; a service file without it uses `/bin/zsh` on macOS.
6. **One host check, in `muxa-bridge`.**
   - It is served as `muxa-bridge doctor [--json]` and as the protocol v2 request `host-check`.
   - Each check has an `id`, a `state` (`ok`, `warn`, `fail`), a `title`, a `detail`, and a `fix`. The `fix` is text plus an optional command to copy.
   - The checks:
     - the daemon and its LaunchAgent or systemd unit;
     - `hc`: found, its version against the pin, the protocol generation and features;
     - `git`;
     - `claude` and `codex`: found, and whether a login exists: Claude Code's `~/.claude/.credentials.json` or its Keychain item, Codex's `~/.codex/auth.json` (no secret is read);
     - on macOS, whether the user is logged in at the screen (the owner of `/dev/console`). Without that login the Keychain stays locked. `security show-keychain-info` cannot tell, because it fails in every background session;
     - whether sshd answers on port 22 (Remote Login);
     - the state dir is writable;
     - each Workspace root is readable (on macOS, `EPERM` names the privacy setting to grant);
     - the build disk;
     - on Linux, lingering, and that secrets have no store there;
     - the number of Workspaces.
   - The reply also carries `suggested_roots`: existing folders under the home folder that hold git repos, from `~/Projects`, `~/src`, `~/code`, `~/dev`, `~/work` and `~/git`.
   - No env value, secret or file content is reported.
7. **A failure reaches the app as a frame.**
   - Without `hc`, the daemon still sends `welcome`, with `backend` null. It then answers `host-check` and the Settings requests. Every other request gets `error` with code `backend`.
   - `muxa-bridge connect` writes an `error` frame with code `daemon` to stdout when it cannot reach `server.sock`.
   - The apps name the cause:
     - exit 127 on the first connection: "muxa is not installed on this host";
     - a refused SSH port: "Turn on Remote Login (System Settings › General › Sharing) or start the SSH server".

### The first connection

8. **The first remote connection checks the host before it adds the key.**
   - The password session runs one fixed script. The script finds `muxa-bridge` (the login shell's `command -v`, then `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin` and the Mac app's `/Applications/Muxa.app/Contents/Helpers`) and prints its absolute path and `doctor --json`.
   - The key's forced command uses the path found. A path with spaces or shell characters is refused. A bridge command the user typed is kept and not probed.
   - Without the bridge, the app shows "Install muxa on <host>" with the install line and three actions:
     - "Install for me" runs that fixed line in a new login with the same password. The app holds the password only while this sheet is open.
     - "Copy".
     - "Check again".
9. **A Mac host pairs a phone with a QR code.**
   - The QR code holds the address (the Tailscale name when there is one, else `<name>.local`), the user, the port, the bridge path and the host key's fingerprint.
   - Scanning it fills Add Host and pins the host key. The password is still asked once.
   - Remote Login must be on. The host check says when it is off and opens that Settings pane.

### First run in the apps

10. **Get started replaces the empty Inbox while the host has no Workspace**, in every app. It also opens on a host without a terminal engine, where the app does not `watch` and loads only the Workspaces. It has three steps:
    1. **Host check:** only the checks that are not `ok`, each with its fix. The agents and the Workspaces are left out, since steps 2 and 3 cover them.
    2. **First Workspace:** a name and a root folder. The suggested roots are offered first, and any path can be typed. It sends the existing `settings-update` op that adds a Workspace.
    3. **Agent:** Claude Code or Codex, each marked as installed or not and logged in or not. The host check tells them apart: a missing agent's fix has an install command, a logged-out one's has none.
       - "Log in" opens the login terminal of ADR 0103. That terminal belongs to a subscription, so the agent's default login (`~/.claude` or `~/.codex`) first becomes a subscription named `claude` or `codex`, unless one already has that folder. A Workspace without `subscriptions` still runs on the default login.
       - The choice sets `[workspace.agent] command`.
       - "Start your first Task" opens Start Task with that Workspace picked and closes Get started. A Close button also closes it; it opens again on the next connection while the host has no Workspace.

    With several hosts connected (ADR 0109), each host keeps its own Get started. The card shows the first connected host that needs it, acts on that host's settings and Workspaces, and opens Start Task on it.

    The Workspace's settings get the same Claude Code / Codex / Custom picker in place of the free-text command. Android's Start Task text matches iOS.

## What blocks the store release

These are added to `docs/gaps/README.md`.

**Must be built** (phases K1 to K5 in `docs/plan.md`):

- K1: the host check, `welcome` without `hc`, the connect error frame, and `PATH` at start.
- K2: the release workflow, `install.sh`, the pinned `hc` and the tap.
- K3: the first remote connection.
- K4: Get started and the agent picker.
- K5: the Mac as host, Developer ID signing, notarization, the DMG and the cask. QR pairing may follow 1.0; it was left out of K5.

**Needs a human:**

- A Developer ID certificate and notarization credentials.
- The app name, which still says "tmux".
- The store screenshots.
- The listing text: it must say a host is needed and link to the README's Setup, which is rewritten around the install line.

A headless Mac mini with FileVault is not a blocker. FileVault turns off auto-login, so after a restart the disk must be unlocked first. The developer checked this on their mini (2026-12-02): after a restart and the unlock, the daemon started by itself and Claude Code used its login. Claude Code also logs in on a headless Linux host. The Setup text says to unlock FileVault after a restart. The host check still reports "no GUI login: the Keychain is locked" if it finds that state.

## The mock

The first-run screens are mocked outside the repo, like the other design mocks: the phone's welcome, Add a Computer, the install sheet, the host check and Get started, then the Mac's "Set up This Mac" and "Connect a phone". Ask the developer for the link.

## Consequences

- A user with a Mac sets it up from the app alone. A user with a headless host runs one line in a terminal, or taps "Install for me" on the phone.
- The project has binaries to release, sign and host. Every release tag builds four host targets. A human builds the notarized Mac app on a Mac with the Developer ID certificate (`make release-mac`); the release workflow does not hold that certificate.
- The Mac app holds an `hc` binary from another project. Its license (Apache-2.0) and its version go into the app's notices.
- An `hc` that the Herdr app installed may be a different version. Whether `hc connect` of one version attaches to a herdr-core server of another is not known. A probe can run under its own `HC_SESSION`, beside the user's core (`docs/findings/session-backends.md`). Until it runs, another version is a warning and `install.sh` keeps the `hc` it finds.
- "Install for me" runs a fixed script from muxa's own release. The client never sends a command of its own (invariant 3).
- `welcome` with `backend` null is a wire change. It needs `protocol/PROTOCOL-v2.md`, the Rust, Swift and Kotlin types, and both demo servers.

## Alternatives not taken

- **The Mac App Store with a sandboxed host.** A sandboxed daemon cannot run agents in the user's repos. A temporary exception entitlement for the home folder is not granted for this use.
- **Only point to herdr-core's own installer.** Its latest version may not be the one muxa is tested with.
- **Find the bridge by `PATH` on every connection.** An SSH exec runs a non-login shell, whose `PATH` often lacks Homebrew. The path found once is stored in the key's forced command instead.
- **A welcome screen before the connect screen.** The connect screen already offers Add Host and Try the Demo. The new guidance goes where the user is stuck: the install sheet, the host check and the empty Inbox.
