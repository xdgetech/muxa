import AppKit
import SwiftUI

/// Runs `pressed` on Esc in this view's window, whichever view there has the
/// keyboard, and keeps the key from it. A sheet or Go to Task over the window
/// keeps its own Esc.
struct EscapeKey: NSViewRepresentable {
    @Environment(NextNavigation.self) private var nav
    /// False leaves Esc to a text being written: an input method uses it.
    var whileTyping = true
    let pressed: () -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.view = view
        context.coordinator.install()
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        context.coordinator.pressed = pressed
        context.coordinator.whileTyping = whileTyping
        context.coordinator.nav = nav
    }

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        coordinator.remove()
    }

    func makeCoordinator() -> Coordinator { Coordinator(nav: nav, pressed: pressed) }

    @MainActor
    final class Coordinator {
        weak var view: NSView?
        var nav: NextNavigation
        var pressed: () -> Void
        var whileTyping = true
        private var monitor: Any?
        private static let escape: UInt16 = 53

        init(nav: NextNavigation, pressed: @escaping () -> Void) {
            self.nav = nav
            self.pressed = pressed
        }

        func install() {
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                MainActor.assumeIsolated { self?.handle(event) ?? false } ? nil : event
            }
        }

        func remove() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        private func handle(_ event: NSEvent) -> Bool {
            let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
            guard event.keyCode == Self.escape, modifiers.isEmpty, let window = view?.window, event.window === window,
                  window.attachedSheet == nil, !nav.showPalette else { return false }
            if !whileTyping, let text = window.firstResponder as? NSTextView, text.isEditable { return false }
            pressed()
            return true
        }
    }
}
