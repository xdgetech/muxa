# Codex's copy under muxa: verified facts

ADR 0116 relies on these facts. Checked on a Mac on 2026-12-09: Codex 0.174.0, herdr-core 0.1.21, SwiftTerm 1.99.1, JediTerm 3.76.

## Codex

| Fact | Source |
|---|---|
| `/copy` and `Ctrl+O` copy Codex's last message. The text is written as is: lines and Japanese stay. | Seen by hand, below |
| Codex picks its clipboard route from its environment (`ClipboardCapabilities::detect` in `codex-rs/tui/src/terminal_capabilities.rs`). In tmux it uses tmux's buffer. With `SSH_TTY`, `SSH_CONNECTION` or `HERDR_ENV=1` it writes the native clipboard **and** sends OSC 52 (`ESC ] 52 ; c ; <base64> BEL`) to `/dev/tty`. Otherwise it writes only the native clipboard, and sends OSC 52 only when that fails. | Source at tag `rust-v0.174.0` (`clipboard_copy.rs`) |
| herdr-core sets `HC_SESSION`, `HC_SCOPE`, `HC_TERMINAL_ID` and `HC_TERMINAL_SOCKET` in a terminal, not `HERDR_ENV`. A terminal of muxa's daemon has no SSH variables. So Codex under muxa wrote only the host's clipboard: the screen said "Copied last message to clipboard", and the client got nothing. | Seen on a throwaway core (`HC_SESSION`), below |
| With `HERDR_ENV=1`, `Ctrl+O` sent one OSC 52 on the attach stream. It decoded to exactly `一行目 こんにちは\n二行目 copy`. The host's clipboard got the same text. | Seen on a throwaway core, below |
| Codex refuses an OSC 52 copy over 100,000 bytes of text. | Source (`OSC52_MAX_RAW_BYTES`) |

The run by hand: Codex in a throwaway core (`HC_SESSION=muxa-probe-codex`), in a scratch folder, asked for a two-line reply. After its OSC 7501 `done`, the viewer sent `0x0f` (`Ctrl+O`) and searched the stream after it for OSC 52. It was run once without `HERDR_ENV` and once with `HERDR_ENV=1`.

## herdr-core

| Fact | Source |
|---|---|
| A program's OSC 52 reaches an attached viewer unchanged, in the raw output. | Script (`scripts/repro/herdr-core-api.sh`) |
| A later attach's first paint does not hold an earlier OSC 52. | Script |

## The clients

| Fact | Source |
|---|---|
| SwiftTerm decodes an OSC 52 write and calls `clipboardCopy(source:content:)` with the decoded bytes, on the Mac and on iOS. A read (`?`) calls `clipboardRead`, whose default returns `nil`: no reply is sent. | SwiftTerm `Terminal.swift` `oscClipboard`, `TerminalViewDelegate.swift` |
| JediTerm 3.76 handles OSC 0, 1, 2, 7, 8, 10, 11, 104 and 1341, and ignores OSC 52. | `javap` of `JediEmulator.doProcessOsc` |
