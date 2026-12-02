import MuxaV2
import SwiftUI

/// The left column of Bots: every host's Bots by (Workspace, host) with a dot
/// when one needs the user or runs, then the Routines no Bot owns, failed and
/// paused first, the Workspaces whose Routines are turned off, and New Bot
/// (ADR 0109, addendum 2).
struct BotList: View {
    @Environment(NextModel.self) private var model
    @Environment(MacChrome.self) private var chrome
    let entries: [BotEntry]
    let current: BotPick?
    let newBot: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(model.botGroups(entries)) { g in
                    HStack(spacing: 6) {
                        SectionLabel(title: g.workspace, count: g.entries.count).fixedSize()
                        HostGroupMark(host: g.host)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8)
                    .padding(.top, 8)
                    .padding(.bottom, 4)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("bots.workspace.\(g.id)")
                    ForEach(g.entries) { e in
                        BotListRow(entry: e, selected: current == e.id) { chrome.botPick = e.id }
                            .opacity(model.isStale(e) ? 0.55 : 1)
                    }
                }
                let loose = model.routinesWithoutBot
                if !loose.isEmpty {
                    label("Routines without a Bot", count: loose.count)
                    ForEach(loose) { r in
                        RoutineListRow(routine: r.routine, hosted: r, selected: current == .routine(id: r.id)) {
                            chrome.botPick = .routine(id: r.id)
                        }
                        .staleDimmed(r.id)
                    }
                }
                RoutinesOffSection(everyHost: true)
                Button(action: newBot) {
                    Text("+ New Bot")
                        .foregroundStyle(Palette.accent)
                        .padding(.horizontal, 10)
                        .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!model.canAddBot)
                .accessibilityIdentifier("bots.add")
                if let error = model.requestError {
                    Text(error).font(.system(size: 12)).foregroundStyle(Palette.late).padding(8)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 14)
        }
    }

    private func label(_ title: String, count: Int) -> some View {
        SectionLabel(title: title, count: count)
            .padding(.horizontal, 8)
            .padding(.top, 8)
            .padding(.bottom, 4)
    }
}

/// A Bot's 48 pt row: its mark, its name with a dot, and its status line.
struct BotListRow: View {
    @Environment(NextModel.self) private var model
    let entry: BotEntry
    let selected: Bool
    let pick: () -> Void

    var body: some View {
        Button(action: pick) {
            HStack(spacing: 10) {
                BotMark(paused: !entry.bot.spec.enabled)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(entry.name).font(.system(size: 13.5, weight: .medium)).foregroundStyle(Palette.text)
                        if let color = entry.work.status.dot { StateDot(color: color, size: 7) }
                    }
                    Text(entry.statusLine)
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.textTertiary)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .selectableRow(selected)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("bot.\(model.qualify("\(entry.workspace.name).\(entry.name)", entry.host))")
    }
}

/// The sparkle tile that marks a Bot.
struct BotMark: View {
    var paused = false
    var size: CGFloat = 28

    var body: some View {
        Image(systemName: "sparkles")
            .font(.system(size: size * 0.45, weight: .semibold))
            .foregroundStyle(paused ? Palette.textTertiary : Palette.accent)
            .frame(width: size, height: size)
            .background((paused ? Palette.pill : Palette.accent.opacity(0.16)), in: RoundedRectangle(cornerRadius: size * 0.28))
            .accessibilityHidden(true)
    }
}
