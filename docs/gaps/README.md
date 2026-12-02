# Known gaps

What is built but not verified, and what is left after the F phases and their follow-ups (2026-11-22). `docs/plan.md` stays the roadmap; this list is the open edges. Remove a line when it is done.

## Needs a human

- **Store release blockers** (ADR 0111): K1 to K5 in `docs/plan.md` are built. A human must also:
  - get a Developer ID certificate and notarization credentials, then run `make release-mac` (`store/RELEASE.md`, The Mac app) and attach the DMG and the cask;
  - make the listing text say that a host is needed and link to the README's Setup.
- **Set Up This Mac** (ADR 0111, K5): never run. On a Mac without muxa, install the notarized DMG, choose Set Up This Mac, and check that Login Items lists Muxa, the Connect screen connects, and the daemon starts again after a restart. Then on a Mac with `muxa-bridge daemon install`'s LaunchAgent, stopped: Set Up replaces it. Also unknown: whether `SMAppService` registers from an ad-hoc signed build (`make build-mac-app` without `MAC_SIGNED=1`).
- **Mac UI tests** (`make test-mac-app`): macOS times out with "Timed out while enabling automation mode". Allow UI automation once (`automationmodetool`), then run them.
- **`make test-herdr`**: the live herdr-core suite, humans only.
- **App name**: `store/*/name.txt` and `title.txt` still say "AI agents in tmux". The rest of the store text is current.
- **Store screenshots** of Home and Focus: none exist; take them by hand (`store/RELEASE.md`, Screenshots). The captions in `apple/Muxa/Art/frame-screenshots.swift` still describe the v1 screens.
- **Install**: `make install`, then `muxa-bridge daemon install` to rewrite the service file without the old tmux flags.
- **The first release** (ADR 0111, K2): push the tag `v<version>`, check the draft release that `.github/workflows/release.yml` makes, and publish it. The README's install line works only after that. Then create the tap repo `xdgetech/homebrew-muxa` and copy the release's `muxa.rb` into its `Formula/`. The Linux and Intel Mac builds have not run yet.
- **Get started on a real host** (ADR 0111, K4): connect to a host with no Workspace, add one from a suggested folder, log Claude Code in from the phone, and start the first Task. Also connect to a host without `hc`: Get started shows the terminal engine's fix and Start is off. Tested only against the demo's empty host.
- **The first connection** (ADR 0111, K3): set up a phone against a host without muxa and tap Install for Me, against a host with muxa in `/opt/homebrew/bin`, and against a Mac with Remote Login off. The probe script and the error mapping are tested only off-device; exit 127 is not checked against a real sshd.
- **Migration from v1**: after `make install`, `muxa-cli v2 migrate-v1 --dry-run`, then without `--dry-run` (ADR 0076). Not run on a real state dir yet.

## Built on an assumption (check on a real host)

- **Codex Chat** assumes the Codex process keeps the Task folder as its working directory (`src/agents/codex.rs`). No row in `docs/findings/` yet. The Linux `/proc` cwd path has not run.
- **MCP config**: Claude Code expands `${VAR}` in `.mcp.json`; that it does the same in a `--mcp-config` file is assumed (`docs/findings/claude-code-mcp.md`).
- **claude.ai connectors** under `--strict-mcp-config`: unknown whether they still load. Only workspaces that list `[[workspace.mcp]]` get the flag.
- **Bracketed paste** for multi-line Request changes: unverified for Claude Code and Codex, so the apps send one line only (ADR 0072).
- **`claude --continue`** in an adopted place resumes the newest conversation whose `projects/` folder name is the folder with every non-alphanumeric as `-`. That Claude Code picks the same one is assumed from `docs/agents.md`, not probed.
- **The agent check** for an adopted place knows `claude` and `codex` by their process names only; an agent run under another name (for example through `node`) is not seen.
- **Terminal names**: herdr-core gets a slug of the Task title (`Name::from_title`). Whether it requires names to be unique is not probed; two Tasks with the same title would then fail to start. A title with no ASCII letters gives no name.
- **Japanese input in the terminal**: claimed in the store text, not re-checked on a device after D4.

## Not built

- **Android Settings** do not edit `direct_writes` (the Routines gate's and a Routine's) or a Routine's `project`; they keep them as the file has them. iOS and the Mac edit `direct_writes`.
- **Codex**: no MCP servers, no Routines (whether Codex sends OSC 7501 by itself is unchecked), no approval prompt in Chat.
- **The Android demo's Start Task line** comes from the demo's fixed `workspaces`, so a connection added in the demo's Settings does not show there.
- **Edit Routine** on a Failed item (`docs/next.md`), in every app.
- **Adding a place** to an open Task.
- **Review from a draft PR**: only a passed check or the user makes a Review item. Approve's "merged" is by ancestry, so a squash-merged branch needs Remove anyway.
- **A restarted agent** (Retry) is not in plan mode and does not continue the old conversation, also in an adopted place.
- **ADR 0043's worktree list files** (`<state dir>/../worktrees/`) are not read by the migration; they stay on disk.
- **Push** for Needs you while the app is closed (ADR 0066, a relay).
- **QR pairing** of a phone with a Mac host (ADR 0111 item 9): not built; it may follow 1.0.
- **The Mac app's daemon after an app update** keeps running the old binary until it restarts. The host check warns and names `daemon restart` with the app's path; the app does not restart it by itself.
- **The Mac app's notices** do not list the bundled `hc` (Apache-2.0) and its version yet.
- **A Routine run in a folder Claude Code does not trust** waits on the trust dialog until the 2 h limit.
- **Agent state age** (invariant 6) is not reported.

## Tests missing

- **`ScreenshotTests.testPagesAndSheets` hangs** on the iPad simulator: after it taps `focus.pane`, XCUITest waits for the app to go idle and never stops, so `make test-app` does not finish. It hangs the same on commit 404730e5. Until it is fixed, run the suite with `-skip-testing:MuxaUITests/ScreenshotTests`.
- `MacNextTests` has the Settings and Remove anyway tests of `NextTests`, but they have not run: macOS UI automation needs a human to allow it once.
- `BridgeHost::prepare` is long; the adapters' and runner's MCP paths are tested, the shape is not refactored.
