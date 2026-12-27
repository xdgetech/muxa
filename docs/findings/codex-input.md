# Codex's typed input: verified facts

Chat, Request changes and the terminal pane type into Codex. These facts set how the text and its Return go. Checked on codex-cli 0.180.0, macOS, 2026-12-27, with `scripts/repro/codex-input.sh`: real Codex on a pty, a throwaway `CODEX_HOME` and a local stand-in for the model. "Sent" means the text reached the model within 1.5 s of Return.

| Fact | Source |
|---|---|
| Codex guesses that fast characters are a paste, and then reads Return as a new line. The guess starts when characters come within 8 ms of each other, and holds for 120 ms after the last one. | Source at tag `rust-v0.180.0` (`tui/src/bottom_pane/paste_burst.rs`) |
| It times a character when it **handles** it, not when it arrives ("Raw keys are timed when handled"). So a long text pushes the 120 ms further back. | Source, and the next row |
| Raw text, then `\r` alone after 200 ms: up to 220 characters were sent 5 of 5 times. 300 characters were sent 0 of 5 and 1 of 5 times, and 0 of 3 while Codex worked. 3000 characters and 600 Japanese ones were sent 0 of 5. | *probe* |
| No fixed wait is safe: 3000 characters failed 3 of 3 times at 500 ms and passed at 1 s. The limit moves with the text and the host's load. | *probe* |
| Text and `\r` in one write are never sent, not even 12 characters. | *probe* |
| Direct typing fails too when keys arrive together: 5 ms apart, or the last 6 keys and Return in one read, as after a network stall. Both 0 of 5. Keys 30 ms apart, and a 7-character Japanese commit with Return 30 ms later, were sent 5 of 5. | *probe* |
| A bracketed paste ends the guess. Return after one is sent at any length, even in the same write. New lines inside it stay. | Source (`clear_after_explicit_paste`), *probe* |
| `/status` and `!echo` run when they come as a bracketed paste. | *probe* |
| `-c tui.disable_paste_burst=true` turns the guess off. Every case above was then sent, 5 of 5. | *probe* |
| With it, a raw paste keeps LF as a new line, but CR sends the text before it. Without it, CR was a new line. | *probe* |
| An unmarked paste of 3 lines with tabs sent its first line alone 8 of 8 times with the guess off, and 6 of 8 with it on. | *probe* |
| herdr-core's first paint sets mode 2004 again for a viewer that attaches later, and leaves it off when the program turned it off (herdr-core 0.1.21). | Seen on a throwaway core |
| The key is in the source of 0.165.0, 0.174.0 and 0.180.0. 0.150.0 has only `disable_paste_burst` at the top level. | Source |
| Codex reports `app=codex` with every OSC 7501 state, `idle` at start included. | *probe* |

## What muxa does with it

- Every Codex that muxa starts gets `-c tui.disable_paste_burst=true` (`launch::keep_return`). It covers direct typing, and the apps already installed.
- A message to a terminal that reports `codex` goes as a bracketed paste, one line too (`KeyBytes.message`, `typing::message_writes`). It covers a Codex that muxa did not start, or started before this.
- The iPad, iPhone and Android panes mark a paste when the program set mode 2004 (`KeyBytes.paste`), as SwiftTerm does on the Mac.
- A Codex the user started by hand still guesses while they type into its pane. The user can set `disable_paste_burst = true` under `[tui]` in `~/.codex/config.toml`.
