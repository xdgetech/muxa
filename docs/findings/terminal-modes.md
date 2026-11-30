# Terminal modes and scrolling: verified facts

An agent on the alternate screen keeps its history itself. A viewer scrolls it only by sending wheel reports, and only while it knows the program asked for them. Checked on a Mac on 2026-11-30: Claude Code 2.1.332, SwiftTerm 1.99.1, herdr-core 0.1.21.

| Fact | Source |
|---|---|
| Claude Code with `"tui": "fullscreen"` sets `?1049h` and the mouse modes `?1000h ?1002h ?1003h ?1006h` when it starts, and again on every SIGWINCH. | A pty probe, no herdr-core |
| Claude Code fullscreen scrolls its history on SGR wheel reports (`ESC [ < 64 ; col ; row M`) and on PageUp. | A pty probe |
| herdr-core's first paint turns every mouse mode off, then sets the program's modes again: a viewer that attaches later knows them. | `scripts/repro/herdr-core-api.sh` (run by hand, 2026-11-30) |
| An SGR wheel press sent as DATA reaches the program unchanged. | `scripts/repro/herdr-core-api.sh` (added 2026-11-30, not yet run against herdr-core) |
| SwiftTerm's Mac view sends one SGR wheel report per notch while a mouse mode is on. On the alternate screen without one, it sends Up and Down arrows (alternate scroll mode is on by default). | A scratch harness on SwiftTerm 1.99.1 |
| SwiftTerm 1.99.1 keeps the terminal's mouse mode internal: an app cannot read it from the view. So the iOS pane tracks the modes from the output itself (`MuxaSession.TerminalMouse`). | SwiftTerm source |
| JediTerm reports the modes it parsed through `TerminalDisplay.terminalMouseModeSet` and `setMouseFormat`, and encodes wheel presses with `TerminalMouseEventEncoder`. Its `SCROLLDOWN` is xterm's button 4 (report 64, toward older lines). | `PaneScreenTest` |
