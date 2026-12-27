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

## Consequences

- A search of the screen does not find what is folded.
- What the user opened folds again when they come back to the Thread. On Android the opened list stays.
- Alternatives not taken:
  - The newest first: the History would then read against Chat and the plan.
  - Load older entries while scrolling: the way to the end of the page stays as long.
