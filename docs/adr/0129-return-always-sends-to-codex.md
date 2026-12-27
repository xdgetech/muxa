# 0129: Return always sends to Codex

Status: accepted. Extends ADR 0072.

## Context

A message from Chat to Codex sometimes stayed in its composer with a new line at the end. Codex guesses that fast characters are a paste, and reads the Return after them as a new line. It times the characters as it handles them, so a long line outlasts the 200 ms muxa waits before Return. Typing in the pane fails the same way when keys arrive together (`docs/findings/codex-input.md`).

## Decision

1. Every Codex that muxa starts gets `-c tui.disable_paste_burst=true`. Return then always sends. It wins over the user's own `config.toml`.
2. A message to a terminal whose program reports `codex` (OSC 7501) goes as a bracketed paste, one line too. Return follows as a write of its own. Other agents get what they got before.
3. The iPad, iPhone and Android panes paste as the Mac's SwiftTerm does: marked when the program asked for it (mode 2004, which Codex sets), else with Return for each new line. A control character becomes a space. Before, they sent the text unmarked, and only Codex's guess kept its lines together.

## Alternatives

- A longer wait. No value is safe: the time grows with the text and the host's load.
- Only the bracketed paste. It does not cover typing in the pane, or the apps already installed.
- Only the option. It does not cover a Codex that muxa did not start.
- A bracketed paste for every agent. Claude Code works as it is, and this was not checked on it.

## Consequences

- A Codex Task started before this change keeps the guess until it restarts. An updated app's Chat still sends to it.
- A Codex the user starts by hand in a shell keeps the guess for typing in its pane.
