import MuxaSession
import SwiftUI

/// The field of a message, which can be a long pasted text: it grows with the text up to
/// `lines` and then scrolls. Return sends, and Shift+Return adds a line.
///
/// The Mac draws it with a `TextEditor`. Its vertical `TextField` measures every line many
/// times on each change, so 400 pasted lines stopped the app for minutes.
struct MessageField: View {
    let prompt: String
    @Binding var text: String
    let lines: ClosedRange<Int>
    let send: () -> Void
    #if os(macOS)
    @State private var height: CGFloat = 16
    @FocusState private var focused: Bool
    /// The text with an open conversion in it, which `text` gets only when it is confirmed.
    @State private var composing: String?
    private var shown: String { composing ?? text }
    #endif

    init(_ prompt: String, text: Binding<String>, lines: ClosedRange<Int>, send: @escaping () -> Void) {
        self.prompt = prompt
        _text = text
        self.lines = lines
        self.send = send
    }

    var body: some View {
        #if os(macOS)
        TextEditor(text: $text)
            .font(.body)
            .scrollContentBackground(.hidden)
            .focused($focused)
            .editorReturnSends(send)
            .fieldKeys(enter: send)
            .onChange(of: focused) { _, now in
                composing = nil
                if now { keepTypedCharacters() }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSTextView.didChangeSelectionNotification)) { note in
                guard focused, let editor = note.object as? NSTextView, editor === focusedTextView else { return }
                composing = editor.hasMarkedText() ? editor.string : nil
            }
            .onChange(of: text) { _, now in if now.isEmpty, focused { dropComposition() } }
            .accessibilityLabel(prompt)
            .frame(height: height)
            // The text view insets its lines by this much; a field does not.
            .padding(.horizontal, -Self.inset)
            .background(alignment: .topLeading) { sizer }
            .overlay(alignment: .topLeading) {
                if shown.isEmpty {
                    Text(prompt).foregroundStyle(.placeholder).lineLimit(1).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
        #else
        TextField(prompt, text: $text, axis: .vertical)
            .lineLimit(lines)
            .textFieldStyle(.plain)
            .returnSends($text, send: send)
        #endif
    }

    #if os(macOS)
    private static let inset: CGFloat = 5

    /// Has the height of the text's first lines: the rest does not change the field's height.
    private var sizer: some View {
        Text(MessageLines.sizing(shown, lines: lines))
            .font(.body)
            .lineLimit(lines.upperBound)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            .hidden()
            .accessibilityHidden(true)
    }
    #endif
}
