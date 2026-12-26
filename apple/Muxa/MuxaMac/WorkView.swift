import SwiftUI

/// The Mac's Work (ADR 0127): a Workspace's Threads on the left, the picked one on the right.
struct WorkView: View {
    @Environment(NextNavigation.self) private var nav

    var body: some View {
        VStack(spacing: 0) {
            HomeHeader(mode: .work)
            HStack(spacing: 0) {
                WorkList(picked: nav.workThread) { nav.workThread = $0 }
                    .column(width: 440, background: Palette.ground)
                Group {
                    if let id = nav.workThread {
                        ThreadPage(id: id).id(id)
                    } else {
                        ContentUnavailableView("Select a Thread", systemImage: "text.bubble")
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Palette.pane)
            }
            LinkBanner()
        }
        .background(Palette.ground)
    }
}
