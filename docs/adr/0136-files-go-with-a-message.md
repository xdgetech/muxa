# 0136: Files of any type go with a message

## Status

Accepted by the developer (2026-12-27). Extends ADR 0133 and 0134, which were for images only. Changes ADR 0081 §3: a file dropped on Chat goes to Chat's field.

## Context

- The user also wants to give an agent a PDF, a log or a CSV. Only Upload took them. It types a path into the terminal, and the Workspace Bot has no Upload.
- The host already keeps any type of file, at most 10 MB. Only the apps and the line `Image:` were for images.

## Decision

1. **Every field that takes an image takes a file**: by paste of a copied file, the Attach button (photos or files) or a drop. An image shows its thumbnail. Another file shows its name and size.
2. **The line in the message says what it is**: `Image: <path>` for PNG, JPEG, GIF and WebP, `File: <path>` for the rest. The extension decides, by one list in the host and both clients.
3. **A file goes as it is, with its extension.** Only an image is changed, to a type and size that agents read. A PDF is not made an image.
4. **What cannot go is said when it is added**: a file over 10 MB, a folder, or one that cannot be read.
5. **The wire still says `images`** (`message-image`, `images`). A new name would break the hosts and apps of ADR 0134 for no gain.
6. **`workspace-bots` says `files: true`.** A host with `images` only would call a PDF an image to the Bot, so the apps give it only images and say why. A Task takes any file on every host, because the app writes its message.

## Consequences

- An agent reads a file with its own tools. Codex or Claude Code may need a program or an approval for some types.
- The Bot copies the files it picks to a Task as before (ADR 0134).
- Alternatives not taken:
  - Put a text file's content into the message: a log of 1 MB would fill the agent's context.
  - Zip a folder in the app: the user may not know how much goes with it.
