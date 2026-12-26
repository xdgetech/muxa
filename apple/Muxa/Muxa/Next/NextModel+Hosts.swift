import Foundation
import MuxaSession
import MuxaV2

/// The connected hosts merged into one view (ADR 0109). Each host's ids get
/// its number (`t3@1`) unless it is the first host of this run, so two hosts'
/// `t3` stay apart and one host's ids look as they always did.
extension NextModel {
    // MARK: Hosts

    /// The connections the lists show, in the user's order: this Mac, the
    /// demo hosts, then the saved hosts as Settings orders them. A second
    /// connection to a host already shown is left out.
    var shown: [HostConnection] {
        let saved = hosts.hosts.compactMap { connections[.saved($0.id)] }
        let others = connections.values
            .filter { if case .saved = $0.key { false } else { true } }
            .sorted { rank($0.key) < rank($1.key) }
        return (others + saved).filter { !$0.duplicate }
    }

    private func rank(_ key: HostRef) -> Int {
        switch key {
        case .local: 0
        case .demo(let n): n
        case .saved: 1000
        }
    }

    /// A host's place in the user's order, for groups of one name.
    func shownRank(_ key: HostRef?) -> Int { shown.firstIndex { $0.key == key } ?? 0 }

    /// Several hosts are connected: rows and groups carry a host mark.
    var showsMarks: Bool { shown.count > 1 }

    /// The host in scope for Settings, Routines, Bots and Host resources.
    var scope: HostConnection? {
        shown.first { $0.key == scopeKey } ?? shown.first { $0.isConnected } ?? shown.first
    }

    /// One link for the whole app: connected while any host is.
    var link: Link {
        let links = shown.map(\.link)
        if links.contains(.connected) { return .connected }
        if let r = links.first(where: { if case .reconnecting = $0 { true } else { false } }) { return r }
        if links.contains(.connecting) { return .connecting }
        if let f = links.first(where: { if case .failed = $0 { true } else { false } }) { return f }
        return .offline
    }

    var isConnected: Bool { link == .connected }

    /// What Home calls the connection: the host, or how many there are.
    var connectionTitle: String {
        let list = shown
        if list.count == 1, let only = list.first { return title(only.key) }
        return "\(list.count) hosts"
    }

    func title(_ key: HostRef) -> String {
        switch key {
        case .saved(let id): hosts.host(id)?.title ?? "Host"
        case .local: "This Mac"
        case .demo: connections[key]?.info?.name ?? "Demo"
        }
    }

    /// The short label on rows and groups (ADR 0109).
    func mark(_ key: HostRef) -> String {
        switch key {
        case .saved(let id): hosts.host(id)?.shownMark ?? "Host"
        default: MuxaSession.Host.mark(title(key))
        }
    }

    /// The host mark of a qualified id, while several hosts are connected.
    func mark(of id: String?) -> String? {
        guard showsMarks, let key = hostRef(of: id) else { return nil }
        return mark(key)
    }

    /// The row's host is not connected: it shows what it last sent, read-only.
    func isStale(_ id: String?) -> Bool {
        guard let key = hostRef(of: id) else { return false }
        return connections[key]?.isConnected != true
    }

    // MARK: Qualified ids

    func qualify(_ id: String, _ key: HostRef) -> String {
        let n = ordinals[key] ?? 0
        return n == 0 ? id : "\(id)@\(n)"
    }

    /// The host and its own id of a qualified id.
    func resolve(_ id: String) -> (HostConnection, String)? {
        var n = 0
        var raw = id
        if let at = id.lastIndex(of: "@"), let parsed = Int(id[id.index(after: at)...]) {
            n = parsed
            raw = String(id[..<at])
        }
        guard let key = ordinals.first(where: { $0.value == n })?.key, let c = connections[key] else { return nil }
        return (c, raw)
    }

    func hostRef(of id: String?) -> HostRef? {
        guard let id else { return nil }
        return resolve(id)?.0.key
    }

    private func qualified(_ t: Terminal, _ c: HostConnection) -> Terminal {
        var t = t
        t.id = qualify(t.id, c.key)
        // A host that is not connected cannot say what its agents do now.
        if !c.isConnected { t.status = nil }
        return t
    }

    private func qualified(_ i: InboxItem, _ c: HostConnection) -> InboxItem {
        var i = i
        i.id = qualify(i.id, c.key)
        i.terminal = i.terminal.map { qualify($0, c.key) }
        i.thread = i.thread.map { qualify($0, c.key) }
        return i
    }

    // MARK: Merged lists

    var terminals: [Terminal] { shown.flatMap { c in c.terminals.map { qualified($0, c) } } }

    var paused: [Paused] {
        shown.flatMap { c in
            c.paused.map { p in
                var p = p
                p.terminal.id = qualify(p.terminal.id, c.key)
                return p
            }
        }
    }

    var loops: [String: LoopInfo] {
        var all: [String: LoopInfo] = [:]
        for c in shown {
            for (id, info) in c.loops {
                var info = info
                info.terminal = qualify(id, c.key)
                all[info.terminal] = info
            }
        }
        return all
    }

    /// Agents waiting on the user. A Task's also has an Inbox item (ADR 0121).
    /// Every kind counts, Routine runs and team members too (ADR 0086 §6).
    var needsYou: [Terminal] {
        terminals.filter {
            $0.live && $0.labels["muxa.role"] == "agent" && ["blocked", "waiting"].contains($0.status?.state ?? "")
        }
    }

    /// The waiting agents Home has no item for: Routine runs, talks, and the
    /// Tasks of a host before ADR 0121.
    var needsYouWithoutItem: [Terminal] {
        let listed = Set(inbox.items.filter(\.isWaiting).compactMap(\.terminal))
        return needsYou.filter { !listed.contains($0.id) }
    }

    /// Every host's Inbox in one list: each host's order is kept, and the
    /// device's order interleaves them (ADR 0109).
    var inbox: Inbox {
        let list = shown
        if list.count == 1, let only = list.first {
            var i = only.inbox
            i.items = i.items.map { qualified($0, only) }
            i.done = i.done.map { qualified($0, only) }
            return i
        }
        let lists = list.map { c in c.inbox.items.map { (item: qualified($0, c), stable: stable($0.id, c.key)) } }
        let items = InboxMerge.merge(lists, order: inboxOrder)
        var merged = Inbox.empty
        merged.revision = list.reduce(0) { $0 &+ $1.inbox.revision }
        merged.items = items
        merged.done = list.flatMap { c in c.inbox.done.map { qualified($0, c) } }
        merged.bots = scope?.inbox.bots
        return merged
    }

    /// An item's key in the device order: its host and its own id.
    func stable(_ raw: String, _ key: HostRef) -> String { "\(key.stable)|\(raw)" }

    /// The stable key of a qualified item id.
    func stable(_ id: String) -> String? {
        guard let (c, raw) = resolve(id) else { return nil }
        return stable(raw, c.key)
    }

    // MARK: The host in scope

    var routines: [Routine] { scope?.routines ?? [] }
    var routineProblems: [RoutineProblem] { scope?.routineProblems ?? [] }
    var routinesOff: [RoutinesOff] { scope?.routinesOff ?? [] }
    var workspaceList: [Workspace] { scope?.workspaceList ?? [] }
    var host: HostReport? { scope?.report }

    /// The scope host's terminals, ids qualified. Its report, disk rows and
    /// token use name its own ids and folders, which another host may share.
    var scopeTerminals: [Terminal] { scope.map { c in c.terminals.map { qualified($0, c) } } ?? [] }

    /// The scope host's terminal of its own id `raw`.
    func scopeTerminal(_ raw: String?) -> Terminal? {
        guard let raw, let c = scope else { return nil }
        let id = qualify(raw, c.key)
        return scopeTerminals.first { $0.id == id }
    }

    /// The Workspaces of `key`, for Focus's sidebar and Start Task.
    func workspaceList(_ key: HostRef?) -> [Workspace] {
        guard let key else { return workspaceList }
        return connections[key]?.workspaceList ?? []
    }

    // MARK: Chats and Reader files

    var chats: [UInt32: [ChatEntry]] { merged(chatHandles) { $0.chats } }
    var chatPrompts: [UInt32: ChatPrompt] { merged(chatHandles) { $0.chatPrompts } }
    var chatEnded: [UInt32: String] { merged(chatHandles) { $0.chatEnded } }
    var readerContents: [UInt32: ReaderContent] { merged(readerHandles) { $0.readerContents } }
    var readerEnded: [UInt32: String] { merged(readerHandles) { $0.readerEnded } }

    private func merged<V>(_ handles: Handles, _ of: (HostConnection) -> [UInt32: V]) -> [UInt32: V] {
        var all: [UInt32: V] = [:]
        for h in handles.all {
            if let c = connections[h.key], let v = of(c)[h.raw] { all[h.handle] = v }
        }
        return all
    }
}

/// The merged Inbox's order (ADR 0109): each host's order stays, and among
/// the hosts' next items the one the device placed first comes first. An
/// item the device has not placed yet is new: it goes to the top.
enum InboxMerge {
    static func merge(_ lists: [[(item: InboxItem, stable: String)]], order: [String]) -> [InboxItem] {
        let index = Dictionary(order.enumerated().map { ($1, $0) }) { a, _ in a }
        var heads = Array(repeating: 0, count: lists.count)
        var out: [InboxItem] = []
        while true {
            var best: (list: Int, rank: Int)?
            for (l, list) in lists.enumerated() where heads[l] < list.count {
                let rank = index[list[heads[l]].stable] ?? -1
                if let b = best, rank >= b.rank { continue }
                best = (l, rank)
            }
            guard let pick = best else { return out }
            out.append(lists[pick.list][heads[pick.list]].item)
            heads[pick.list] += 1
        }
    }
}
