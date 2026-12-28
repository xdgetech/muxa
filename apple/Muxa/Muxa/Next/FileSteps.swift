import SwiftUI
import WebKit

extension View {
    /// `←` runs `step` with -1 and `→` with 1, without a click first. A text being
    /// written keeps its arrows, and so does a page that uses them (`arrows.js`).
    func arrowSteps(_ step: @escaping (Int) -> Void) -> some View {
        #if os(macOS)
        background(ArrowKeys(step: step))
        #else
        background(ArrowKeys(step: step)).environment(\.arrowStep, step)
        #endif
    }
}

/// The previous and next file, and where the shown one is among them.
struct FileSteps: View {
    let at: Int
    let count: Int
    /// One file of the list, for VoiceOver.
    let noun: String
    let step: (Int) -> Void

    var body: some View {
        HStack(spacing: 4) {
            Button("Previous \(noun)", systemImage: "chevron.left") { step(-1) }
                .disabled(at == 0)
                .accessibilityIdentifier("reader.previous")
            Text("\(at + 1) of \(count)")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(Palette.textSecondary)
                .accessibilityIdentifier("reader.position")
            Button("Next \(noun)", systemImage: "chevron.right") { step(1) }
                .disabled(at + 1 >= count)
                .accessibilityIdentifier("reader.next")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
    }
}

extension WKWebView {
    /// Runs `step` unless the page uses the arrows itself. A page that has not loaded does not.
    func stepUnlessOwned(_ step: @escaping @MainActor () -> Void) {
        evaluateJavaScript("ownsArrows()") { [weak self] owns, _ in
            // The answer may come after the page left the screen.
            guard let self, self.window != nil, owns as? Bool != true else { return }
            step()
        }
    }
}

#if os(macOS)
import AppKit

/// A key monitor, as the Reader's Esc: a page with the keyboard gives no key back.
private struct ArrowKeys: NSViewRepresentable {
    let step: (Int) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.view = view
        context.coordinator.install()
        return view
    }

    func updateNSView(_ view: NSView, context: Context) { context.coordinator.step = step }

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) { coordinator.remove() }

    func makeCoordinator() -> Coordinator { Coordinator(step: step) }

    @MainActor
    final class Coordinator {
        weak var view: NSView?
        var step: (Int) -> Void
        private var monitor: Any?
        /// The time of the last press a page got.
        private var given: TimeInterval?

        init(step: @escaping (Int) -> Void) { self.step = step }

        func install() {
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                MainActor.assumeIsolated { self?.handle(event) ?? false } ? nil : event
            }
        }

        func remove() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        /// True when the key is used up here.
        private func handle(_ event: NSEvent) -> Bool {
            guard let by = Self.direction(event), let window = view?.window, event.window === window,
                  window.attachedSheet == nil else { return false }
            // WebKit sends a key its page did not use to the app again.
            guard event.timestamp != given else { return true }
            let focused = window.firstResponder
            if let text = focused as? NSTextView, text.isEditable { return false }
            if let page = Self.page(around: focused) {
                // The page gets the key too: only it knows what it does with it.
                given = event.timestamp
                page.stepUnlessOwned { [weak self] in self?.step(by) }
                return false
            }
            step(by)
            return true
        }

        private static func direction(_ event: NSEvent) -> Int? {
            guard event.modifierFlags.isDisjoint(with: [.shift, .control, .option, .command]) else { return nil }
            switch event.specialKey {
            case .leftArrow: return -1
            case .rightArrow: return 1
            default: return nil
            }
        }

        private static func page(around responder: NSResponder?) -> WKWebView? {
            var view = responder as? NSView
            while let v = view, !(v is WKWebView) { view = v.superview }
            return view as? WKWebView
        }
    }
}
#else
import UIKit

extension EnvironmentValues {
    /// What a page with the keyboard runs for an arrow it does not use.
    @Entry var arrowStep: ((Int) -> Void)?
}

/// Shortcuts, which UIKit offers after a text being written. A page gets its keys
/// itself, and passes the arrows on (`ReaderPageView`).
private struct ArrowKeys: View {
    let step: (Int) -> Void

    var body: some View {
        HStack {
            Button("") { step(-1) }.keyboardShortcut(.leftArrow, modifiers: [])
            Button("") { step(1) }.keyboardShortcut(.rightArrow, modifiers: [])
        }
        .opacity(0)
        .accessibilityHidden(true)
    }
}
#endif
