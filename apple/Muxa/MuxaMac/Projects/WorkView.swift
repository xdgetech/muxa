import SwiftUI

/// The Mac's Projects (ADR 0128): their tree on the left, the picked Project or Thread on the right.
struct WorkView: View {
    var body: some View {
        VStack(spacing: 0) {
            HomeHeader(mode: .work)
            HStack(spacing: 0) {
                ProjectSidebar()
                WorkDetail()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Palette.pane)
            }
            LinkBanner()
        }
        .background(Palette.ground)
        // The other Tasks' rows can close their Task, as in Focus.
        .modifier(CloseTaskConfirm())
    }
}
