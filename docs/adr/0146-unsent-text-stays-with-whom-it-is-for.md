# 0146: Unsent text stays with whom it is for

## Status

Proposed (2026-12-29). Extends ADR 0133 and 0145.

## Context

- Each message field kept its text and files in its own screen. The screens of a Project and a Thread are made new for each one, so a look at another Project lost what the user had written.
- Some screens did the opposite: the Chat of a Thread used one text for all of its Tasks, and the Workspace Bot's sheet used one text for all Workspaces. A text could go to the wrong one.

## Decision

1. **The app keeps the unsent text and files in one place, by whom they are for**: the list's field, a Project's field, a Project's Chat, the Bot's sheet by Workspace and Thread, a Thread, a Task's agent, an Inbox item, and a new talk with a Bot. The host is part of the key.
2. **A send belongs to the text it started from.** It clears only what went. What the user wrote meanwhile stays, and a message that did not go comes back.
3. **A Thread's text stays with its card.** The page opens on that card again, or on another card of the same agent. A new card on top does not take the text.
4. **In the Bot's sheet, a text for any Thread moves to the Thread the user picks**, when nothing waits there. It never moves to another Workspace.
5. **It stays in the app's memory.** Android also keeps up to 100,000 characters of text in the system's saved state, as it did for single screens.

## Alternatives

- **Keep every screen alive:** each Project would hold its views, chats and web views.
- **Write it to disk, so it outlives a restart:** the files need a limit, a cleanup and a rule for hosts that are gone. It can follow.

## Consequences

- A restart of the Mac, iPad or iPhone app loses unsent text, as before.
- Focus and a Thread's Chat show the same unsent text for the same Task.
