import MuxaTransport
import SwiftUI

/// Set Up This Mac on the Connect screen, while no daemon runs here
/// (ADR 0111): the app's own daemon, started at every login.
struct ThisMacSetupCard: View {
    @Environment(NextModel.self) private var model
    let host: ThisMacHost

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: "display").font(.system(size: 16))
                Text("Set Up This Mac").font(.system(size: 14, weight: .semibold))
                Spacer(minLength: 0)
                if host.working { ProgressView().controlSize(.small) }
            }
            Text(detail)
                .font(.system(size: 12))
                .foregroundStyle(Palette.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) { actions }
                .disabled(host.working)
            if let error = host.error {
                Text(error)
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.warnText)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("thismac.error")
            }
        }
        .padding(14)
        .raisedCard()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("thismac")
    }

    private var detail: String {
        switch host.state {
        case .notSetUp(fromTerminal: true):
            "muxa was set up on this Mac from Terminal, and it is not running. Set Up replaces it with the app's copy, which starts at every login."
        case .needsApproval:
            "Muxa is off in Login Items. Turn it on in System Settings › General › Login Items, then Check Again."
        case .notAnswering:
            "muxa is set up but does not answer yet."
        default:
            "Run your agents on this Mac. Muxa on your phone can connect to it too. It starts at every login; you can turn it off in System Settings › General › Login Items."
        }
    }

    @ViewBuilder
    private var actions: some View {
        switch host.state {
        case .needsApproval:
            Button("Open Login Items") { host.openLoginItems() }
                .accessibilityIdentifier("thismac.loginitems")
            recheck
        case .notAnswering:
            recheck
            Button("Turn Off") { Task { await host.turnOff() } }
                .accessibilityIdentifier("thismac.off")
        default:
            Button("Set Up This Mac") {
                Task { if await host.setUp() { await model.connectLocal() } }
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("thismac.setup")
        }
    }

    private var recheck: some View {
        Button("Check Again") {
            host.refresh()
            if host.state == .running { Task { await model.connectLocal() } }
        }
        .accessibilityIdentifier("thismac.recheck")
    }
}
