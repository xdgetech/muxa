import MuxaTransport
import SwiftUI

/// muxa is not on the host the user is setting up (ADR 0109).
struct InstallNeeded: Identifiable, Equatable {
    /// The host's id.
    let id: UUID
    let host: String
    var running = false
    /// Why the last "Install for me" or check stopped.
    var stopped: String?
}

/// "Install muxa on <host>": the install line, Install for me, Copy and Check again.
struct InstallSheet: View {
    @Environment(NextModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let sheet: InstallNeeded

    /// The model's copy, which changes while the install runs.
    private var state: InstallNeeded { model.installNeeded ?? sheet }
    private var busy: Bool { state.running || model.addingKey }

    var body: some View {
        NavigationStack {
            PaletteForm {
                Section {
                    Text(FirstLogin.installLine)
                        .font(.body.monospaced())
                        .textSelection(.enabled)
                        .accessibilityIdentifier("install.line")
                    Button("Copy") { Clipboard.copy(FirstLogin.installLine) }
                        .accessibilityIdentifier("install.copy")
                } header: {
                    Text("Run in a terminal on \(state.host)")
                } footer: {
                    Text("It installs muxa and its terminal engine, starts muxa at every login and checks the host.")
                        .fixedSize(horizontal: false, vertical: true)
                }
                Section {
                    Button {
                        Task { await model.installForMe() }
                    } label: {
                        if state.running {
                            Label("Installing… This can take a minute.", systemImage: "hourglass")
                        } else {
                            Text("Install for Me")
                        }
                    }
                    .disabled(busy)
                    .accessibilityIdentifier("install.run")
                    Button("Check Again") { Task { await model.checkInstallAgain() } }
                        .disabled(busy)
                        .accessibilityIdentifier("install.check")
                } footer: {
                    if let stopped = state.stopped {
                        Text(stopped)
                            .foregroundStyle(Theme.failure)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("install.stopped")
                    } else {
                        Text("Install for Me logs in with the password you entered and runs the line above.")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .navigationTitle("Install muxa on \(state.host)")
            #if os(macOS)
            .frame(minWidth: 520, minHeight: 320)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        model.closeInstall()
                        dismiss()
                    }
                }
            }
        }
    }
}
