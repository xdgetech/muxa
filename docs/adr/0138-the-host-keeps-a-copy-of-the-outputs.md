# 0138: The host keeps a copy of a Thread's outputs

## Status

Proposed (2026-12-28), built. Replaces "the host copies nothing" of ADR 0128 B3 and where ADR 0132 §4 reads from.

## Context

- The files a review names are often not in git: QA screenshots, design drafts, HTML that explains a change.
- Approve removes the worktree, and these files go with it. The Thread still lists them, but they do not open.
- The user wants to save all outputs of a Thread at once. For a finished Thread, that would miss the images.

## Decision

1. **When a review comes, the host copies the files it names** to `<state dir>/thread-outputs/<thread>/<task>/`, with their relative paths. This happens before the Inbox item, so Approve cannot be faster. Nothing is written to the repo.
2. **Only a file that `thread-output` opens is copied:** a document, an image, or a file that git tracks, inside the working place. The file a symlink leads to must pass the same check. So `notes.md` that leads to an ignored `.env` is refused, for a copy and for `thread-output`.
3. **`thread-output` reads the copy first.** Without one, it reads the working place or the default branch, as before. The wire does not change.
4. **The copies follow the Thread's record.** A new review of a Task replaces all copies of that Task, except one whose files muxa cannot use (ADR 0120 §4), and an agent that starts again keeps them. They go when the host drops the Thread. When `threads.json` cannot be read, nothing is removed.
5. **Two limits:**
   - **One file: 11 MiB for an image, 2 MiB for any other file.** `thread-output` sends no larger file, so a larger copy could not be opened.
   - **One Thread: 128 MiB.** A review names at most 10 files, so the largest review (110 MiB) fits when the other Tasks have little. The limit is for all Tasks of the Thread together. The files are taken in the order of the review, and one that does not fit is skipped.
6. **A file that is not copied is logged with its path and reason, and the review still comes.** The file is read from its source while it is there.
7. **Outputs from before this version are copied when the daemon starts,** if the file is still in the working place or on the default branch. What is gone stays gone.

## Consequences

- An output shows the file as it was at the review. A later edit shows in the Reader, and in the outputs after the next review.
- The state dir grows. The host keeps 200 done Threads, so the worst case is 25 GB plus the open Threads. There is no limit for all Threads together. A usual Thread has a few screenshots.
- For outputs from before this version, the copy is the file as it is at that start, not at the review.
- Alternatives not taken:
  - Commit the files to the repo: they stay forever in the user's history.
  - Keep the worktree until the Thread is done: it holds build output and the branch, and Approve would no longer clean up.
  - Copy at Approve: a worktree also goes in other ways, and an earlier state of the file is lost.
  - Copy every ignored file of the worktree: muxa cannot know which hold secrets.
