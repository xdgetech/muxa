import SwiftUI

/// A Thread's page with its Chat on the right. The user drags the edge between
/// them; the share of the width is kept for every Thread and the next start.
///
/// Only a line follows the drag. The columns change once, when it ends: a long
/// conversation takes up to a second to lay out at a new width.
struct ChatSplit<Page: View, Chat: View>: View {
    let page: Page
    /// Nil leaves the whole width to the page.
    let chat: Chat?
    /// Chat's part of the width. A window too small for it keeps the number for later.
    @AppStorage("thread.chat.width") private var share = ChatWidth.defaultShare
    /// Chat's width where the line is, while the user drags.
    @State private var dragged: CGFloat?

    var body: some View {
        GeometryReader { geo in
            let total = geo.size.width
            let width = ChatWidth.width(share: share, of: total)
            // The page keeps its place in the tree, and with it its scroll position, when Chat opens.
            HStack(spacing: 0) {
                page.frame(width: chat == nil ? total : total - width)
                if let chat {
                    chat.frame(width: width)
                        .overlay(alignment: .leading) { Rectangle().fill(Palette.border).frame(width: 1) }
                }
            }
            .overlay(alignment: .topLeading) {
                if chat != nil {
                    edge(width: width, total: total)
                        .offset(x: total - (dragged ?? width) - WidthHandle.width / 2)
                }
            }
        }
    }

    private func edge(width: CGFloat, total: CGFloat) -> some View {
        WidthHandle { moved in
            dragged = ChatWidth.fit(width - moved, in: total)
        } ended: {
            if let dragged { share = dragged / total }
            dragged = nil
        } doubleClicked: {
            share = ChatWidth.defaultShare
        }
        .overlay {
            if dragged != nil { Rectangle().fill(Palette.accent).frame(width: 2).allowsHitTesting(false) }
        }
        .accessibilityElement()
        .accessibilityLabel("Chat width")
        .accessibilityValue("\(Int((width / max(total, 1) * 100).rounded()))%")
        .accessibilityAdjustableAction { direction in
            let step = total * (direction == .increment ? 0.05 : -0.05)
            share = ChatWidth.fit(width + step, in: total) / total
        }
        .accessibilityIdentifier("thread.chat.edge")
    }
}

/// How wide Chat is beside a Thread, in points.
enum ChatWidth {
    static let defaultShare = 0.5
    static let minChat: CGFloat = 360
    static let minPage: CGFloat = 400
    /// Below it Chat is a sheet.
    static let minTotal = minChat + minPage

    static func width(share: Double, of total: CGFloat) -> CGFloat { fit((total * share).rounded(), in: total) }

    /// The nearest width that leaves both sides wide enough to read.
    static func fit(_ width: CGFloat, in total: CGFloat) -> CGFloat { max(min(width, total - minPage), minChat) }
}
