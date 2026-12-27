# Images from a path in the prompt: verified facts

ADR 0133 relies on these facts. Checked on a Mac on 2026-12-27: Claude Code 2.1.358, Codex 0.180.0.

| Fact | Source |
|---|---|
| Claude Code opens an image named by a relative path on a line `Image: .muxa/uploads/<name>.png` at the end of the prompt, and reads what it shows. | Seen by hand, below |
| Codex does the same, in its read-only sandbox. | Seen by hand, below |
| A plain space in the name does not stop either of them (`shot 2.png`, as the host names a second file). | Seen by hand, below |

The run by hand: a throwaway repo with a PNG in `.muxa/uploads/`, which showed a code word, a number and a color. The prompt was a question, a blank line and the `Image:` line. `claude -p` and `codex exec -s read-only` both answered with the right word, number and color, for both names.

Not checked: the same message typed into the agents' interactive screens by muxa.
