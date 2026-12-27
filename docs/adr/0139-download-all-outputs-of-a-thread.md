# 0139: Download All saves a Thread's outputs as one ZIP

## Status

Proposed (2026-12-28), built. Builds on ADR 0132 (outputs) and 0138 (the host's copies).

## Context

- A Thread's outputs are QA screenshots, designs and HTML that explains a change. The user wants to save them all at once.
- An app opens them one by one with `thread-output`. Only the Mac, the iPhone and the iPad could save one.
- `reader-folder` (ADR 0101) sends one zip in one reply of at most 11 MB. A Thread's copies can hold 128 MiB.

## Decision

1. **The app makes the ZIP.** It reads each file with `thread-output` and writes it to a temporary ZIP on the device. No new request is needed, no reply is larger than one file, and an app can show progress and stop between files.
2. **Each Task has a folder, and each file keeps its relative path in it.** So an HTML page still finds its images. The ZIP has the Thread's title, and a folder has the Task's title.
3. **No file replaces another.** The second Task with the same title gets `QA 2`, and `a.png` beside `A.png` gets `a 2.png`: macOS and Windows see these as one name.
4. **A path that could leave the folder is refused:** an absolute one, one with `..`, a backslash or a control character. The app checks this itself, because a host can be wrong.
5. **A file that cannot be read does not stop the others.** The page names each missing file with the reason until the user closes it. When no file can be read, nothing is saved.
6. **The place comes last:** the save panel on the Mac, the share sheet on the iPhone and iPad (Save to Files), the system's save screen on Android. The temporary ZIP is removed after it, and also after Cancel and an error. Leaving the page stops the download.
7. **`thread-output` also sends the bytes that `text` cannot carry.** `text` is UTF-8, so a Shift JIS page came with replaced characters, a binary file came without content, and Apple's JSON parser drops a byte order mark. These files now have `data` too. The field exists already, and an older app ignores it.
8. Links and the changed files are not in the ZIP. A Thread without files has no button.

## Consequences

- The saved files have the same bytes as the host's copies, also after Approve removed the worktree.
- An app with an older host saves a file that is not UTF-8 as the host sent it, with replaced characters. It names a binary file as missing.
- An HTML page shows an image in the ZIP only when the review named that image too.
- The Swift and the Kotlin app each have the code. One set of cases (`output-zip.json`) tests the names in both.
- Alternatives not taken:
  - A ZIP made by the host: it passes the frame limit, so it needs a reply in parts and a way to stop it.
  - A manifest of missing files in the ZIP: the user sees it only after unpacking.
