# iOS text input in SwiftUI fields

The Bot's start-a-talk field and single-line submit fields (`returnSends`, `submitOnReturn` in `apple/Muxa/Muxa/Next/Platform.swift`, `IMEWatch.swift`) and the terminal's `KeyInputView` rely on these facts. Checked 2026-11-28 on the iOS 27.2 simulator (iPad mini). Rows marked *probe* came from a throwaway test that drove the field's `UITextInput` with `setMarkedText`, `unmarkText` and `insertText`. Rows marked *keyboard* came from a UI test that tapped the Japanese Romaji software keyboard (launch arguments `-AppleKeyboards "(ja_JP-Romaji@sw=QWERTY-Japanese;hw=Automatic)"`).

Task Chat uses a native multiline editor (`TextEditor`) and a Send button. A hardware keyboard's Return also sends (`editorReturnSends`, ADR 0130). Not checked on a device yet: that Return with a Japanese conversion open.

| Fact | Source |
|---|---|
| A vertical `TextField` (`axis: .vertical`) is a UITextView subclass (`VerticalTextView`). Its binding carries the marked text: each composing step reaches `onChange` while `markedTextRange` is set. | *probe*, *keyboard* |
| `UITextView.textDidChangeNotification` is posted for every composing step and for `unmarkText`, also when the confirm does not change the text. It comes before SwiftUI's `onChange` of the same edit. A confirm without a text change gives no `onChange`. | *probe* |
| On the software keyboard, the Return that confirms a conversion commits the text with no new line and no submit. The next Return types a new line. | *keyboard* |
| In the terminal (`KeyInputView`), the software keyboard's confirm calls `setMarkedText` and then `unmarkText`. The next Return comes as `insertText("\n")`. | *keyboard* |
| With a hardware keyboard, UIKit hands Return to the input method, not to `pressesBegan`, while the input method thinks text is marked. | UI test, `typeKey` |
| SwiftUI's `TextEditor` and vertical `TextField` offer no Paste, in the menu or for `⌘V`, while the clipboard has an image and no text, even with a `pasteConfiguration` that accepts images. The app delegate is not asked either: SwiftUI puts its own in the responder chain. A run-time subclass of the text view that answers `canPerformAction` and `paste` makes both work (`PastingSubclass` in `ImagePaste.swift`). Checked 2026-12-27 on iOS 27.2, iPad mini and iPhone. | UI test (`NextTests+ChatImages`) |
| Not reproduced here: on the user's iPad the terminal kept the first Return after a confirm, until a tap on the pane. `KeyInputView` drops the committed text from its document, and the input method was not told. The fix tells it through `inputDelegate` after each commit. |  |
| Not reproduced here: the user's iPad sent the message on the confirm Return. A hardware keyboard's Return could not be driven through the IME in the simulator (`typeKey` Return left the composition open). | *keyboard* |
