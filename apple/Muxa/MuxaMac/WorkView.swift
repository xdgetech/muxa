import SwiftUI

/// The Mac's Projects (ADR 0128): the Projects on the left, the picked one or its Thread on the right.
struct WorkView: View {
    var body: some View {
        VStack(spacing: 0) {
            HomeHeader(mode: .work)
            HStack(spacing: 0) {
                WorkList(showsPicked: true)
                    .column(width: 440, background: Palette.ground)
                WorkDetail()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Palette.pane)
            }
            LinkBanner()
        }
        .background(Palette.ground)
    }
}
