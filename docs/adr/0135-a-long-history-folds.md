# 0135: A long History folds

## Status

Accepted by the developer (2026-12-27). Adds to ADR 0132.

## Context

- A Thread's History has up to 200 entries, the oldest first. A review can fill several screens alone.
- The user had to scroll through all of it to read what was said last.

## Decision

1. **More than 7 entries show as the first one and the newest 5.** One line between them says how many are out of sight and opens them. The first entry stays because it says what the user asked for.
2. **A long entry shows its first 8 lines or so**, with Show More.
3. The order stays the same, and nothing is removed on the host.
4. **The Apple apps open 20 entries for each click, the newest first, and never use a lazy stack here** (2026-12-27). A lazy stack makes a row again when it comes back on screen. The row starts at its full height and then folds, so the page changed its height while it scrolled.
   - A Mac hung in the middle of a History. Its hang report shows SwiftUI in `GraphHost.flushTransactions`, updating a lazy layout's items again and again, at 41 GB of memory. The report does not name the view. The hang itself was not reproduced; the changing height was.
   - A lazy stack that keeps each row's height outside the row still jumped by up to 10,000 points with 200 entries.
   - All 200 entries at once stop the page for seconds. 20 more take under a second, also when most are open.

## Consequences

- A search of the screen does not find what is folded.
- What the user opened folds again when they come back to the Thread. On Android the opened list stays.
- Alternatives not taken:
  - The newest first: the History would then read against Chat and the plan.
  - Load older entries while scrolling: the way to the end of the page stays as long.
