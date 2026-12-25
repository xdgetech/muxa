Made-up files in the shape Codex CLI 0.160.0 writes. No real conversation.

- `rollout.jsonl`: `~/.codex/sessions/YYYY/MM/DD/rollout-<time>-<id>.jsonl`. The first line, `session_meta`, names the cwd. The tests fill it in.

When Codex changes the format, update this file from a real rollout with the
content replaced, and note the version here.
- `asking.jsonl` (0.172.0): lines appended to a rollout while Codex waits on `request_user_input`. Its answer comes later as a `function_call_output` with the same `call_id`.

A subagent's rollout (Codex's approval reviewer, `source: {"subagent": …}` with `parent_thread_id`) is written in the same folder. The tests make one from `rollout.jsonl`.
