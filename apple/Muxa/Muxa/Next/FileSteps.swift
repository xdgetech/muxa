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
        #if os(macOS)
        let question = "ownsArrows()"
        #else
        let question = "ownsArrows(true)"
        #endif
        evaluateJavaScript(question) { [weak self] owns, _ in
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
            // The list of Projects beside the file folds with the same keys.
            if let other = focused as? NSView, let view,
               !other.convert(other.bounds, to: nil).intersects(view.convert(view.bounds, to: nil)) { return false }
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

/// Has the keyboard while no text and no page does: without a first responder iOS
/// gives the arrows to nobody. A page passes its own on (`ReaderPageView`).
private struct ArrowKeys: UIViewRepresentable {
    let step: (Int) -> Void

    func makeUIView(context: Context) -> Catcher { Catcher() }

    func updateUIView(_ view: Catcher, context: Context) {
        view.step = step
        // The page of the file before may have left with the keyboard.
        view.takeFreeKeyboard()
    }

    final class Catcher: UIView {
        var step: (Int) -> Void = { _ in }

        override var canBecomeFirstResponder: Bool { true }

        override init(frame: CGRect) {
            super.init(frame: frame)
            // It lies behind the panel and must not take the buttons' touches.
            isUserInteractionEnabled = false
            for name in [UITextView.textDidEndEditingNotification, UITextField.textDidEndEditingNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(editingEnded), name: name, object: nil)
            }
        }

        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            takeFreeKeyboard()
        }

        @objc private func editingEnded() { takeFreeKeyboard() }

        /// A moment later, when the views that leave are gone.
        func takeFreeKeyboard() {
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window, window.firstResponder == nil else { return }
                self.becomeFirstResponder()
            }
        }

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            let arrows = presses.filter { $0.key?.fileStep != nil }
            for press in arrows { if let by = press.key?.fileStep { step(by) } }
            let others = presses.subtracting(arrows)
            if !others.isEmpty { super.pressesBegan(others, with: event) }
        }
    }
}

extension UIKey {
    /// The file an arrow without modifiers goes to: -1 or 1.
    var fileStep: Int? {
        guard modifierFlags.isDisjoint(with: [.shift, .command, .control, .alternate]) else { return nil }
        switch keyCode {
        case .keyboardLeftArrow: return -1
        case .keyboardRightArrow: return 1
        default: return nil
        }
    }
}

extension UIView {
    /// This view or the one under it with the keyboard.
    var firstResponder: UIView? {
        if isFirstResponder { return self }
        return subviews.lazy.compactMap(\.firstResponder).first
    }
}
#endif
