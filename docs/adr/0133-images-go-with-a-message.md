# 0133: Images go with a message

## Status

Proposed (2026-12-27). Changes ADR 0081 §3 for Chat: the path goes in the message, not into the agent's input.

## Context

- The user could not paste an image into Chat. The only way was Upload, which types a path into the terminal.
- `upload` copies a file, and `task-message` gives a text to a Task's agent without its terminal on screen (ADR 0132). Together they are enough.
- Claude Code and Codex both open an image from a path in the text (`docs/findings/agent-images.md`).

## Decision

1. **A field that writes to a Task's agent takes images**: the Chat of a Task, a Bot's chats and the field of a Thread. By paste, the Add Image button or a drop; on Android also from the keyboard. On the Mac a drop target lies over the field, because the text view under it would write the file's local path into the text. They show over the field, each with a button to remove it. Nothing leaves the device before the user sends.
2. **Send uploads every image, then sends one message**: the text, a blank line, and one line `Image: .muxa/uploads/<name>` for each. Images can go without a text. The path is part of the message, so Chat's history shows the file name.
3. **When an upload or the message fails, nothing is sent.** The text and the images stay, with the reason. Another try uses what is already on the host. The field is locked while it sends.
4. **With both text and an image on the clipboard, the text pastes.** Office apps put a picture of the text beside it. Two exceptions, where the image is what the user copied: a copied image file (its name is the text), and a text that is only a web address (a browser's Copy Image).
5. **A name has no spaces**, and an image without a name gets `image-<date>T<time>.<ext>`. macOS puts U+202F in a screenshot's name.
6. **`upload` also takes a paused Task**, which the message then starts again.
7. **A field that writes to the Workspace Bot takes no image, and says so.** There is no place for it: the Task that needs the image may not exist yet, and a path in the Bot's place means nothing in the Task's.

## Consequences

- An image that went up before a failed message stays in `.muxa/uploads/` until the Task's folder goes.
- An image can go to the Bot once the host keeps it with the Thread and copies it into each Task's place when the Bot starts or tells one. This is not decided.
- Alternatives not taken:
  - A new request with the text and the images in one frame: ten images would pass the 16 MiB frame, and `upload` already has the rules.
  - Ask which one to paste when the clipboard has both: a question on each paste from a spreadsheet.
