import Foundation
import MuxaV2

/// What the Bots list picked: a Bot of a Workspace on its host, or a Routine
/// without a Bot by its qualified id (ADR 0109, addendum 2).
enum BotPick: Hashable {
    case bot(host: HostRef, workspace: String, name: String)
    case routine(id: String)

    var isBot: Bool { if case .bot = self { true } else { false } }
}

/// A Routine of one host. `id` is its `workspace/name`, qualified as Task ids are.
struct HostRoutine: Identifiable {
    let host: HostRef
    let routine: Routine
    let id: String
}

/// The tabs of a Bot's page; on the Mac `⌘1`…`⌘5` pick them in Bots.
enum BotTab: Int, CaseIterable {
    case home = 1, chats, routines, files, settings

    var title: String {
        switch self {
        case .home: "Home"
        case .chats: "Chats"
        case .routines: "Routines"
        case .files: "Files"
        case .settings: "Settings"
        }
    }
}

/// What New Bot did: whether the Bot was added, and its first talk.
struct BotCreation {
    var added: Bool
    var talk: Terminal?
    var error: String?
}

/// A Bot of a Workspace as the Bots page shows it: its host, its settings and its work.
struct BotEntry: Identifiable {
    let host: HostRef
    let workspace: SettingsWorkspace
    let bot: SettingsBot
    let work: BotWork
    /// `workspace/name`, qualified with the host's number: keys a page's tab.
    let key: String

    var id: BotPick { .bot(host: host, workspace: workspace.name, name: bot.name) }
    var name: String { bot.name }
}

/// The Bots of one Workspace on one host: a group of the Bots list.
struct BotGroup: Identifiable {
    let workspace: String
    let host: HostRef
    let entries: [BotEntry]
    /// The Workspace name, qualified with the host's number (`app@1`).
    let id: String
}

extension NextModel {
    /// The entries in groups of (Workspace, host), in the order they come.
    func botGroups(_ entries: [BotEntry]) -> [BotGroup] {
        var groups: [BotGroup] = []
        for e in entries {
            if let last = groups.last, last.workspace == e.workspace.name, last.host == e.host {
                groups[groups.count - 1] = BotGroup(workspace: last.workspace, host: last.host, entries: last.entries + [e],
                                                    id: last.id)
            } else {
                groups.append(BotGroup(workspace: e.workspace.name, host: e.host, entries: [e],
                                       id: qualify(e.workspace.name, e.host)))
            }
        }
        return groups
    }

    /// Changes when a shown host connects or goes: Bots read every connected host again.
    var botsLoad: String { shown.map { "\($0.key.stable)|\($0.isConnected)" }.joined(separator: ",") }

    /// Every shown host's Bots, grouped as Focus groups Tasks: by Workspace
    /// name, then the user's host order. A Bot lives on one host: only that
    /// host's items, terminals and Routines count for it (ADR 0109, addendum 2).
    func botEntries() -> [BotEntry] {
        let all = inbox
        let terminals = terminals
        return shown.flatMap { c in
            let key = c.key
            var own = all
            own.items = all.items.filter { hostRef(of: $0.id) == key }
            own.done = all.done.filter { hostRef(of: $0.id) == key }
            let ownTerminals = terminals.filter { hostRef(of: $0.id) == key }
            return (c.settings.settings?.workspaces ?? []).flatMap { w in
                w.bots.map { b in
                    BotEntry(host: key, workspace: w, bot: b, work: BotWork(
                        bot: b.name, workspace: w.name, enabled: b.spec.enabled, inbox: own, terminals: ownTerminals,
                        routines: c.routines), key: qualify("\(w.name)/\(b.name)", key))
                }
            }
        }
        .enumerated()
        .sorted { a, b in
            let l = (a.element.workspace.name, shownRank(a.element.host), a.offset)
            let r = (b.element.workspace.name, shownRank(b.element.host), b.offset)
            return l < r
        }
        .map(\.element)
    }

    /// The Bot a terminal works for: its host, Workspace and name (ADR 0109,
    /// addendum 2); nil for a terminal of no Bot.
    func botOf(_ t: Terminal) -> (host: HostRef, workspace: String, bot: String)? {
        guard t.belongsToBot, let workspace = t.labels["muxa.workspace"], let bot = t.bot ?? t.lead,
              let host = hostRef(of: t.id) else { return nil }
        return (host, workspace, bot)
    }

    /// The Bot `pick` names, if its host still lists it.
    func botEntry(_ pick: BotPick?) -> BotEntry? {
        guard let pick, case .bot = pick else { return nil }
        return botEntries().first { $0.id == pick }
    }

    /// The settings of `host`: a Bot's page reads and writes its own host's.
    func settings(on host: HostRef?) -> SettingsModel {
        host.flatMap { connections[$0]?.settings } ?? settings
    }

    /// Every shown host's Routines.
    var hostRoutines: [HostRoutine] {
        shown.flatMap { c in c.routines.map { HostRoutine(host: c.key, routine: $0, id: qualify($0.id, c.key)) } }
    }

    /// The Routine of a qualified id.
    func hostRoutine(_ id: String) -> HostRoutine? { hostRoutines.first { $0.id == id } }

    /// Routines no Bot owns, across hosts: failed or held (paused) ones first.
    var routinesWithoutBot: [HostRoutine] {
        let own = hostRoutines.filter { $0.routine.bot == nil }
        func held(_ r: HostRoutine) -> Bool { !r.routine.enabled || r.routine.last?.ok == false }
        return own.filter(held) + own.filter { !held($0) }
    }

    /// Bots opened: every connected host's settings and Routines, not only
    /// the scope host's. `reload` reads again after a change.
    func loadBots(reload: Bool = false) async {
        for c in shown where c.isConnected {
            if reload || c.settings.settings == nil { await c.settings.load() }
            await refreshRoutines(on: c.key)
        }
    }

    /// Today's count of the Bot, from its own host.
    func botCount(_ e: BotEntry) -> BotCount? {
        connections[e.host]?.inbox.bots?.first { $0.workspace == e.workspace.name && $0.bot == e.name }
    }

    /// The Bot's host is not connected: its page shows what it last sent, read-only.
    func isStale(_ e: BotEntry) -> Bool { isStaleHost(e.host) }

    /// The Bot's live talks: Task agents with its `muxa.bot`.
    func talks(of e: BotEntry) -> [Terminal] {
        e.work.terminals.filter { $0.isTaskAgent && $0.bot == e.name }
    }

    /// Its Routines as its host's live list has them.
    func routines(of e: BotEntry) -> [Routine] {
        (connections[e.host]?.routines ?? []).filter { $0.bot == e.name && $0.workspace == e.workspace.name }
    }

    /// A new talk; a time in the title keeps it apart from the open ones,
    /// since a folder Task with the same title is the same Task.
    /// `goal` is the first message, as typed on the Bot's Home.
    func startChat(with e: BotEntry, goal: String? = nil, now: Date = .now) async -> Terminal? {
        let stamp = now.formatted(date: .abbreviated, time: .shortened)
        return await startTalk(workspace: e.workspace.name, bot: e.name, title: "Talk to \(e.name) · \(stamp)", goal: goal,
                               on: e.host)
    }

    /// Its most recent live talk: a Bot's page opens on it (ADR 0086). Its
    /// state does not count: Claude Code reports `done` after every turn, and
    /// the talk then waits for the user's next message.
    func liveTalk(of e: BotEntry) -> Terminal? {
        talks(of: e).last
    }

    /// The terminals have not come yet: a Bot page that opens now lands
    /// again once its live talk shows.
    var terminalsPending: Bool { terminals.isEmpty }

    /// New Bot (ADR 0086 decision 3): `bot-add` on `host`, then its first
    /// talk there. A talk that did not start leaves the Bot added and says so.
    func createBot(_ spec: BotSpec, in workspace: String, on host: HostRef?) async -> BotCreation {
        if let failure = await settings(on: host).save([.botAdd(workspace: workspace, bot: spec)]) {
            return BotCreation(added: false, talk: nil, error: failure)
        }
        if let host { lastBotHost = host }
        let goal = spec.description.map { "You are \(spec.name): \($0). Ask me what to watch, then propose your Routines." }
        guard let t = await startTalk(workspace: workspace, bot: spec.name, title: "Talk to \(spec.name)", goal: goal, on: host)
        else {
            return BotCreation(added: true, talk: nil,
                               error: "\(spec.name) was added, but its chat did not start: \(requestError ?? "unknown error")")
        }
        return BotCreation(added: true, talk: t, error: nil)
    }

    /// The hosts New Bot can add to: the connected ones, in the user's order.
    var botHosts: [HostRef] { shown.filter(\.isConnected).map(\.key) }

    /// New Bot is open while some connected host lets the app edit its settings.
    var canAddBot: Bool { shown.contains { $0.isConnected && !$0.settings.readOnly && $0.settings.settings != nil } }

    /// The Bot's page cannot change it: its host is not connected, or runs read-only.
    func botReadOnly(_ e: BotEntry) -> Bool { isStale(e) || settings(on: e.host).readOnly }

    /// New Bot's host: the one last used while it is shown, else the scope host.
    var newBotHost: HostRef? {
        if let last = lastBotHost, shown.contains(where: { $0.key == last && $0.isConnected }) { return last }
        return scope?.key
    }

    /// Pause or Resume: `bot-update` with the Bot's switch; its Routines follow it.
    func setBot(_ e: BotEntry, enabled: Bool) async {
        var spec = e.bot.spec
        spec.enabled = enabled
        if let failure = await settings(on: e.host).save([.botUpdate(workspace: e.workspace.name, bot: spec)]) {
            requestError = failure
        }
        await refreshRoutines(on: e.host)
    }
}
