# 0134: The Workspace Bot takes images and hands them on

## Status

Proposed (2026-12-27). Replaces ADR 0133 §7. Adds to ADR 0124 (actions), 0125 (plans) and 0128 (messages without a place).

## Context

- The user starts most work with a message to the Workspace Bot. A screenshot often says what is wrong, but only a Task's Chat took one.
- `upload` needs a Task with a place. The Bot may not run yet, and the Workspace of a message may not be known.
- The Bot does not do the work. A Task's agent cannot see the Bot's files, so an image that stops at the Bot helps little.

## Decision

1. **The host keeps the image until the message goes.** `message-image` gives it a unique name (`login-3f9a2c1b.png`), and `workspace-message`, `message-file` and the answer to a plan's item (`inbox-request-changes`) name it. This works the same for a Bot that runs, one that does not, and a Workspace that is not known.
2. **The Bot gets the text and the images as one message**, in the form of ADR 0133: the files in its `.muxa/uploads/` and a line `Image: <path>` for each.
3. **The Bot picks what each Task gets.** `start-task`, `reply` and a step of `plan` take `images`. The host copies those files to the Task's `.muxa/uploads/` and adds the lines to its goal or text.
4. **Only a file directly in the Bot's `.muxa/uploads/` can go.** The host refuses another path, a symlink and a missing file before it starts anything.
5. **A message without a place keeps its images** until the user or the host found the place. Dropping it removes them. The run that finds the place does not see them. Images without a text go to the user's choice at once when there are several Workspaces.
6. **An older host is named, not worked around.** `workspace-bots` says `images: true`. Without it, the fields add no image and say what to do.
7. The fields use the parts of ADR 0133: paste, button and drop, the limits, HEIC to JPEG, and nothing sent when an upload fails.

## Consequences

- An image exists in the Bot's place and in each Task's place that got it. Each copy goes with its folder.
- An image that no message used stays on the host for 7 days at most after the next image.
- A plan step copies its images when it starts. When the Bot's folder is gone by then, the step fails and says so.
- The Bot can leave out an image that a Task needed. The Task's Chat still takes one.
- Alternatives not taken:
  - Copy every image to every Task: a message can be about several Tasks, and a wrong picture misleads an agent.
  - Give the Task a path in the Bot's place: an agent's sandbox may not read outside its own place.
  - Start the Bot first and use `upload`: it does not help while the Workspace is not known, and a failed upload leaves an agent that waits for nothing.
