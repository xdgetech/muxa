# 0116: A program's clipboard writes reach the client

Status: accepted. Extends ADR 0099.

## Context

Codex's own copy (`/copy`, `Ctrl+O`) did not reach the client's clipboard. Under muxa, Codex wrote only the host's clipboard. It sends OSC 52 to its terminal only over SSH, in tmux, or with `HERDR_ENV=1`, and herdr-core sets none of these (`docs/findings/codex-clipboard.md`). The iOS pane dropped OSC 52, and Android's JediTerm ignores it. Only the Mac pane wrote it to the clipboard.

ADR 0099 covers the user's own selection and ⌘C. That route does not change.

## Decision

1. `HerdrBackend` runs every terminal with `HERDR_ENV=1`, unless the launch sets it. muxa's terminals are viewed through herdr-core, as the Herdr app's are, so programs that check it forward clipboard writes to the viewer. This covers a Task's agent, its shells, Bots and Routine runs, and Codex started by hand in a shell. Codex still also writes the host's clipboard.
2. Each client puts an OSC 52 write on its own clipboard: the Mac and iOS through SwiftTerm's `clipboardCopy`, Android through `ClipboardWrites` in `:terminal`. The text is UTF-8, with its lines kept.
3. A client never answers an OSC 52 read (`?`). The host's clipboard is never read or synced.

## Consequences

- A program in a muxa terminal can replace the client's clipboard while a client has its pane attached. It cannot read the clipboard.
- A write reaches only the clients attached at that moment. herdr-core does not replay it in a later first paint. A resumed attachment gets it when the write was in its parked buffer.
- A Task started before this change keeps its old environment until it restarts.
- Another program that checks `HERDR_ENV` also sees it. None of the agents muxa runs do, other than Codex (Claude Code 2.1.340 does not contain the name).

Verify with `muxa-herdr`'s unit test, `scripts/repro/herdr-core-api.sh` (OSC 52 passes through), the demo servers' `Ctrl+O` in the Codex pane, and the UI tests that read the clipboard back on the Mac, iPad and Android.
