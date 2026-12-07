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

    /// The Bot’s start-a-talk field uses Return to send and Shift+Return for a new line on Mac.
    /// The Mac's field editor treats both keys as submit, so Shift+Return
    /// inserts the line itself. iOS takes Return in a vertical field as a new
    /// line and never submits, so one typed new line sends there; a pasted
    /// text keeps its lines. A Return that confirms a conversion never sends.
    func returnSends(_ text: Binding<String>, send: @escaping () -> Void) -> some View {
        #if os(macOS)
        onSubmit(send).onKeyPress(.return, phases: .down) { press in
            guard press.modifiers.contains(.shift) else { return .ignored }
            // The field editor of the field with the keyboard; the key window first.
            let windows = [NSApp.keyWindow].compactMap { $0 } + NSApp.windows
            guard let editor = windows.lazy.compactMap({ $0.firstResponder as? NSTextView }).first else { return .ignored }
            editor.insertText("\n", replacementRange: editor.selectedRange())
            return .handled
        }
        #else
        submitOnReturn(send).onChange(of: text.wrappedValue) { old, new in
            switch ChatReturn.typed(old: old, new: new, imeOwnsReturn: IMEWatch.shared.ownsReturn) {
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
