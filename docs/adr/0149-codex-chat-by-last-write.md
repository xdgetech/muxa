# 0149: Codex's Chat is found by its last write, and an empty Chat says why

## Status

Proposed (2026-12-30). Extends ADR 0016.

## Context

- Codex files a rollout by the day its conversation started, and appends to that file for weeks. muxa searched only the newest 7 day directories and 64 rollouts, so a Task older than about a week had an empty Chat.
- An empty Chat said nothing. The user could not tell a new conversation from a record muxa did not find.
- The last 1 MiB of a transcript can hold only tool output. One of the developer's 375 Claude Code transcripts over 1 MiB had its last message almost 5 MiB before the end.

## Decision

1. **The search covers every day directory** and orders rollouts by last write. The start of the `codex` process and the `cwd` in the first line still pick the conversation.
2. **Each first line is read once.** Codex never changes it, so the daemon remembers its `cwd`, or that it is a subagent's. A search of 5,001 rollouts took 85 ms the first time and about 15 ms after that (release build, 2026-12-30). It runs about every 6 s per open Chat.
3. **Codex's limits and the tokens of a day use the same search.** Both had assumed a recent start.
4. **Opening a transcript goes further back**, to 4 MiB and then 16 MiB, until it holds a message.
5. **The host sends a `notice` in an empty Chat.** It says that there are no messages yet, or that muxa found no record and the terminal shows the conversation. Every app already shows notices, so no app update is needed.

## Alternatives

- **Raise the limits:** the same fault comes back later.
- **Read Codex's own database:** one more private format to follow.
- **A new field on the wire:** clearer for a client, but every app must be updated before the user sees it.

## Consequences

- With no record, the host cannot tell a conversation that has not started from one it did not find. The notice says both.
- The cost grows with the number of rollouts, by one `stat` each.
