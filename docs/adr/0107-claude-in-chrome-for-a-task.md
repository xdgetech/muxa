# 0107: Claude in Chrome for one Task

Status: accepted (2026-11-29).

## Context

- A Task's agent line comes only from the Workspace's `agent.command` or a worker's `args`. One Task cannot get one more flag.
- The user wanted Claude in Chrome for one Task: "またとじたけど、 --chrome つけてきどうしたい". They closed the Task and ran `claude --chrome -r` by hand in a shell, so it left the sidebar.
- `claude --help` lists `--chrome` ("Turn on Claude in Chrome") and `--no-chrome`. Neither takes a value.
- muxa manages the rest of the line: `--continue`, plan mode and the first prompt after `--` (ADR 0060, 0098, 0104). `interactive_args` in `records/workers.rs` already needs a deny list (`--resume`, `--print`, `--`, `-p`, `-r`, `-c`…) and a guess at which flags take a value, for trusted host config.

## Decision

1. **A switch, not a flags field.** `start-task` takes `chrome?: bool`. `true` adds `--chrome` to Claude Code's line. No flag a client sends reaches the line.
2. **The choice is a label.** An agent started with Chrome gets `muxa.chrome` = `on`. Resume, Retry and Restart read it, as they read `muxa.subscription`. No label means off.
3. **Adopting a place.** For an `existing` or `checkout` place, a missing `chrome` takes the value of a paused record of that working place, when there is one, else off. An explicit `true` or `false` wins. A closed Task has no record, so the user sets the switch again.
4. **Restart Task** (`restart-task {terminal, chrome}`) runs a Task's agent again with the choice set and keeps its conversation:
   1. It pauses the Task (ADR 0104): the record is written first.
   2. It writes the new `muxa.chrome` into the record.
   3. It resumes the Task: items, the loop, the login and `--continue` behave as on Resume.

   When the start fails, the Task stays paused and Resume still works. On a paused id it sets the choice and resumes.
5. **Only Claude Code.** `chrome: true` for any other agent is `bad-request`, before any place is made. The apps show the switch only when the Workspace's agent is `claude`, or the Task is a talk with a Bot, which is always Claude Code.
6. **Placement.** `--chrome` follows the Workspace command and muxa's settings flags, before `--continue`, the plan flag and `--`.

## Consequences

- A Task can use Chrome without a new Workspace and without leaving muxa.
- Restart is Pause plus Resume, so it has the same rules: another `claude` in the folder is `conflict`, plan mode is not kept.

## Alternatives not taken

- **A general "extra agent flags" field.** A client could add `--resume`, `--print` or a second prompt. The managed line would depend on a deny list over untrusted input (AGENTS.md invariant 3).
- **A Workspace setting.** The user wants it for one Task.
- **A `.muxa/` file in the working place to keep it across Close.** It would be a second source of truth beside the label.
