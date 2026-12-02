import MuxaV2
import SwiftUI

/// Bots, the Mac's third place beside Home and Focus (ADR 0086): every host's
/// Bots by Workspace and the Routines without a Bot on the left, the picked
/// one on the right. It replaces the Routines page.
struct BotsView: View {
    @Environment(NextModel.self) private var model
    @Environment(NextNavigation.self) private var nav
    @Environment(MacChrome.self) private var chrome

    var body: some View {
        let entries = model.botEntries()
        VStack(spacing: 0) {
            MacHeaderBar {
                HeaderBrand()
                ModeSwitch(mode: .bots)
            } trailing: {
                HeaderButton(title: "New Bot", systemImage: "plus") { chrome.showNewBot = true }
                    .disabled(!model.canAddBot)
                    .accessibilityIdentifier("bots.new")
            }
            HStack(spacing: 0) {
                BotList(entries: entries, current: current(entries)) { chrome.showNewBot = true }
                    .column(width: 340)
                detail(entries)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Palette.pane)
            }
            // Chats has no Run now; its own split fills the pane.
            KeyLegend(items: [
                (Shortcut.newChat.display, "new chat"),
                (chrome.botTab == .chats ? "" : Shortcut.runBot.display, "run now"),
                (Shortcut.botTabs.display, "tabs"),
                (Shortcut.bots.display, "Bots"),
            ].filter { !$0.0.isEmpty })
        }
        .font(.system(size: 13))
        .foregroundStyle(Palette.text)
        .background(Palette.ground)
        .sheet(isPresented: Bindable(chrome).showNewBot) { NewBotSheet() }
        .modifier(CloseTaskConfirm())
        .sheet(item: Bindable(chrome).botSheet) { sheet in
            Group {
                switch sheet {
                case let .routine(_, workspace, draft): RoutineEditor(workspace: workspace, draft: draft)
                case let .soul(_, workspace, bot): BotSoulEditor(workspace: workspace, bot: bot)
                }
            }
            .environment(\.settingsHost, sheet.host)
        }
        .task(id: model.botsLoad) { await model.loadBots(reload: true) }
    }

    /// The picked Bot or Routine, else the first Bot, else the first Routine.
    private func current(_ entries: [BotEntry]) -> BotPick? {
        switch chrome.botPick {
        case let pick? where entries.contains(where: { $0.id == pick }):
            return pick
        case let .routine(id)? where model.hostRoutine(id) != nil:
            return chrome.botPick
        default:
            return entries.first?.id ?? model.routinesWithoutBot.first.map { .routine(id: $0.id) }
        }
    }

    @ViewBuilder
    private func detail(_ entries: [BotEntry]) -> some View {
        switch current(entries) {
        case let pick? where pick.isBot:
            if let e = entries.first(where: { $0.id == pick }) {
                BotDetailPane(entry: e).id(e.id).environment(\.settingsHost, e.host)
            }
        case let .routine(id)?:
            if let r = model.hostRoutine(id) { RoutineDetailPane(routine: r.routine, host: r.host).id(r.id) }
        default:
            ContentUnavailableView {
                Label(model.shown.contains { $0.settings.settings == nil } ? "Loading Bots" : "No Bots yet", systemImage: "sparkles")
            } description: {
                Text("A Bot owns Routines and starts from its soul and memory. New Bot starts with a chat.")
            }
        }
    }
}
