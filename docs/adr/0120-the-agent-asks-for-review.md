# 0120: A Task's agent asks for review with a file

## Status

Accepted by the developer (2026-12-26), built. Decision 4 changed on 2026-12-28: a bad entry no longer costs the summary. Adds to ADR 0066 decision 4. Wire: `files` on an `Item`; `protocol/PROTOCOL-v2.md`, Items the server makes.

## Context

- The Inbox should be enough to follow a Task: the user checks the result there, asks for changes, and approves. Focus is for direct work.
- A Task made a Review item only when its Task Loop passed, or when something sent `task-review`. No text told the agent to send it. A Task without a loop ended its turn, and the user had to open it to see that.
- `done` (OSC 7501) says that a turn ended, not that the work is ready. A question or a partial result also ends a turn.

## Decision

1. **The agent writes `.muxa/review.json` when the work is ready.** `.muxa/TASK.md` of a new Task tells it how: `{"summary", "files"?, "links"?}`. `summary` is Markdown. `files` are up to 10 paths in the working place to look at first. `links` are up to 10 web pages, for example the PR: `{"url", "title"?}`, or the URL alone.
2. **The host reads the file when the agent reports `done` or `idle`**, and also on start, for turns that ended while it was away. It makes the Task's Review item with the summary, the files and the links. Then it removes the file, so one file asks once.
3. **A Task has one open Review item.** A new file while it is open replaces its note, files and links, and the item keeps its place in the user's order. After Request changes or Done, a new file makes a new item.
4. **The summary always reaches the user.** The agent said it is ready, so the user must hear it.
   - An entry of `files` or `links` that muxa cannot use is left out: a path outside the working place, a link that is not `http` or `https`, or one past the first 10. The note says how many, after the summary.
   - A file without a summary muxa can read still makes the item, and the note says why. The host renames the file to `.muxa/review-unread.json`, so it asks once and the agent can fix it. The next such file replaces it. A symlink is not followed.
   - When muxa can use no entry of a list the review named, or cannot read the file, the Task keeps that list of its last review, and the copies of the files (ADR 0138).
5. **A Task Loop decides first.** While a loop is armed, checking or paused, the file waits. When the check passes, the loop's Review item carries the summary.
6. **A talk with a Bot is left out.** It has its own output file (ADR 0083).

## Consequences

- An agent that does not write the file makes no item. The Task still shows as Done in the Task lists.
- A Task that already has a `.muxa/TASK.md` does not get the new text. muxa never rewrites that file, because it holds the agent's notes.
- The apps show `files` in the item (ADR 0122).
- The agent does not hear by itself that its file was refused. `TASK.md` tells it about the renamed file, and the note asks the user to request changes.
- Alternatives not taken:
  - Type the error into the agent's terminal: it would start a turn that the user did not ask for.
  - Leave the refused file in place: each ended turn and each start of the host would ask again.
  - An item for every ended turn: many turns have nothing to review, and the Inbox fills with notices again (ADR 0066, Context).
  - `muxa-cli v2 review` in the agent's instructions: a Mac set up by the app has `muxa-bridge` and `hc`, not `muxa-cli` (ADR 0111). The agent's sandbox may also refuse the socket.
  - Keep the file and remember its hash, as a talk does: a second round with the same summary would make no item.
