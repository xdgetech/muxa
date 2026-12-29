# 0147: The user sets the width of Chat beside a Thread

## Status

Proposed (2026-12-29). Extends ADR 0132 §6. Mac only.

## Context

- Chat beside a Thread was 360 points wide on every window. A long reply was hard to read there, and most of a large window stayed with the page.
- A long conversation is slow to lay out at a new width. With 300 rounds, one step of a live resize stopped a release build for 0.04 to 1.1 seconds.
- SwiftUI's `List` keeps its scroll offset when its width changes, not its row. In the same conversation, one drag moved the reader by about 90 rounds.

## Decision

1. **Chat starts at half of the Thread's page**, without the list of Projects. The user drags the edge. A double-click on it goes back to half.
2. **The app keeps one share of the width**, for every Thread and Project and for the next start. A share fits any window size.
3. **Chat keeps at least 360 points and the page 400.** Chat is a sheet when the page and Chat together have less than 760 points. A window too small for the share does not change it.
4. **Only a line follows the drag.** The columns change once, when the user lets go.
5. **A conversation keeps its place when its width changes**: its end, or the message at the top. SwiftUI has no way to ask for this, so the app moves the `NSTableView` under the `List`. This is true for every Chat on the Mac.
6. **The page picks its layout by its own width.** Below 560 points, as on the iPad, Open Task and Mark Done are in the ⋯ menu and the main button is above the field.

## Alternatives

- **Resize live:** it stops during the drag, as measured above.
- **`HSplitView`:** it resizes live, and it does not keep a share or go back to half.
- **A width for each Thread:** the user would set it again and again.

## Consequences

- On a 1440 point window at half, the page has 550 points, so Open Task and Mark Done are in the ⋯ menu while Chat is open.
- If a later macOS builds `List` without `NSTableView`, a conversation loses its place on a resize, as before.
