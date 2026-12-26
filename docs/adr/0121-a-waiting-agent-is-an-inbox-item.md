# 0121: An agent that waits on the user is an Inbox item

## Status

Accepted by the developer (2026-12-26), built. Changes ADR 0066 decision 3. Wire: `waiting` on an `Item`.

## Context

- ADR 0066 decision 3 keeps a waiting session out of the Inbox: it shows as Needs you. The reason was that a question lasts minutes and is answered in the session, and that such notices filled the old list.
- The Inbox is now meant to be the place where the user answers everything. An agent that waits is what stops the work, and today the user must leave the Inbox to find it.

## Decision

1. **A Task's agent that reports `blocked` or `waiting` has one open item.** The state comes from the program (invariant 6), never from screen content.
2. **The host removes the item when the agent goes on, ends or is paused.** It does not go to Done: the user did not finish it, and Done would fill with answered questions. This keeps the list short, which was ADR 0066's concern.
3. **The apps show it as Blocked**, with the agent's question and the options its adapter checked, the same card as in Chat. Only the user picks one (invariant 7, ADR 0009). A menu that no adapter checked offers Open in Focus.
4. **On the wire it is not a new `kind`.** The Swift and Kotlin apps refuse an unknown `kind`, and one such item would hide the whole Inbox in an older app. The item is a `decide` item with a new optional field, `waiting`. An older app shows a Decide item.
5. **Needs you stays in the Task lists.** Home does not list the same agent twice.
6. **Bot talks and Routine runs are left out at first.** Their pages show their waiting state already (ADR 0086).

## Consequences

- The user answers a waiting agent without leaving the Inbox.
- An agent that asks often adds and removes items often. If that disturbs the list, a short delay before the item is the first thing to try.
- Alternatives not taken:
  - Keep Needs you apart from the Inbox: the user has two places to check.
  - Move the item to Done when the agent goes on: see decision 2.
