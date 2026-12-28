import MuxaSession
import MuxaV2
import SwiftUI

/// What was said in a Thread, the oldest first. A long one shows how it began and
/// its newest entries; the user opens the rest, and a long entry, on the spot
/// (ADR 0135).
struct ThreadHistory: View {
    let log: [ThreadEntry]
    let thread: WorkThread
    /// The oldest entry the user opened, after the first one.
    @State private var opened: Int?

    var body: some View {
        let folds = HistoryFold.hidden(of: log.count) ?? 0..<0
        let hidden = folds.lowerBound..<min(opened ?? folds.upperBound, folds.upperBound)
        // Never lazy: a lazy stack makes a row again when it comes back, at its
        // full height until it folds. The page then changes while it scrolls, and
        // SwiftUI can update it without end (ADR 0135).
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(log.enumerated()), id: \.offset) { n, entry in
                if !hidden.contains(n) {
                    ThreadLogRow(entry: entry, thread: thread)
                } else if n == hidden.lowerBound {
                    showMore(hidden)
                }
            }
        }
    }

    private func showMore(_ hidden: Range<Int>) -> some View {
        let next = HistoryFold.next(of: hidden)
        let title = next.count == hidden.count ? "Show \(next.count) more" : "Show \(next.count) of \(hidden.count) more"
        return Button { opened = next.lowerBound } label: {
            HStack(spacing: 10) {
                line
                Text(title).font(.system(size: 13)).foregroundStyle(Palette.accent).fixedSize()
                line
            }
            .frame(maxWidth: .infinity, minHeight: minTouch)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityIdentifier("thread.log.showall")
    }

    private var line: some View { Rectangle().fill(Palette.border).frame(height: 1) }
}

private struct ThreadLogRow: View {
    let entry: ThreadEntry
    let thread: WorkThread

    var body: some View {
        let title = thread.tasks.count > 1 ? thread.tasks.first { $0.terminal == entry.terminal }?.title : nil
        let when = Date(timeIntervalSince1970: TimeInterval(entry.at)).formatted(.relative(presentation: .named))
        VStack(alignment: .leading, spacing: 2) {
            Text([entry.heading, title, when].compactMap { $0 }.joined(separator: " · "))
                .font(.system(size: 12))
                .foregroundStyle(Palette.textTertiary)
            if let text = entry.text, !text.isEmpty {
                let head = MessageLines.fold(text, over: 30, to: 30)
                Clipped(cut: head != nil) { open in
                    MarkdownText(text: open ? text : head ?? text, size: 14, lineBreaks: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // A container, so the text's links stay in reach.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("thread.log.\(entry.kind)")
    }
}

/// The top of a long text, with a button for the rest. A very long text is laid out
/// only up to `cut` until the user opens it: all of it stops the app for seconds.
private struct Clipped<Content: View>: View {
    /// Closed, the content is not the whole text.
    let cut: Bool
    @ViewBuilder let content: (_ open: Bool) -> Content
    @State private var full: CGFloat = 0
    @State private var open = false

    /// About 8 lines at 14 points.
    private static var limit: CGFloat { 160 }
    /// A little more than the limit shows whole: the button would take the room it saves.
    private static var slack: CGFloat { 60 }

    var body: some View {
        let long = cut || full > Self.limit + Self.slack
        VStack(alignment: .leading, spacing: 0) {
            content(open)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { full = $0 }
                .frame(maxHeight: long && !open ? Self.limit : nil, alignment: .top)
                .clipped()
                .mask {
                    VStack(spacing: 0) {
                        Rectangle()
                        // Says that the text goes on.
                        if long, !open { LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 32) }
                    }
                }
                // The part out of sight takes no clicks.
                .contentShape(Rectangle())
            if long {
                Button(open ? "Show Less" : "Show More") { open.toggle() }
                    .buttonStyle(.plain)
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.accent)
                    .frame(minHeight: minTouch)
                    .contentShape(Rectangle())
                    .accessibilityIdentifier("thread.log.more")
            }
        }
    }
}
