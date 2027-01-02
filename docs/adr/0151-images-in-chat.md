# 0151: Chat shows the images that a reply names

## Status

Proposed (2027-01-02). Extends ADR 0016 and 0150.

## Context

- An agent writes `![Layout A](./Output/a.png)` in a reply. Chat showed only `Layout A`, so the user opened the file somewhere else.
- An image that Codex generates is in its record as a data URL, with a median of 216 KB and a maximum of 7.2 MB. Chat dropped it. Nothing said that an image was there.
- Codex's record also holds every image it only opened to look at. There are far more of those.
- A path in a reply is text that an agent wrote. It can name any file on the host.

## Decision

1. **A Chat entry holds the path, never the image.** The app asks for one image with `chat-image`, when the image comes on the screen. Old images cost nothing until then.
2. **The host reads two places:** the Task's working folder, and the folder where Codex put the images of this conversation. It resolves links and `..` first, and refuses anything outside. The file must have an image's name and an image's first bytes, and at most 11 MiB.
3. **Nothing is fetched from the web.** An image with a web address stays its text. So does a data URL.
4. **The box of an image always has one height**, 240 points. It does not change when the image loads or cannot load, so the text that the user reads stays where it is.
5. **An image that cannot show has its text and the reason in its box.** A tap tries again.
6. **A generated image shows in its tool row. One that the agent only opened is folded** behind a line that counts them.
7. **One image loads at a time.** The terminal uses the same connection.
8. **`chat-open` says whether the host knows `chat-image`.** An app with an older host shows why in the box. An older app ignores the new fields.

## Alternatives

- **Send the images with the entries:** opening a long Chat would send many megabytes, and a frame has a limit.
- **Use the Reader's list:** it has no generated images, and a long list is cut.
- **A box with the image's own height:** the host would have to read every image before it sends the text.

## Consequences

- A small image has empty space around it.
- Some images that Codex opened have no path in the record. The row counts them and says that muxa does not know the file.
- A file that changed after the reply shows as it is now. The app keeps an image it has loaded until it needs the memory.
- An image inside a link stays the link's text.
