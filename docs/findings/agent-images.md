# Images and files from a path in the prompt: verified facts

ADR 0133, 0134 and 0136 rely on these facts. Checked on a Mac on 2026-12-27: Claude Code 2.1.358, Codex 0.180.0.

| Fact | Source |
|---|---|
| Claude Code opens an image named by a relative path on a line `Image: .muxa/uploads/<name>.png` at the end of the prompt, and reads what it shows. | Seen by hand, below |
| Codex does the same, in its read-only sandbox. | Seen by hand, below |
| A plain space in the name does not stop either of them (`shot 2.png`, as the host names a second file). | Seen by hand, below |
| With the Workspace Bot's brief, both agents open the images of the message, write what they show into the goal, and name in `images` only the one the Task needs. | Seen by hand, second run below |
| Both read an image whose `Image:` line is in `.muxa/TASK.md`, not in the prompt. | Seen by hand, second run below |
| Both read a PDF, a CSV and a log of 40,000 lines (1.2 MB) named by `File:` lines, and answer from all three. | Seen by hand, third run below |

The run by hand: a throwaway repo with a PNG in `.muxa/uploads/`, which showed a code word, a number and a color. The prompt was a question, a blank line and the `Image:` line. `claude -p` and `codex exec -s read-only` both answered with the right word, number and color, for both names.

The second run: a folder with the Bot's brief as `.muxa/TASK.md`, a `turn.json` without Threads, and two PNGs, an error message and a picture the message said to ignore. `claude -p` and `codex exec -s workspace-write` both wrote a `start-task` with the error's text in the goal and only the first PNG in `images`. Then a Task's folder with that PNG and the `Image:` line in `TASK.md`: both wrote the right code from the picture.

The third run: a throwaway repo with a one-page PDF of text, a CSV of 300 rows and a log with one ERROR line, each on a `File:` line. The questions were two facts from the PDF, the sum of one country in the CSV and the ticket in the ERROR line. `claude -p --permission-mode acceptEdits` and `codex exec -s workspace-write` both answered all four right. Claude Code's calculator commands needed an approval there, so it added the numbers itself. A scanned PDF, an office file and a zip were not tried.

Not checked: the same message typed into the agents' interactive screens by muxa.
