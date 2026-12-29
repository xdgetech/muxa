import AppKit
import SwiftUI

extension View {
    /// A `List` opens at its end, and keeps the row at its top, or its end, when its width changes. SwiftUI keeps
    /// the scroll offset instead, and the rows above have other heights at another width.
    func keepsListPlace() -> some View { background(ListPlace()) }
}

private struct ListPlace: NSViewRepresentable {
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) { view.find() }

    static func dismantleNSView(_ view: Probe, coordinator: ()) { view.stop() }

    /// Sits behind the list and follows the table the list is made of. Without
    /// one, on a later macOS, the list only loses its place as before.
    final class Probe: NSView {
        private enum Place {
            case end
            /// How much of the row is above the view, as a share: a long message keeps the line at the top.
            case row(Int, above: Double)
        }

        private weak var table: NSTableView?
        private weak var scroll: NSScrollView?
        private var place = Place.end
        private var width: CGFloat = 0
        /// The rows get their new heights over a few passes after the width changed.
        private var settling = false
        /// The scroll below reports itself to `changed`.
        private var restoring = false
        private var settled: Task<Void, Never>?
        private static let settleTime = Duration.milliseconds(400)
        /// Closer to the end than this is at the end.
        private static let endSlack: CGFloat = 24

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // The table comes after the views around it.
            Task { [weak self] in self?.find() }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func find() {
            guard table == nil, window != nil else { return }
            var above = superview
            while let view = above {
                if let found = Self.table(in: view) { return follow(found) }
                above = view.superview
            }
        }

        func stop() {
            settled?.cancel()
            NotificationCenter.default.removeObserver(self)
        }

        private static func table(in view: NSView) -> NSTableView? {
            if let table = view as? NSTableView { return table }
            return view.subviews.lazy.compactMap(table(in:)).first
        }

        private func follow(_ found: NSTableView) {
            guard let around = found.enclosingScrollView else { return }
            table = found
            scroll = around
            width = around.contentView.bounds.width
            let center = NotificationCenter.default
            around.contentView.postsBoundsChangedNotifications = true
            around.contentView.postsFrameChangedNotifications = true
            found.postsFrameChangedNotifications = true
            center.addObserver(self, selector: #selector(changed), name: NSView.boundsDidChangeNotification, object: around.contentView)
            center.addObserver(self, selector: #selector(changed), name: NSView.frameDidChangeNotification, object: around.contentView)
            center.addObserver(self, selector: #selector(changed), name: NSView.frameDidChangeNotification, object: found)
            center.addObserver(self, selector: #selector(userScrolls), name: NSScrollView.willStartLiveScrollNotification, object: around)
            // Chat opens at its end; the first rows' heights are estimates that move it.
            settle()
            restore()
        }

        private func settle() {
            settling = true
            settled?.cancel()
            settled = Task { [weak self] in
                try? await Task.sleep(for: Self.settleTime)
                guard !Task.isCancelled else { return }
                self?.restore()
                self?.settling = false
            }
        }

        @objc private func changed() {
            guard let scroll else { return }
            let now = scroll.contentView.bounds.width
            if abs(now - width) > 0.5 {
                width = now
                settle()
            }
            if settling { restore() } else { remember() }
        }

        @objc private func userScrolls() {
            settled?.cancel()
            settling = false
        }

        private func remember() {
            guard let table, let scroll else { return }
            let seen = scroll.documentVisibleRect
            if seen.maxY >= table.frame.maxY + scroll.contentInsets.bottom - Self.endSlack { return place = .end }
            let row = table.row(at: NSPoint(x: seen.midX, y: seen.minY + scroll.contentInsets.top + 1))
            guard row >= 0 else { return }
            let rect = table.rect(ofRow: row)
            place = .row(row, above: (seen.minY - rect.minY) / max(rect.height, 1))
        }

        private func restore() {
            guard !restoring, let table, let scroll, table.numberOfRows > 0 else { return }
            restoring = true
            defer { restoring = false }
            let clip = scroll.contentView
            var y: CGFloat
            switch place {
            case .end: y = table.frame.maxY + scroll.contentInsets.bottom - clip.bounds.height
            case .row(let row, let above):
                guard row < table.numberOfRows else { return }
                let rect = table.rect(ofRow: row)
                y = rect.minY + above * rect.height
            }
            y = clip.constrainBoundsRect(NSRect(x: clip.bounds.minX, y: y, width: clip.bounds.width, height: clip.bounds.height)).minY
            guard abs(y - clip.bounds.minY) > 0.5 else { return }
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
            scroll.reflectScrolledClipView(clip)
        }
    }
}
