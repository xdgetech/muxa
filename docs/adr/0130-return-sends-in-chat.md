# 0130: Return sends in Chat

## Status

Built. The developer asked for Return to send (2026-12-27). What the on-screen keyboard does is a default the developer has not confirmed.

## Context

- In a Task's or Bot's Chat only the Send button sent. Return added a line, on every app, since commit `07f34eb6` (2026-12-07). Neither the commit nor an ADR gives a reason.
- The fields that start a talk or write to the Workspace Bot already send on Return on the Apple apps (`returnSends`).
- An on-screen keyboard has no Shift+Return.

## Decision

1. **A keyboard's Return sends, and Shift+Return adds a line.** This holds on the Mac, and with a hardware keyboard on iPad, iPhone and Android.
2. **The on-screen keyboard's Return adds a line in Chat.** The Send button sends.
3. **A Return that confirms an input method's conversion never sends.** Pasted lines stay in the draft, and an empty draft sends nothing.
4. **Android's `MessageField` does this for every field that uses it**: Chat, the Workspace Bot, and the message fields of Projects and Threads.

## Consequences

- The Apple Chat field is a `TextEditor`, which never calls `onSubmit`, so `returnSends` cannot serve it. `editorReturnSends` beside it reads the key press.
- On iOS, `returnSends` fields still send on the on-screen Return, and on Shift+Return.
