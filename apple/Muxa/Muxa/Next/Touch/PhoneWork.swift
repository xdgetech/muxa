import SwiftUI

/// The phone's Work tab: the list, and the picked Thread over it.
struct PhoneWork: View {
    @Environment(NextNavigation.self) private var nav

    var body: some View {
        NavigationStack(path: Bindable(nav).workPath) {
            VStack(spacing: 0) {
                ScreenTitle(title: "Work") { HostMenu() }
                    .padding(.horizontal, 18)
                    .padding(.top, 8)
                    .padding(.bottom, 6)
                WorkList { nav.workThread = $0 }
            }
            .background(Palette.ground)
            .navigationTitle("Work")
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: String.self) { ThreadPage(id: $0) }
            .safeAreaInset(edge: .bottom) { LinkBanner() }
        }
        .tint(Palette.accent)
    }
}
