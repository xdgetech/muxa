import MuxaSession
import SwiftUI
import UIKit

/// The app on protocol v2 (ADR 0066, 0067): Home and Focus on the hosts' muxa
/// servers (ADR 0109). `-demo` starts the in-app demo server at launch (UI
/// tests); `-demo2` adds a second demo host.
@main
struct MuxaApp: App {
    @State private var model = NextModel(hosts: HostStore(file: HostStore.defaultFile))
    @State private var nav = NextNavigation()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        TerminalSettings.registerFonts()
    }

    var body: some Scene {
        WindowGroup {
            NextRoot()
                .environment(model)
                .environment(nav)
                .modifier(ThemedWindow())
                .task {
                    let args = ProcessInfo.processInfo.arguments
                    if args.contains("-demo2") {
                        await model.startDemo(hosts: 2)
                    } else if args.contains("-demo") {
                        await model.startDemo()
                    } else {
                        await model.connectAll()
                    }
                }
        }
        .onChange(of: scenePhase) { _, phase in
            Task {
                switch phase {
                case .active: await model.resumeIfNeeded()
                // iOS suspends the app soon after; the server keeps the session for a resume.
                case .background: await model.suspend()
                default: break
                }
            }
        }
    }
}
