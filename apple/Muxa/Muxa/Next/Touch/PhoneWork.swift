import SwiftUI

/// The phone's Projects tab: the list, and the picked Project or Thread over it.
struct PhoneWork: View {
    @Environment(NextNavigation.self) private var nav

    var body: some View {
        NavigationStack(path: Bindable(nav).workPath) {
            VStack(spacing: 0) {
                ScreenTitle(title: "Projects") { HostMenu() }
                    .padding(.horizontal, 18)
                    .padding(.top, 8)
                    .padding(.bottom, 6)
                WorkList()
            }
            .background(Palette.ground)
            .navigationTitle("Projects")
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: NextNavigation.WorkStep.self) { step in
                switch step {
                case .project(let p): ProjectPage(place: p)
                case .thread(let id): ThreadPage(id: id)
                }
            }
            .safeAreaInset(edge: .bottom) { LinkBanner() }
        }
        .tint(Palette.accent)
    }
}
