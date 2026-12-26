# 0124: A Workspace Bot takes requests and files them under Threads

## Status

Accepted by the developer (2026-12-26) and built. Builds on ADR 0083 (talks) and 0123 (Threads).

## Context

- To start work today, the user picks a Workspace, a repo, a branch and a title. To add to work, the user must find its Task.
- The user should be able to write one message to the Workspace, as to a person. The message then reaches the right work.
- A talk with a Bot exists already (ADR 0083). It can propose settings and add Inbox items. It cannot start a Task.

## Decision

1. **Each Workspace has one Workspace Bot.** It is built in, and it is a talk that stays: one conversation per Workspace, which starts with the first message. After a pause or a restart it goes on from its memory and the Threads. Bots the user made (ADR 0082) stay as they are.
2. **It acts through a file the host checks**, as a talk does. `.muxa/bot.json` gets `actions`:
   - `start-task`: a title, a goal, a place, and a `thread` id or none for a new Thread.
   - `reply`: a text for a Task, sent as the user's reply from the Inbox is.
   The host removes the file before it runs the actions, so nothing runs twice.
3. **The Bot picks the Thread.** The host gives it the open Threads of the Workspace before each turn: id, title, goal and Tasks. The user can name a Thread when sending, and then the host refuses another one.
4. **A `start-task` that answers the user's message runs at once.** The chat shows the Task it started, with Close. The host refuses an action when:
   - no message from the user came since the Bot's last actions;
   - its place is outside the Workspace, or the branch exists already;
   - the Workspace has 3 Tasks running that the Bot started.
5. **The Bot never approves, closes, removes or marks a Thread done.** It never answers an agent's menu (invariant 7).
6. **The user writes through `workspace-message`, not as terminal input.** This is how the host knows that a message came. Text typed into the Bot's terminal starts nothing.
7. **Messages and actions about a Thread go to its log**, so the log stays the full history.
8. **Not in this step:** planning, splitting work, reviewing results, and waking the Bot when a Task ends. They are the next phase and need their own ADR.

## Consequences

- The first milestone starts from a message, not from the Start Task form.
- A wrong guess of the Thread or place costs one started Task, which the user closes.
- Alternatives not taken:
  - Each `start-task` as a Decide item: safer, but each request needs a second tap, and the user has just asked for it.
  - An MCP tool instead of a file: one more way into the daemon from an agent, and Codex and Claude Code differ in how they load it.
  - Fixed rules or a separate model run that picks the Thread: neither knows the conversation.
