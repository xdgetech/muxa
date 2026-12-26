import SwiftUI

/// The Mac once connected: the Inbox, Work or Bots, with Focus over them
/// (ADR 0070, 0086 and 0127).
struct ConnectedRoot: View {
    @Environment(NextNavigation.self) private var nav

    var body: some View {
        if nav.focus {
            FocusView(selected: Bindable(nav).terminal)
        } else if nav.tab == .bots || nav.tab == .routines {
            BotsView()
        } else if nav.tab == .tasks {
            WorkView()
        } else {
            HomeView(openTerminal: nav.open)
        }
    }
}
