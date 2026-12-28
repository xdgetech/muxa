#if os(macOS)
import AppKit
import SwiftUI

extension View {
    /// A sheet's content almost as large as the window under it, also while that window
    /// changes its size.
    func fillsWindow() -> some View { modifier(FillsWindow()) }
}

private struct FillsWindow: ViewModifier {
    /// The window the user just clicked in, until the sheet knows its own: it opens at its size.
    @State private var size = Self.size(in: NSApp.mainWindow)

    /// What stays visible of the window on each side, in points.
    private static let margin: CGFloat = 20

    func body(content: Content) -> some View {
        content
            .frame(width: size?.width, height: size?.height)
            .background(ParentWindow { size = Self.size(in: $0) ?? size })
    }

    private static func size(in window: NSWindow?) -> CGSize? {
        guard let window else { return nil }
        return window.frame.insetBy(dx: margin, dy: margin).size
    }
}

/// Reports the window its sheet is on, at first and after each change of its size.
private struct ParentWindow: NSViewRepresentable {
    let changed: (NSWindow) -> Void

    func makeNSView(context: Context) -> Watcher { Watcher() }
    func updateNSView(_ view: Watcher, context: Context) { view.changed = changed }

    final class Watcher: NSView {
        var changed: (NSWindow) -> Void = { _ in }

        override init(frame: NSRect) {
            super.init(frame: frame)
            NotificationCenter.default.addObserver(self, selector: #selector(resized), name: NSWindow.didResizeNotification, object: nil)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // The sheet gets its parent after its views.
            DispatchQueue.main.async { [weak self] in self?.report() }
        }

        @objc private func resized(_ note: Notification) {
            if let parent = window?.sheetParent, note.object as? NSWindow === parent { report() }
        }

        private func report() {
            if let parent = window?.sheetParent { changed(parent) }
        }
    }
}
#endif
