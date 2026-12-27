import MuxaV2
import SwiftUI

/// What was said in a Thread, the oldest first. A long one shows how it began and
/// its newest entries; the user opens the rest, and a long entry, on the spot
/// (ADR 0135).
struct ThreadHistory: View {
    let log: [ThreadEntry]
    let thread: WorkThread
    @State private var showsAll = false

    var body: some View {
        let hidden = showsAll ? nil : HistoryFold.hidden(of: log.count)
        // Up to 200 entries.
        LazyVStack(alignment: .leading, spacing: 10) {
            ForEach(Array(log.enumerated()), id: \.offset) { n, entry in
                if let hidden, hidden.contains(n) {
                    if n == hidden.lowerBound { showAll(hidden.count) }
                } else {
                    ThreadLogRow(entry: entry, thread: thread)
                }
            }
        }
    }

    private func showAll(_ count: Int) -> some View {
        Button { showsAll = true } label: {
            HStack(spacing: 10) {
                line
                Text("Show \(count) more").font(.system(size: 13)).foregroundStyle(Palette.accent).fixedSize()
                line
            }
            .frame(maxWidth: .infinity, minHeight: minTouch)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Show \(count) more")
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
                Clipped { MarkdownText(text: text, size: 14, lineBreaks: true) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // A container, so the text's links stay in reach.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("thread.log.\(entry.kind)")
    }
}

/// The top of a long text, with a button for the rest.
private struct Clipped<Content: View>: View {
    @ViewBuilder let content: Content
    @State private var full: CGFloat = 0
    @State private var open = false

    /// About 8 lines at 14 points.
    private static var limit: CGFloat { 160 }
    /// A little more than the limit shows whole: the button would take the room it saves.
    private static var slack: CGFloat { 60 }

    var body: some View {
        let long = full > Self.limit + Self.slack
        VStack(alignment: .leading, spacing: 0) {
            content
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
