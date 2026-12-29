import SwiftUI

/// Where an open output, or the Reader of a Thread, is.
enum OpenedPlace {
    /// Over the window: iOS, and a Mac window without room for Chat beside it.
    case sheet
    /// In the place of the Thread's page, with Chat beside it. `fills` covers Chat too;
    /// it is nil while there is no Chat.
    case page(fills: Binding<Bool>?)
}

/// Covers Chat with the open file, or shows Chat beside it again.
struct FillButton: View {
    let place: OpenedPlace

    var body: some View {
        if case .page(let fills?) = place {
            let full = fills.wrappedValue
            Button(full ? "Show Chat" : "Hide Chat",
                   systemImage: full ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right") {
                fills.wrappedValue.toggle()
            }
            .labelStyle(.iconOnly)
            .help(full ? "Show Chat" : "Use the room of Chat")
            .accessibilityIdentifier("output.fill")
        }
    }
}

#if os(macOS)
extension View {
    /// A sheet almost fills the window and closes on Esc by itself; on the page Esc needs a monitor.
    @ViewBuilder func opened(in place: OpenedPlace, close: @escaping () -> Void) -> some View {
        switch place {
        case .sheet: background(TakesKeyboard()).fillsWindow()
        case .page: background(TakesKeyboard()).background(EscapeKey(whileTyping: false, pressed: close))
        }
    }
}

/// Takes the keyboard for what just opened. The Mac would give it to the first
/// field of a sheet, or leave it with the page behind, and the arrow keys with it.
private struct TakesKeyboard: NSViewRepresentable {
    func makeNSView(context: Context) -> Holder { Holder() }
    func updateNSView(_ view: Holder, context: Context) {}

    final class Holder: NSView {
        override var acceptsFirstResponder: Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            if window.isSheet { window.initialFirstResponder = self }
            // The clicked tile's own focus change comes first.
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window, !window.isSheet else { return }
                window.makeFirstResponder(self)
            }
        }
    }
}
#endif
