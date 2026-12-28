# 0144: The arrow keys move between files

## Status

Proposed (2026-12-28). Extends ADR 0065 and ADR 0132.

## Context

- An open output of a Thread had Previous and Next buttons and no keys. In the Reader only images stepped with `←` and `→`.
- HTML and Markdown show in a web view. After a click the web view has the keyboard, and the app no longer sees its keys.
- The reply field is under an output. There the arrows move the cursor.
- An HTML document may use the arrows itself: an input, a video or slides. It runs in a sandbox and cannot reach the app (ADR 0065).

## Decision

1. **`←` shows the previous file and `→` the next**, for every kind of file, on the Mac, iPad and Android. It works without a click. At the first and the last file nothing happens. The Reader steps in the order of its list, for documents, changes and images.
2. **A text being written keeps its arrows**, also while an input method converts. On the Mac a new output no longer gives the keyboard to the reply field.
3. **The app asks the page at each press.** The page gets the key too. The app calls `ownsArrows()` and moves only when the answer is not true. The page never sends the app a message, so a document cannot change the shown file by itself.
4. **A document owns the arrows when it has the focus and one of these is true:** the focus is in an input, a select, a video or a nested frame; or the focused element, one around it, the document or the window listens for keys. `html.js` puts a small script before the document's own to see this.
5. **When in doubt the document wins.** A page that listens only for Esc keeps the arrows after a click in it. The app cannot see which keys a listener uses, and a slide and a file that move together are worse. The buttons always work. Without a click the arrows are the app's.
6. **On iOS only an input owns the arrows.** WebKit there gives a page no key events until an input has the focus, also when the document has it (checked on an iPad). A slide that claimed the arrows would only make them do nothing.

## Alternatives

- **Step unless the page calls `preventDefault`.** Many slides do not call it, so both would move.
- **A message from the page to the app.** It would give the sandboxed document a way to change what Approve is about.

## Consequences

- In a clicked diff `←` and `→` no longer scroll long lines sideways. The trackpad and touch still do.
- On iOS a tap on a page now gives it the keyboard, so the on-screen keyboard of the reply field closes. The draft stays.
