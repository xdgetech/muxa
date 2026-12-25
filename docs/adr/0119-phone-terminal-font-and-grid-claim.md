# 0119: A phone's terminal font, and the shown pane claims its grid

## Status

Proposed (2026-12-16). Amends ADR 0020 (Apps: the compact default font) and applies ADR 0067 decision 7 to the clients.

## Context

- On an iPhone the terminal was too small to read, and an agent's question and options overprinted other text.
- A compact window computed its grid at 10 pt (sp), ADR 0020's phone default. On a 390 pt wide phone that is about 63 columns of small text.
- The clients render output at their own grid. On `paint` they reset the emulator to the grid they asked for; protocol v2 does not tell them the terminal's real size.
- herdr-core gives the terminal the size of its last active viewer (`docs/findings/session-backends.md`). A client sent RESIZE only when its own grid changed. When another device resized the terminal later, a phone kept rendering output laid out for that device's width into its narrower grid, so lines overprinted each other. Two viewers resizing in turn is not checked against a real herdr-core.

## Decision

1. **A compact window computes its grid at 12 pt (sp)**, on iOS and Android. Regular and Medium/Expanded stay at 13 pt. The 9 pt floor stays.
2. **The pane the user looks at claims its grid.** When a terminal pane becomes the shown one (the Terminal segment, a Task opened on Terminal) and when the app returns to the foreground, the client sends RESIZE with its current grid, even when the grid did not change. The program redraws at this device's size.
3. **The screen takes the grid it sends.** A RESIZE gets no paint (PROTOCOL-v2), so a client resizes its own emulator to the new grid when it sends one, as Android did. The iOS app did not: when the keyboard, a rotation or Chat's keyboard over the pane changed the grid, it fitted the old grid into the new room with a smaller font, and the program's redraw for the new size overprinted it.
4. No wire change. The server still forwards RESIZE as before.

## Consequences

- A phone shows about 52 columns at a readable size. Claude Code and Codex wrap their menus to that width.
- Picking up the phone makes the terminal the phone's size again, as typing on the laptop takes it back (ADR 0020). A laptop that watches without typing keeps the phone's size until it resizes or types.
- Output that arrives while another device holds the size can still overprint until this device claims it. Telling clients the real size needs a wire change; it is left until a two-viewer probe on herdr-core shows it is needed.
- The emulator keeps its lines across a resize until the program redraws. SwiftTerm takes the new grid from its frame, without the soft reset of its `resize`, so the program's modes (cursor keys, mouse) stay.
- Alternatives not taken:
  - Render at the terminal's real size, scaled to fit: needs the size on the wire, and a laptop's grid on a phone is unreadable (ADR 0020).
  - Resize on every input: herdr-core already treats the typing viewer as active.
  - Let the user pick the phone's font size: the device's terminal settings hold only a font on iOS. A size setting is a separate change.
