# Mac text input in SwiftUI fields

`MessageField` (`apple/Muxa/Muxa/Next/MessageField.swift`) relies on these facts. Checked 2026-12-28 on macOS 26.7.1, Apple silicon, debug builds, in the real app with the demo server.

`PasteCheck` measures them: `MUXA_PASTECHECK=<log> MUXA_PASTE_PLACE=<place> MUXA_PASTE_LINES=<n> Muxa.app/Contents/MacOS/Muxa -demo`. It inserts lines of about 45 Japanese characters, types one character and sends. Each time is the longest wait of another thread for the main thread.

## A vertical `TextField` stops the app on a text with many lines

| Field | `TextField`, 98 lines: next character | `TextField`, 400 lines: next character | `MessageField`, 400 lines: paste | next character |
|---|---|---|---|---|
| Message to the Bot, list | 13.1 s | over 100 s | 0.06 s | 0.04 s |
| Message to the Bot, Project page | 31.1 s | over 100 s | 0.05 s | 0.04 s |
| Reply of a Thread | over 100 s | over 100 s | 0.08 s | 0.05 s |
| Talk to a Bot | 3.9 s | 33.6 s | 0.05 s | 0.05 s |
| First message to the Workspace Bot | 6.7 s | over 100 s | 0.04 s | 0.05 s |
| Goal of a new Task | 0.6 s | 4.1 s | 0.06 s | 0.04 s |
| Chat (`TextEditor`, not changed) | 0.02 s | 0.06 s | 0.07 s | 0.05 s |

"Over 100 s" did not end before the check stopped the app. The field does the same work again for each character. A long text without line breaks is fast.

## A `TextEditor` is not a field

| Fact | What `MessageField` does |
|---|---|
| It has no height of its own. | Takes the height of a hidden `Text` with the first lines only. |
| Its binding gets no text while an input method converts. A vertical `TextField` hides its placeholder then. | Reads the text view on `didChangeSelectionNotification`. |
| It turns `"` and `--` into typographic characters. A field does not. | Turns both off when it gets the keyboard. |
| Tab types a tab, and the keypad's Enter a new line. | Moves to the next field, and sends. |

## A long `Text` is slow too

One `Text` of 400 lines is laid out and drawn several times when it appears. After sending such a message, a Thread's History stopped the app for 2.0 s and the Bot's chat for 0.8 s. With the first lines only it is 0.08 s and 0.04 s.

## iOS and Android do not have the freeze

400 lines, in seconds, on a release build (iOS) and a debug build (Android):

| Field | iPad mini 6: paste | next character | iPhone 16: paste | next character |
|---|---|---|---|---|
| Message to the Bot, list | 0.27 | 0.21 | 0.35 | 0.36 |
| Message to the Bot, Project page | 0.19 | 0.18 | 0.11 | 0.12 |
| Reply of a Thread | 0.07 | 0.13 | 0.06 | 0.11 |
| First message to the Workspace Bot | 0.07 | 0.14 | 0.06 | 0.09 |
| Goal of a new Task | 0.13 | 0.18 | 0.13 | 0.16 |
| Chat (`TextEditor`) | 0.04 | 0.09 | 0.02 | 0.05 |

The vertical `TextField` costs more with more lines there too, but never seconds. "Talk to a Bot" was not measured on iOS. On an Android phone emulator the message field and the Goal took at most 0.06 s. An Android tablet was not measured.

A sent message of 400 lines took 0.13 s (iPad) and 0.22 s (iPhone) to appear in a chat, and 0.04 s and 0.05 s folded.
