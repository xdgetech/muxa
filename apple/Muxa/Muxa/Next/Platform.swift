import MuxaSession
import SwiftUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// The few places where the iOS and the Mac app differ in SwiftUI API.
extension View {
    /// A small title in the bar on iOS; the Mac has one title style.
    func inlineTitle() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }

    /// A field for a host name, a user or a command: no capitals, no corrections.
    func plainEntry(url: Bool = false) -> some View {
        #if os(iOS)
        keyboardType(url ? .URL : .default).textInputAutocapitalization(.never).autocorrectionDisabled()
        #else
        autocorrectionDisabled()
        #endif
    }

    /// `⌘⇧key` on iOS. The Mac gives the command a menu item with this
    /// shortcut instead, and two of one shortcut would clash.
    func touchShortcut(_ key: KeyEquivalent) -> some View {
        #if os(iOS)
        keyboardShortcut(key, modifiers: [.command, .shift])
        #else
        self
        #endif
    }

    /// A vertical `TextField`: Return sends, and a keyboard's Shift+Return adds a line.
    /// The Mac's field editor treats both keys as submit, so Shift+Return
    /// inserts the line itself. iOS takes Return in a vertical field as a new
    /// line and never submits, so one typed new line sends there; a pasted
    /// text keeps its lines. A Return that confirms a conversion never sends.
    func returnSends(_ text: Binding<String>, send: @escaping () -> Void) -> some View {
        #if os(macOS)
        onSubmit(send).onKeyPress(.return, phases: .down) { press in
            guard press.modifiers.contains(.shift) else { return .ignored }
            guard let editor = focusedTextView else { return .ignored }
            editor.insertText("\n", replacementRange: editor.selectedRange())
            return .handled
        }
        #else
        submitOnReturn(send).onKeyPress(.return, phases: [.down, .repeat]) { press in
            IMEWatch.shared.returnPressed(shift: press.modifiers.contains(.shift))
            return .ignored
        }
        .onChange(of: text.wrappedValue) { old, new in
            let ime = IMEWatch.shared
            switch ChatReturn.typed(old: old, new: new, imeOwnsReturn: ime.ownsReturn, shift: ime.shiftReturn) {
            case .send(let typed):
                // `send` trims and clears; one write fewer leaves UIKit no older text to apply.
                send()
                if text.wrappedValue == new { text.wrappedValue = typed }
            case .confirm(let typed):
                text.wrappedValue = typed
            case nil:
                return
            }
        }
        #endif
    }

    /// `returnSends` for a `TextEditor`, which never submits. The keyboard's
    /// Return sends, and Shift+Return adds a line. iOS reports key presses only
    /// from a hardware keyboard, so the software keyboard's Return adds a line.
    func editorReturnSends(_ send: @escaping () -> Void) -> some View {
        #if os(iOS)
        onAppear(perform: IMEWatch.start).onKeyPress(.return, phases: [.down, .repeat]) { editorReturn($0, send: send) }
        #else
        onKeyPress(.return, phases: [.down, .repeat]) { editorReturn($0, send: send) }
        #endif
    }

    private func editorReturn(_ press: KeyPress, send: () -> Void) -> KeyPress.Result {
        guard press.modifiers.isDisjoint(with: [.shift, .option, .control, .command]), !imeOwnsReturn else { return .ignored }
        // A held key sends once and adds no lines to the emptied field.
        if press.phase == .down { send() }
        return .handled
    }

    /// Whether a Return now only confirms an input method's conversion.
    private var imeOwnsReturn: Bool {
        #if os(iOS)
        IMEWatch.shared.ownsReturn
        #else
        focusedTextView?.hasMarkedText() ?? false
        #endif
    }

    #if os(macOS)
    /// The keys a field has and a text editor uses for itself: the keypad's Enter
    /// sends, Tab and Shift+Tab move to the next and the previous field.
    func fieldKeys(enter send: @escaping () -> Void) -> some View {
        onKeyPress(keys: ["\u{3}", .tab, "\u{19}"], phases: .down) { press in
            guard let editor = focusedTextView, !editor.hasMarkedText() else { return .ignored }
            switch press.key {
            case "\u{3}": send()
            case .tab where !press.modifiers.contains(.shift): editor.window?.selectNextKeyView(nil)
            default: editor.window?.selectPreviousKeyView(nil)
            }
            return .handled
        }
    }

    /// A text editor turns `"` and `--` into typographic ones, which a field does
    /// not and which break a command in a message.
    func keepTypedCharacters() {
        focusedTextView?.isAutomaticQuoteSubstitutionEnabled = false
        focusedTextView?.isAutomaticDashSubstitutionEnabled = false
    }

    /// Ends an open conversion without its text, which would come back into a field just cleared.
    func dropComposition() {
        guard let editor = focusedTextView, editor.hasMarkedText() else { return }
        editor.inputContext?.discardMarkedText()
        editor.setMarkedText("", selectedRange: NSRange(), replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    /// The text view with the keyboard, or a field's editor; the key window first.
    var focusedTextView: NSTextView? {
        let windows = [NSApp.keyWindow].compactMap { $0 } + NSApp.windows
        return windows.lazy.compactMap { $0.firstResponder as? NSTextView }.first
    }
    #endif

    /// `onSubmit`, except for the Return that confirms an input method's
    /// conversion on iOS. The Mac's input method keeps that Return itself.
    func submitOnReturn(_ action: @escaping () -> Void) -> some View {
        #if os(iOS)
        onAppear(perform: IMEWatch.start).onSubmit {
            if !IMEWatch.shared.ownsReturn { action() }
        }
        #else
        onSubmit(action)
        #endif
    }

    func numberEntry() -> some View {
        #if os(iOS)
        keyboardType(.numberPad)
        #else
        self
        #endif
    }
}

extension ToolbarItemPlacement {
    /// The bar's leading edge: the top bar on iOS, the navigation area on the Mac.
    static var leadingBar: Self {
        #if os(iOS)
        .topBarLeading
        #else
        .navigation
        #endif
    }
}

enum Clipboard {
    static func copy(_ text: String) {
        #if canImport(UIKit)
        UIPasteboard.general.string = text
        #else
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }
}

extension Image {
    /// An image from encoded bytes (PNG, JPEG…), or nil.
    init?(data: Data) {
        #if canImport(UIKit)
        guard let image = UIImage(data: data) else { return nil }
        self.init(uiImage: image)
        #else
        guard let image = NSImage(data: data) else { return nil }
        self.init(nsImage: image)
        #endif
    }
}
