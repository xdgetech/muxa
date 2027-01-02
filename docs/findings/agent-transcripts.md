# Agent transcripts around compaction, subagents and questions: verified facts

Chat (`docs/agents.md`) relies on these facts. Seen on 2026-12-16 in the developer's own transcripts, read on the host only: Claude Code 2.1.330 and Codex CLI 0.166.0 to 0.172.0. The tests pin the shapes with made-up content (`crates/muxa-bridge/tests/data/claude-code/compacted.jsonl`, `tests/data/codex/asking.jsonl`).

| Fact | Source |
|---|---|
| Claude Code's compaction appends `{"type":"system","subtype":"compact_boundary","content":"Conversation compacted","compactMetadata":{"trigger":"auto",…}}`, then a `user` line with `isCompactSummary: true` and `isVisibleInTranscriptOnly: true` whose content is the summary. Attachment lines follow. | Transcripts |
| A compaction while idle adds `{"type":"system","subtype":"informational","content":"Compacted while idle, before the prompt cache expired"}`. So after a break the summary is the last `user` line, after the last reply. Chat showed it as the newest message. | Transcripts |
| In 120 `isVisibleInTranscriptOnly` lines across the developer's transcripts, every one was a compaction summary. | Transcripts |
| `preservedMessages` in `compactMetadata` names lines kept by uuid. They are not written again after the boundary. | Transcripts |
| Codex records a compaction as a top-level `compacted` line and a `response_item` of type `compaction` with encrypted content. Neither holds readable text. | Rollouts (31 files) |
| Codex's subagents write rollouts with the parent's `cwd`: `source: {"subagent": {"other": "guardian"}}` with `thread_source: "guardian_review"` (the approval reviewer, 121 of 400 recent rollouts), `{"subagent": {"thread_spawn": …}}` and `{"subagent": "review"}`. Each has `parent_thread_id`. A main rollout's `source` is a string (`cli`, `vscode`, `exec`). The reviewer's first user message starts "The following is the Codex agent history added since your", and its reply is a JSON risk verdict. | Rollouts |
| Codex asks with a `function_call` named `request_user_input`; its `arguments` hold `questions` with `header`, `id`, `question` and `options` (`label`, `description`). The answer arrives as `function_call_output` with the same `call_id`, `{"answers":{"<id>":{"answers":["<label>"]}}}`. | Rollouts (265 calls) |
| Codex CLI 0.180.0 puts a generated image in the output of the tool call (`custom_tool_call_output`, or `function_call_output` of `wait`) as `input_image` with a data URL. A text beside it says `Generated images are saved to <dir> as <dir>/exec-….png by default`. `<dir>` is `<CODEX_HOME>/generated_images/<id>`, and `<id>` is the id at the end of the rollout's file name. | Rollouts, 2027-01-01 |
| An image Codex opened is also an `input_image`. Its path is only in the call's script, as `tools.view_image({path: "…"})`, and not always as a literal: of 304 such calls, 179 name as many paths as there are images. | Rollouts, 2027-01-01 |
| Codex's replies name images by a path relative to the working folder (43 of 45) or an absolute one inside it (2). | Rollouts, 2027-01-01 |

Not checked: the keys of Codex's question menu, and whether Claude Code's multi-question menu takes the same digits per question. Until a probe checks them, Chat offers no keys for either.
