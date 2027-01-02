import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Follows the end of a `List` until the user scrolls away from it, and again once
/// they come back. It reads the scroll view under the list: SwiftUI's own events
/// cannot tell a user who scrolls up from a reply that grows.
@MainActor @Observable
final class ListEnd {
    /// The last row of the list, an empty one.
    static let id = "end"

    /// The user reads further up.
    private(set) var away = false
    @ObservationIgnored private var follows = true
    @ObservationIgnored private var atEnd = false
    @ObservationIgnored private var last = Extent()
    @ObservationIgnored private var reaching: Task<Void, Never>?
    @ObservationIgnored private var leaving: Task<Void, Never>?

    struct Extent: Equatable {
        var top: CGFloat = 0
        var view: CGFloat = 0
        var content: CGFloat = 0
    }

    /// Closer to the end than this is at the end.
    private static let slack: CGFloat = 24

    /// Something new came.
    func grew(_ proxy: ScrollViewProxy) {
        if follows { reach(proxy) }
    }

    /// The user wrote something: the next change goes to the end.
    func follow() { set(follows: true) }

    func jump(_ proxy: ScrollViewProxy) {
        follow()
        reach(proxy)
    }

    /// One scroll may stop short: the list knows the height of a row only once it shows.
    private func reach(_ proxy: ScrollViewProxy) {
        reaching?.cancel()
        reaching = Task { [weak self] in
            var held = 0
            for _ in 0..<40 where held < 2 {
                proxy.scrollTo(Self.id, anchor: .bottom)
                try? await Task.sleep(for: .milliseconds(40))
                guard !Task.isCancelled, let self else { return }
                held = atEnd ? held + 1 : 0
            }
            guard let self else { return }
            reaching = nil
            if !atEnd { leaveSoon() }
        }
    }

    /// `byHand`: the user may have moved the list now.
    fileprivate func saw(_ now: Extent, byHand: Bool) {
        let before = last
        last = now
        atEnd = now.content - now.top - now.view <= Self.slack
        if atEnd {
            leaving?.cancel()
            leaving = nil
            return set(follows: true)
        }
        // Rows that grow or a list that gets shorter move the end, not the top.
        if byHand, now.top < before.top - 0.5, now.content == before.content, now.view == before.view {
            reaching?.cancel()
            reaching = nil
            set(follows: false)
        } else if follows {
            leaveSoon()
        }
    }

    /// A key or VoiceOver scrolled: nothing says so but the end, which stays away.
    private func leaveSoon() {
        guard leaving == nil, reaching == nil else { return }
        leaving = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self else { return }
            leaving = nil
            if !atEnd, reaching == nil { set(follows: false) }
        }
    }

    private func set(follows now: Bool) {
        follows = now
        // The list reports while SwiftUI lays it out, when a view's state must not change.
        Task { if away == follows { away = !follows } }
    }
}

extension View {
    /// On a `List`: tells `end` where it is.
    func reports(to end: ListEnd) -> some View { background(ListEndProbe(end: end)) }
}

#if os(iOS)
private struct ListEndProbe: UIViewRepresentable {
    let end: ListEnd

    func makeUIView(context: Context) -> Probe { Probe(end) }
    func updateUIView(_ view: Probe, context: Context) { view.find() }

    /// Sits behind the list and follows the collection view the list is made of.
    final class Probe: UIView {
        private let end: ListEnd
        private weak var list: UICollectionView?
        private var watched: [NSKeyValueObservation] = []

        init(_ end: ListEnd) {
            self.end = end
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not from a nib") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            // The list comes after the views around it.
            Task { [weak self] in self?.find() }
        }

        func find() {
            guard list == nil, window != nil else { return }
            var above = superview
            while let view = above {
                if let found = Self.list(in: view) { return follow(found) }
                above = view.superview
            }
        }

        private static func list(in view: UIView) -> UICollectionView? {
            if let list = view as? UICollectionView { return list }
            return view.subviews.lazy.compactMap(list(in:)).first
        }

        private func follow(_ found: UICollectionView) {
            list = found
            watched = [
                found.observe(\.contentOffset) { [weak self] _, _ in MainActor.assumeIsolated { self?.report() } },
                found.observe(\.contentSize) { [weak self] _, _ in MainActor.assumeIsolated { self?.report() } },
                found.observe(\.bounds) { [weak self] _, _ in MainActor.assumeIsolated { self?.report() } },
            ]
            report()
        }

        private func report() {
            guard let list else { return }
            let inset = list.adjustedContentInset
            end.saw(ListEnd.Extent(top: list.contentOffset.y, view: list.bounds.height - inset.bottom, content: list.contentSize.height),
                    byHand: list.isTracking || list.isDecelerating)
        }
    }
}
#else
private struct ListEndProbe: NSViewRepresentable {
    let end: ListEnd

    func makeNSView(context: Context) -> Probe { Probe(end) }
    func updateNSView(_ view: Probe, context: Context) { view.find() }

    static func dismantleNSView(_ view: Probe, coordinator: ()) { NotificationCenter.default.removeObserver(view) }

    /// Sits behind the list and follows the table the list is made of.
    final class Probe: NSView {
        private let end: ListEnd
        private weak var table: NSTableView?

        init(_ end: ListEnd) {
            self.end = end
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not from a nib") }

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

        private static func table(in view: NSView) -> NSTableView? {
            if let table = view as? NSTableView { return table }
            return view.subviews.lazy.compactMap(table(in:)).first
        }

        private func follow(_ found: NSTableView) {
            guard let clip = found.enclosingScrollView?.contentView else { return }
            table = found
            clip.postsBoundsChangedNotifications = true
            clip.postsFrameChangedNotifications = true
            found.postsFrameChangedNotifications = true
            for (name, view) in [(NSView.boundsDidChangeNotification, clip), (NSView.frameDidChangeNotification, clip), (NSView.frameDidChangeNotification, found)] {
                NotificationCenter.default.addObserver(self, selector: #selector(report), name: name, object: view)
            }
            report()
        }

        @objc private func report() {
            guard let table, let scroll = table.enclosingScrollView else { return }
            let seen = scroll.documentVisibleRect
            end.saw(ListEnd.Extent(top: seen.minY, view: seen.height, content: table.frame.maxY + scroll.contentInsets.bottom), byHand: true)
        }
    }
}
#endif
