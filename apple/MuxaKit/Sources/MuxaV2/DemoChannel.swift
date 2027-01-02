import Foundation
import MuxaTransport

/// Protocol v2 served in memory with fixed content, for Try the Demo, the UI
/// tests and client tests. It answers like the muxa server; a terminal echoes
/// what is typed. Capture reads only the kind, a known `#Workspace` and
/// `due today|tomorrow|YYYY-MM-DD`.
public final class DemoChannel: ByteChannel {
    public let bytes: AsyncThrowingStream<Data, any Error>
    private let server: DemoServer

    public init(content: DemoContent = .standard) {
        let (bytes, out) = AsyncThrowingStream<Data, any Error>.makeStream()
        self.bytes = bytes
        server = DemoServer(content: content, out: out)
    }

    public func send(_ data: Data) async throws { await server.receive(data) }
    public func close() async { await server.close() }
}

/// What the demo shows.
public struct DemoContent: Sendable {
    public var terminals: [Terminal]
    /// Each terminal's screen, by id.
    public var screens: [String: String]
    public var inbox: [InboxItem]
    public var routines: [Routine]
    /// The names Capture knows.
    public var workspaces: [String]
    /// What `workspaces` answers.
    public var taskWorkspaces: [Workspace]
    /// What the Reader shows in every Task's folder, by kind.
    public var files: [ReaderKind: [DemoFile]]
    /// Each Task agent's conversation, by terminal id.
    public var chats: [String: ChatUpdate]
    /// Review items whose Approve without force is refused with
    /// `would-lose-work`, and the message, by item id.
    public var losesWork: [String: String]
    /// What `settings` answers first; `settings-update` changes it in memory.
    public var settings: Settings
    /// The paused Tasks (ADR 0104).
    public var paused: [Paused]
    /// What `subscriptions` answers (ADR 0103).
    public var subscriptions: [SubscriptionUsage]
    /// What `token-usage` answers, for any day (ADR 0103 §6).
    public var tokenUsage: TokenUsage
    /// Older lines a full-screen program draws above its screen after a wheel-up
    /// press, as Claude Code and Codex scroll their own history; by terminal id.
    public var history: [String: String] = [:]
    /// What was said in a Task's Thread before the demo began, by the agent's terminal id.
    public var said: [String: [ThreadEntry]] = [:]
    /// What `host-check` answers. A login terminal marks its agent logged in.
    public var hostCheck: HostCheck = DemoHost.check
    /// What `welcome` says about the host (ADR 0109).
    public var host: HostInfo? = HostInfo(id: "de300000000000000000000000000001", name: "Demo")
    /// Less than `files` is an older host.
    public var botTakes = BotTakes.files
    /// How long the Workspace Bot works on a message, which it then answers in
    /// words only. Zero: it answers at once and starts or changes a Task.
    public var botThinks: Duration = .zero
    /// The images a Chat names, in base64, by path without `./`; nil is a host before ADR 0151.
    public var chatImages: [String: String]? = [:]
    /// A Task's agent writes its answer line by line, one each time this passes.
    public var writesSlowly: Duration?
    /// Each Bot's count for today; the server dates them.
    public var botCounts: [BotCount] = [BotCount(workspace: "app", bot: "pr-watch", done: 4, deleted: 1, added: 2)]

    public init(terminals: [Terminal], screens: [String: String], inbox: [InboxItem], routines: [Routine], workspaces: [String],
                taskWorkspaces: [Workspace] = [], files: [ReaderKind: [DemoFile]] = [:], chats: [String: ChatUpdate] = [:],
                losesWork: [String: String] = [:], settings: Settings = Settings(revision: "1"),
                subscriptions: [SubscriptionUsage] = [], tokenUsage: TokenUsage = TokenUsage(day: ""), paused: [Paused] = []) {
        self.subscriptions = subscriptions
        self.tokenUsage = tokenUsage
        self.terminals = terminals
        self.screens = screens
        self.inbox = inbox
        self.routines = routines
        self.workspaces = workspaces
        self.taskWorkspaces = taskWorkspaces
        self.files = files
        self.chats = chats
        self.losesWork = losesWork
        self.settings = settings
        self.paused = paused
    }
}

/// A Reader file of the demo: its list entry and its content.
public struct DemoFile: Sendable {
    public var entry: ReaderEntry
    public var content: ReaderContent

    public init(entry: ReaderEntry, content: ReaderContent) {
        self.entry = entry
        self.content = content
    }
}

actor DemoServer {
    private let out: AsyncThrowingStream<Data, any Error>.Continuation
    private var buf: [UInt8] = []
    private var content: DemoContent
    private var inbox: Inbox
    /// Uploads by folder and file name, so a second one with the same name gets a number.
    private var uploads: Set<String> = []
    /// The names of the images kept for a message to a Bot.
    private var keptImages: Set<String> = []
    private var nextItem = 100
    private var channels: [UInt32: String] = [:]
    private var offsets: [UInt32: UInt64] = [:]
    private var applied: [UInt32: UInt64] = [:]
    private var nextChannel: UInt32 = 1
    private var nextReader: UInt32 = 1
    private var loops: [String: LoopInfo] = [:]
    private var paused: [Paused]
    private var threads: DemoThreads
    private var nextChat: UInt32 = 1
    /// The open chats' terminals.
    private var chatOf: [UInt32: String] = [:]
    private var workspaceBot = DemoWorkspaceBot()
    /// The Bot's last turn, when it takes time: the next one waits for it.
    private var botTurn: Task<Void, Never>?
    private var filings = DemoFilings()
    private var nextTerminal = 1
    private var watching = false

    init(content: DemoContent, out: AsyncThrowingStream<Data, any Error>.Continuation) {
        self.content = content
        self.out = out
        paused = content.paused
        threads = DemoThreads(terminals: content.terminals, paused: content.paused, said: content.said, reviews: content.inbox)
        inbox = Inbox(revision: 1, items: content.inbox, done: [])
        // pr-watch has used two of its three items today, as a host counts them.
        let today = Date.now.formatted(.iso8601.year().month().day())
        inbox.bots = content.botCounts.map { var c = $0; c.day = today; return c }
    }

    func close() {
        botTurn?.cancel()
        out.finish()
    }

    func receive(_ data: Data) {
        buf += data
        do {
            while let frame = try Frame.decode(&buf) { handle(frame) }
        } catch {
            out.finish(throwing: error)
        }
    }

    private func handle(_ f: Frame) {
        switch (f.channel, f.kind) {
        case (0, .data):
            guard let msg = (try? JSONSerialization.jsonObject(with: Data(f.payload))) as? [String: Any] else { return }
            control(msg)
        case (let n, .data):
            guard let (seq, bytes) = f.splitU64(), let id = channels[n] else { return }
            if seq > applied[n, default: 0] {
                applied[n] = seq
                // The demo's program echoes keys; Return starts a new line. Mouse
                // reports (SGR, `ESC [ <`) are the program's, not text.
                if Self.isMouseReport(bytes) {
                    wheel(n, id, bytes)
                } else if bytes == [Self.codexCopyKey], content.terminals.first(where: { $0.id == id })?.status?.app == "codex" {
                    copyLastMessage(id)
                } else {
                    let echo = bytes.flatMap { $0 == 13 ? [13, 10] : [$0] }
                    content.screens[id, default: ""] += String(decoding: echo, as: UTF8.self)
                    write(Frame.withU64(n, offsets[n, default: 0], echo))
                    offsets[n, default: 0] += UInt64(echo.count)
                    answered(id)
                }
            }
            write(Frame(channel: n, kind: .ack, payload: le(seq)))
        case (let n, .close):
            channels[n] = nil
        default:
            break
        }
    }

    private func control(_ m: [String: Any]) {
        let id = (m["id"] as? NSNumber)?.uint64Value ?? 0
        let item = m["item"] as? String ?? ""
        switch m["type"] as? String {
        case "hello":
            guard (m["version"] as? NSNumber)?.intValue == 2 else {
                return send(["type": "error", "code": "version", "message": "this server speaks protocol 2"])
            }
            var welcome: [String: Any] = ["type": "welcome", "version": 2, "server": "muxa demo", "backend": "demo",
                                          "token": "demo", "resumed": []]
            if let h = content.host { welcome["host"] = ["id": h.id, "name": h.name] }
            send(welcome)
        case "terminals":
            reply(id, ["terminals": json(content.terminals.filter(\.live))])
        case "attach":
            attach(id, m["terminal"] as? String ?? "", cols: (m["cols"] as? NSNumber)?.uint16Value ?? 80)
        case "detach":
            let n = (m["channel"] as? NSNumber)?.uint32Value ?? 0
            channels[n] = nil
            write(Frame(channel: n, kind: .close, payload: []))
            reply(id, [:])
        case "start-task":
            startTask(id, m)
        case "watch":
            watching = true
            reply(id, [:])
        case "inbox":
            reply(id, ["inbox": inbox.wireObject])
        case "parse-capture":
            reply(id, ["capture": json(capture(m["text"] as? String ?? "", today: m["today"] as? String ?? ""))])
        case "inbox-add":
            let new = InboxItem(
                id: "d\(nextItem)", kind: ItemKind(rawValue: m["kind"] as? String ?? "") ?? .todo,
                title: m["title"] as? String ?? "", note: m["note"] as? String,
                workspace: m["workspace"] as? String, due: m["due"] as? String,
                created: Int64(Date().timeIntervalSince1970), source: "capture")
            nextItem += 1
            change(id) { $0.items.insert(new, at: 0) }
        case "inbox-move":
            let index = (m["index"] as? NSNumber)?.intValue ?? 0
            change(id) { inbox in
                guard let at = inbox.items.firstIndex(where: { $0.id == item }) else { return false }
                let moved = inbox.items.remove(at: at)
                inbox.items.insert(moved, at: min(index, inbox.items.count))
                return true
            }
        case "inbox-later":
            change(id) { inbox in
                guard let at = inbox.items.firstIndex(where: { $0.id == item }) else { return false }
                inbox.items.append(inbox.items.remove(at: at))
                return true
            }
        case "inbox-done":
            resolve(id, item)
        case "inbox-reopen":
            change(id) { inbox in
                guard let at = inbox.done.firstIndex(where: { $0.id == item }) else { return false }
                inbox.items.insert(inbox.done.remove(at: at), at: 0)
                return true
            }
        case "inbox-delete":
            change(id) { inbox in
                let before = inbox.items.count + inbox.done.count
                inbox.items.removeAll { $0.id == item }
                inbox.done.removeAll { $0.id == item }
                return inbox.items.count + inbox.done.count < before
            }
        case "inbox-delete-older", "inbox-delete-category":
            guard let days = (m["days"] as? NSNumber)?.int64Value, (1...3650).contains(days) else {
                return send(["type": "error", "id": id, "code": "bad-request", "message": "days must be 1 to 3650"])
            }
            let scoped = m["type"] as? String == "inbox-delete-category"
            guard !scoped || m["category"] is String else {
                return send(["type": "error", "id": id, "code": "bad-request", "message": "category is missing"])
            }
            let category = (m["category"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let cutoff = Int64(Date().timeIntervalSince1970) - days * 86_400
            func goes(_ i: InboxItem) -> Bool {
                i.created < cutoff && i.protected == nil && (!scoped || i.category == category)
            }
            change(id) { inbox in
                inbox.items.removeAll(where: goes)
                inbox.done.removeAll(where: goes)
                return true
            }
        case "inbox-protect", "inbox-unprotect":
            let stamp = m["type"] as? String == "inbox-protect" ? Int64(Date().timeIntervalSince1970) : nil
            change(id) { inbox in
                if let at = inbox.items.firstIndex(where: { $0.id == item }) {
                    inbox.items[at].protected = stamp
                } else if let at = inbox.done.firstIndex(where: { $0.id == item }) {
                    inbox.done[at].protected = stamp
                } else {
                    return false
                }
                return true
            }
        case "task-review":
            let t = content.terminals.first { $0.id == m["terminal"] as? String }
            let review = InboxItem(
                id: "d\(nextItem)", kind: .review, title: "Review \(t?.branch ?? "the Task")",
                note: m["note"] as? String, workspace: nil, due: nil,
                created: Int64(Date().timeIntervalSince1970), source: "task", terminal: t?.id)
            nextItem += 1
            threads.reviewed(review)
            change(id) { $0.items.insert(review, at: 0) }
        case "inbox-approve":
            guard let review = reviewItem(id, item), let terminal = review.terminal else { return }
            if m["worktree"] as? String != WorktreeChoice.force.rawValue, let why = content.losesWork[item] {
                return send(["type": "error", "id": id, "code": "would-lose-work", "message": why])
            }
            closeWithShells(terminal)
            threads.close(terminal, "approved")
            resolve(id, item)
            sendThreads()
        case "task-shell":
            taskShell(id, m["terminal"] as? String)
        case "login-start":
            loginStart(id, m["subscription"] as? String)
        case "close-terminal":
            guard let t = content.terminals.first(where: { $0.id == m["terminal"] as? String }), t.isTaskShell else {
                return send(["type": "error", "id": id, "code": "bad-request", "message": "only a Task's shell closes this way"])
            }
            close(t.id)
            reply(id, [:])
        case "close-task":
            closeTask(id, m)
        case "pause-task":
            pauseTask(id, m["terminal"] as? String ?? "")
        case "resume-task":
            resumeTask(id, m["terminal"] as? String ?? "")
        case "restart-task":
            restartTask(id, m["terminal"] as? String ?? "", chrome: m["chrome"] as? Bool ?? false)
        case "plan-approve":
            approvePlan(id, m)
        case "plan-stop":
            let thread = m["thread"] as? String ?? ""
            guard threads.record(thread)?.thread.plan != nil else { return noThread(id) }
            threads.editPlan(thread) { $0.state = "stopped" }
            threads.note(thread, "plan-stopped", "")
            endPlanItems(thread)
            reply(id, [:])
            sendThreads()
        case "task-message":
            messageTask(id, m["terminal"] as? String ?? "", m["text"] as? String ?? "")
        case "workspace-message":
            messageWorkspaceBot(id, m)
        case "workspace-read":
            let (workspace, project, thread) = (m["workspace"] as? String ?? "", m["project"] as? String, m["thread"] as? String)
            if workspaceBot.state(workspace, project: project, thread: thread) == .unread {
                workspaceBot.talk(workspace, project: project, thread: thread, state: nil)
            }
            reply(id, [:])
            sendBots()
        case "message-image":
            keepImage(id, m)
        case "message-file":
            fileMessage(id, m)
        case "filings":
            reply(id, ["filings": json(filings.list)])
        case "filing-send":
            let filing = m["filing"] as? String ?? ""
            guard let known = filings.list.first(where: { $0.id == filing }) else { return noFiling(id) }
            guard !known.isSent else { return reply(id, ["filing": json(known)]) }
            messageWorkspaceBot(id, m.merging(["text": known.text, "images": known.images ?? []]) { $1 }, filing: filing)
        case "filing-drop":
            filings.drop(m["filing"] as? String ?? "")
            reply(id, [:])
            sendFilings()
        case "workspace-bots":
            reply(id, ["bots": json(workspaceBot.bots), "images": content.botTakes != .nothing, "files": content.botTakes == .files])
        case "threads":
            reply(id, ["threads": json(threads.list)])
        case "thread":
            guard let r = threads.record(m["thread"] as? String ?? "") else { return noThread(id) }
            reply(id, ["thread": json(r.thread), "log": json(r.log), "outputs": json(r.outputs ?? [])])
        case "thread-output":
            let path = m["path"] as? String ?? ""
            let outputs = threads.record(m["thread"] as? String ?? "")?.outputs ?? []
            guard outputs.contains(where: { $0.terminal == m["terminal"] as? String && $0.files?.contains(path) == true }) else {
                return send(["type": "error", "id": id, "code": "not-found", "message": "\(path) is not an output of the Thread"])
            }
            guard let file = (content.files[.docs, default: []] + content.files[.images, default: []]).first(where: { $0.entry.path == path }) else {
                return send(["type": "error", "id": id, "code": "bad-request", "message": "\(path) is no longer on the host"])
            }
            reply(id, ["content": json(file.content)])
        case "thread-done":
            finishThread(id, m)
        case "thread-project":
            let thread = m["thread"] as? String ?? "", project = m["project"] as? String
            guard let found = threads.record(thread)?.thread else { return noThread(id) }
            if let project, !allWorkspaces.contains(where: { $0.name == found.workspace && $0.projects.contains { $0.name == project } }) {
                return send(["type": "error", "id": id, "code": "bad-request", "message": "no Project \(project)"])
            }
            threads.setProject(thread, project)
            reply(id, [:])
            sendThreads()
        case "paused-tasks":
            reply(id, ["paused": json(paused)])
        case "opened":
            opened(id, m["terminal"] as? String ?? "")
        case "upload":
            upload(id, m)
        case "inbox-request-changes":
            // Any item of a Task takes a reply (ADR 0122).
            guard let found = openItem(id, item) else { return }
            if let thread = found.thread {
                messageWorkspaceBot(id, ["workspace": found.workspace ?? "", "text": m["comment"] ?? "", "thread": thread, "images": m["images"] ?? []], answersItem: true)
                return
            }
            guard let terminal = found.terminal, let at = content.terminals.firstIndex(where: { $0.id == terminal }) else {
                return send(["type": "error", "id": id, "code": "bad-request", "message": "this item has no Task to reply to"])
            }
            let comment = m["comment"] as? String ?? ""
            guard !comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return send(["type": "error", "id": id, "code": "bad-request", "message": "the comment is empty"])
            }
            if ["blocked", "waiting"].contains(content.terminals[at].status?.state ?? "") {
                return send(["type": "error", "id": id, "code": "conflict",
                             "message": "the agent waits on a choice; answer it in the Task's Chat first"])
            }
            if !content.terminals[at].live { wake(at) }
            type(terminal, Array((comment + "\r\n").utf8))
            threads.said(terminal, "reply", comment)
            resolve(id, item)
            sendThreads()
        case "inbox-retry":
            retry(id, item)
        case "inbox-apply":
            applyProposal(id, item)
        case "inbox-suggestion":
            answerSuggestion(id, item, accept: m["accept"] as? Bool ?? false)
        case "workspaces":
            reply(id, ["workspaces": json(allWorkspaces.map(withTasks))])
        case "host":
            reply(id, ["host": json(DemoHost.report(terminals: content.terminals))])
        case "host-check":
            reply(id, ["host_check": json(content.hostCheck)])
        case "host-watch":
            // One report at once; the demo's figures do not change.
            reply(id, [:])
            send(["type": "host", "host": json(DemoHost.report(terminals: content.terminals))])
        case "host-unwatch":
            reply(id, [:])
        case "disk":
            reply(id, ["rows": json(DemoHost.diskRows)])
        case "subscriptions":
            reply(id, ["subscriptions": plain(content.subscriptions)])
        case "token-usage":
            var usage = content.tokenUsage
            usage.day = m["day"] as? String ?? usage.day
            reply(id, ["token_usage": plain(usage)])
        case "settings":
            reply(id, ["settings": plain(content.settings)])
        case "settings-update":
            updateSettings(id, m)
        case "routines":
            reply(id, ["routines": json(content.routines), "problems": [], "off": json(routinesOff)])
        case "run-routine":
            guard runRoutine(id, workspace: m["workspace"] as? String ?? "", name: m["name"] as? String ?? "") else { return }
            reply(id, [:])
        case "reader-list":
            guard let kind = readerKind(id, m) else { return }
            reply(id, ["list": json(ReaderList(root: "app", entries: listed(kind, html: m["html"] as? Bool == true)))])
        case "reader-open":
            guard let kind = readerKind(id, m) else { return }
            let path = m["path"] as? String
            guard let file = content.files[kind, default: []].first(where: { $0.entry.path == path }) else {
                return send(["type": "error", "id": id, "code": "bad-request", "message": "\(path ?? "") is not a listed file"])
            }
            let n = nextReader
            nextReader += 1
            reply(id, ["reader": n, "content": json(file.content)])
        case "reader-close":
            reply(id, [:])
        case "reader-folder":
            readerFolder(id, m["folder"] as? String ?? "")
        case "chat-open":
            let terminal = m["terminal"] as? String ?? ""
            guard content.terminals.contains(where: { $0.id == terminal && $0.isTaskAgent }) else {
                return send(["type": "error", "id": id, "code": "bad-request", "message": "\(terminal) is not a Task's agent"])
            }
            let update = content.chats[terminal] ?? ChatUpdate(reset: true, entries: [])
            let n = nextChat
            nextChat += 1
            chatOf[n] = terminal
            var opened: [String: Any] = ["chat": n, "update": json(update)]
            if content.chatImages != nil { opened["images"] = true }
            reply(id, opened)
        case "chat-image":
            let path = m["path"] as? String ?? ""
            let plain = path.hasPrefix("./") ? String(path.dropFirst(2)) : path
            let listed = content.files[.images]?.first { $0.entry.path == plain }?.content.data
            guard let data = content.chatImages?[plain] ?? listed else {
                return send(["type": "error", "id": id, "code": "bad-request", "message": "The image is not on the host."])
            }
            reply(id, ["content": json(ReaderContent(path: path, data: data))])
        case "chat-close":
            if let n = (m["chat"] as? NSNumber)?.uint32Value { chatOf[n] = nil }
            reply(id, [:])
        case "loops":
            reply(id, ["loops": json(loops.values.sorted { $0.terminal < $1.terminal })])
        case "loop-start":
            let terminal = m["terminal"] as? String ?? ""
            guard content.terminals.contains(where: { $0.id == terminal && $0.isTaskAgent }) else {
                return send(["type": "error", "id": id, "code": "bad-request", "message": "\(terminal) is not a Task's agent"])
            }
            let previous = (m["reset"] as? Bool) == true ? nil : loops[terminal]
            let lp = newLoop(terminal, m["loop"] as? [String: Any] ?? [:], previous: previous)
            setLoop(lp)
            reply(id, ["loop": json(lp)])
        case "loop-stop":
            let terminal = m["terminal"] as? String ?? ""
            guard var lp = loops[terminal] else {
                return send(["type": "error", "id": id, "code": "bad-request", "message": "\(terminal) has no Task Loop"])
            }
            if lp.isActive {
                lp.state = "stopped"
                lp.reason = "user"
                lp.since = Int64(Date().timeIntervalSince1970)
            }
            setLoop(lp)
            reply(id, ["loop": json(lp)])
        default:
            send(["type": "error", "id": id, "code": "bad-request", "message": "unknown request"])
        }
    }

    /// Settings' Workspaces whose Routines are turned off, as the daemon reports them.
    private var routinesOff: [RoutinesOff] {
        content.settings.workspaces.compactMap { w in
            w.routinesEnabled || w.routines.isEmpty ? nil : RoutinesOff(workspace: w.name, count: UInt32(w.routines.count))
        }
    }

    private func updateSettings(_ id: UInt64, _ m: [String: Any]) {
        guard m["revision"] as? String == content.settings.revision else {
            return send(["type": "error", "id": id, "code": "conflict", "message": "the settings changed; read them again"])
        }
        do {
            let ops = m["ops"] as? [Any] ?? []
            content.settings = try content.settings.demoApplying(ops)
            reply(id, ["settings": plain(content.settings)])
            renameBotItems(ops)
        } catch {
            send(["type": "error", "id": id, "code": "bad-request", "message": (error as? DemoSettingsRefusal)?.message ?? "the ops cannot apply"])
        }
    }

    /// After `bot-rename`, the server moves the Bot's items and counts to the new name (ADR 0089).
    private func renameBotItems(_ ops: [Any]) {
        let renames = ops.compactMap { $0 as? [String: Any] }.filter { $0["op"] as? String == "bot-rename" }
        guard !renames.isEmpty else { return }
        for r in renames {
            guard let w = r["workspace"] as? String, let from = r["from"] as? String, let to = r["to"] as? String else { continue }
            func move(_ items: inout [InboxItem]) {
                for i in items.indices where items[i].bot == from && items[i].workspace == w { items[i].bot = to }
            }
            move(&inbox.items)
            move(&inbox.done)
            if var counts = inbox.bots {
                for i in counts.indices where counts[i].bot == from && counts[i].workspace == w { counts[i].bot = to }
                inbox.bots = counts
            }
        }
        inbox.revision += 1
        if watching { send(["type": "inbox", "inbox": inbox.wireObject]) }
    }

    /// Applies a Bot's proposed settings as `settings-update` would, then
    /// marks the item Done (ADR 0083).
    private func applyProposal(_ id: UInt64, _ item: String) {
        guard let found = openItem(id, item) else { return }
        guard let proposal = found.settingsProposal else {
            return send(["type": "error", "id": id, "code": "bad-request", "message": "this item proposes no settings"])
        }
        guard proposal.revision == content.settings.revision else {
            return send(["type": "error", "id": id, "code": "conflict",
                         "message": "the settings changed since the Bot proposed this; ask it again"])
        }
        do {
            let ops = try proposal.ops.map { try $0.jsonObject() }
            content.settings = try content.settings.demoApplying(ops)
        } catch {
            let message = (error as? DemoSettingsRefusal)?.message ?? "the ops cannot apply"
            return send(["type": "error", "id": id, "code": "bad-request", "message": message])
        }
        resolve(id, item)
    }

    /// Accept applies the Capture assistant's kind, Workspace, due and note,
    /// or splits the item; either answer clears the suggestion (ADR 0084).
    private func answerSuggestion(_ id: UInt64, _ item: String, accept: Bool) {
        guard let found = openItem(id, item) else { return }
        guard let s = found.suggestion else {
            return send(["type": "error", "id": id, "code": "bad-request", "message": "this item has no suggestion"])
        }
        let now = Int64(Date().timeIntervalSince1970)
        let parts = accept ? s.split.map { title -> InboxItem in
            defer { nextItem += 1 }
            return InboxItem(id: "d\(nextItem)", kind: s.kind ?? found.kind, title: title,
                             workspace: s.workspace ?? found.workspace, due: s.due ?? found.due,
                             created: now, source: "capture")
        } : []
        change(id) { inbox in
            guard let at = inbox.items.firstIndex(where: { $0.id == item }) else { return false }
            inbox.items[at].suggestion = nil
            guard accept else { return true }
            if !parts.isEmpty {
                inbox.done.insert(inbox.items.remove(at: at), at: 0)
                inbox.items.insert(contentsOf: parts, at: at)
                return true
            }
            if let kind = s.kind { inbox.items[at].kind = kind }
            if let workspace = s.workspace { inbox.items[at].workspace = workspace }
            if let due = s.due { inbox.items[at].due = due }
            if let note = s.note {
                inbox.items[at].note = [inbox.items[at].note, note].compactMap { $0 }.joined(separator: "\n\n")
            }
            return true
        }
    }

    /// Starts a Routine; `false` after an error was sent.
    private func runRoutine(_ id: UInt64, workspace: String, name: String) -> Bool {
        guard let at = content.routines.firstIndex(where: { $0.workspace == workspace && $0.name == name }) else {
            send(["type": "error", "id": id, "code": "bad-request", "message": "no Routine \(name)"])
            return false
        }
        if content.routines[at].runningSince != nil {
            send(["type": "error", "id": id, "code": "conflict", "message": "\(name) already runs"])
            return false
        }
        content.routines[at].runningSince = Int64(Date().timeIntervalSince1970)
        return true
    }

    /// An open item, or nil after an error was sent.
    private func openItem(_ id: UInt64, _ item: String) -> InboxItem? {
        guard let found = inbox.items.first(where: { $0.id == item }) else {
            send(["type": "error", "id": id, "code": "not-found", "message": "no such item"])
            return nil
        }
        return found
    }

    /// An open Review item of a Task, or nil after an error was sent.
    private func reviewItem(_ id: UInt64, _ item: String) -> InboxItem? {
        guard let found = openItem(id, item) else { return nil }
        guard found.kind == .review, let terminal = found.terminal,
              content.terminals.contains(where: { $0.id == terminal }) else {
            send(["type": "error", "id": id, "code": "bad-request", "message": "this item is not the Review of a running Task"])
            return nil
        }
        return found
    }

    /// Runs again the Routine or the Task agent that made a Failed item.
    private func retry(_ id: UInt64, _ item: String) {
        guard let failed = openItem(id, item) else { return }
        func refuse() {
            send(["type": "error", "id": id, "code": "bad-request", "message": "only a Failed item of a Routine or a Task can run again"])
        }
        guard failed.kind == .failed else { return refuse() }
        if let routine = failed.routine {
            guard runRoutine(id, workspace: routine.workspace, name: routine.name) else { return }
        } else if let terminal = failed.terminal, let at = content.terminals.firstIndex(where: { $0.id == terminal }) {
            wake(at)
        } else {
            return refuse()
        }
        resolve(id, item)
    }

    /// Input to an agent with a waiting item answers it: the agent goes on and
    /// the item goes, without Done (ADR 0121).
    private func answered(_ terminal: String) {
        guard let item = inbox.items.firstIndex(where: { $0.waiting == true && $0.terminal == terminal }),
              let at = content.terminals.firstIndex(where: { $0.id == terminal }) else { return }
        inbox.items.remove(at: item)
        inbox.revision += 1
        if watching { send(["type": "inbox", "inbox": inbox.wireObject]) }
        wake(at)
    }

    /// The agent at `at` runs and works again.
    private func wake(_ at: Int) {
        content.terminals[at].live = true
        content.terminals[at].status = TerminalStatus(state: "working", app: content.terminals[at].status?.app)
        content.terminals[at].stateSinceMs = TaskOrder.nowMs()
        if watching { send(["type": "changed", "terminal": json(content.terminals[at])]) }
    }

    /// Moves an open item to done.
    private func resolve(_ id: UInt64, _ item: String) {
        change(id) { inbox in
            guard let at = inbox.items.firstIndex(where: { $0.id == item }) else { return false }
            inbox.done.insert(inbox.items.remove(at: at), at: 0)
            return true
        }
    }

    /// Closes a Task's terminal and its channels.
    private func close(_ terminal: String) {
        content.terminals.removeAll { $0.id == terminal }
        content.screens[terminal] = nil
        for (n, t) in channels where t == terminal {
            channels[n] = nil
            write(Frame(channel: n, kind: .close, payload: []))
        }
        if watching { send(["type": "removed", "terminal": terminal]) }
    }

    /// A shell beside a live Task agent, in its folder; three at most (ADR 0079).
    private func taskShell(_ id: UInt64, _ terminal: String?) {
        guard let agent = content.terminals.first(where: { $0.id == terminal && $0.live && $0.isTaskAgent }),
              let dir = agent.taskDir else {
            return send(["type": "error", "id": id, "code": "bad-request", "message": "a shell starts beside a live Task's agent"])
        }
        let shells = content.terminals.filter { $0.live && $0.isTaskShell && $0.taskDir == dir }
        guard shells.count < 3 else {
            return send(["type": "error", "id": id, "code": "conflict", "message": "a Task has at most 3 shells; close one first"])
        }
        var labels = ["muxa.kind": "task", "muxa.role": "shell", "muxa.dir": dir]
        labels["muxa.workspace"] = agent.labels["muxa.workspace"]
        labels["muxa.title"] = agent.labels["muxa.title"]
        let t = Terminal(id: newTerminalID(), name: agent.name.map { "\($0)-sh" }, live: true, status: nil,
                         labels: labels, cols: 80, rows: 24)
        content.terminals.append(t)
        content.screens[t.id] = "\(dir) $ "
        reply(id, ["terminal": json(t), "existing": false])
        if watching { send(["type": "changed", "terminal": json(t)]) }
    }

    /// A subscription's login terminal (ADR 0103 §7): one per subscription; the
    /// demo's screen shows where the agent asks to log in.
    private func loginStart(_ id: UInt64, _ name: String?) {
        guard let name, let sub = content.settings.subscriptions.first(where: { $0.name == name }) else {
            return send(["type": "error", "id": id, "code": "bad-request", "message": "no subscription named \(name ?? "")"])
        }
        if let live = content.terminals.first(where: {
            $0.live && $0.labels["muxa.kind"] == "login" && $0.labels["muxa.subscription"] == name
        }) {
            return reply(id, ["terminal": json(live), "existing": true])
        }
        let t = Terminal(id: newTerminalID(), name: "login-\(name)", live: true, status: nil,
                         labels: ["muxa.kind": "login", "muxa.subscription": name], cols: 80, rows: 24)
        content.terminals.append(t)
        content.hostCheck = DemoHost.loggedIn(sub.agent, in: content.hostCheck)
        content.screens[t.id] = sub.agent == "codex"
            ? "$ codex login\r\nOpen this link to sign in with ChatGPT.\r\n"
            : "$ claude\r\nSelect login method:\r\n › 1. Claude account with subscription\r\n"
        reply(id, ["terminal": json(t), "existing": false])
        if watching { send(["type": "changed", "terminal": json(t)]) }
    }

    /// The fixed Workspaces, then the ones Settings added: a Workspace added
    /// in the app is one Start Task can pick.
    private var allWorkspaces: [Workspace] {
        let added = content.settings.workspaces
            .filter { w in !content.taskWorkspaces.contains { $0.name == w.name } }
            .map { Workspace(name: $0.name, root: $0.root, repos: $0.repos, agent: Self.program($0.agent.command)) }
        // The Projects are the ones Settings shows.
        return (content.taskWorkspaces + added).map { w in
            var w = w
            w.projects = content.settings.workspaces.first { $0.name == w.name }?.projects ?? []
            w.agents = agents(of: w)
            return w
        }
    }

    /// The agents a Task can name, by the host's rule (ADR 0137).
    private func agents(of ws: Workspace) -> [WorkspaceAgent] {
        let s = content.settings
        let names = s.workspaces.first { $0.name == ws.name }?.subscriptions ?? []
        return AgentKind.allCases.map { kind in
            func login(_ spec: SubscriptionSpec) -> Bool { spec.agent == kind.id && (names.isEmpty || names.contains(spec.name)) }
            if ws.primary == kind || s.subscriptions.contains(where: login) { return WorkspaceAgent(agent: kind.id) }
            let why = names.isEmpty
                ? "\(kind.name) is not installed on this host. Install it, or start on \(kind.other.name)."
                : "Workspace \"\(ws.name)\" has no \(kind.name) login. Add a \(kind.name) subscription to it in Settings, or start on \(kind.other.name)."
            return WorkspaceAgent(agent: kind.id, why: why)
        }
    }

    /// The agent's program name from a Workspace's command; unset runs `claude`.
    private static func program(_ command: String?) -> String {
        command.flatMap { $0.split(separator: " ").first.map(String.init) } ?? "claude"
    }

    /// Keeps an upload's name, as the host would write it (ADR 0081); nothing is saved.
    /// Keeps the name of an image for a message to a Bot (ADR 0134).
    private func keepImage(_ id: UInt64, _ m: [String: Any]) {
        guard let name = checkedFile(id, m) else { return }
        let file = name as NSString
        let kept = "\(file.deletingPathExtension)-\(String(format: "%08x", keptImages.count + 1)).\(file.pathExtension)"
        keptImages.insert(kept)
        reply(id, ["image": kept])
    }

    /// The name of a file the host would take; nil after a refusal.
    private func checkedFile(_ id: UInt64, _ m: [String: Any]) -> String? {
        func refuse(_ message: String) -> String? {
            send(["type": "error", "id": id, "code": "bad-request", "message": message])
            return nil
        }
        let name = (m["name"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/") else { return refuse("send the file name only") }
        guard let data = Data(base64Encoded: m["data"] as? String ?? "") else { return refuse("data is not base64") }
        guard data.count <= V2Client.maxUpload else { return refuse("a file is at most 10 MB") }
        return name
    }

    private func upload(_ id: UInt64, _ m: [String: Any]) {
        func refuse(_ message: String) { send(["type": "error", "id": id, "code": "bad-request", "message": message]) }
        guard let t = (content.terminals + paused.map(\.terminal)).first(where: { $0.id == m["terminal"] as? String }),
              t.labels["muxa.kind"] == "task" else { return refuse("files go to a Task") }
        guard let name = checkedFile(id, m) else { return }
        let dir = t.taskDir ?? ""
        var file = name
        var n = 1
        while uploads.contains("\(dir)/\(file)") {
            n += 1
            let ext = (name as NSString).pathExtension
            let stem = (name as NSString).deletingPathExtension
            file = ext.isEmpty ? "\(name) \(n)" : "\(stem) \(n).\(ext)"
        }
        uploads.insert("\(dir)/\(file)")
        reply(id, ["path": ".muxa/uploads/\(file)"])
    }

    /// Closes a Task without its item, as Approve does, with its shells and open
    /// items. A paused Task's record goes instead.
    private func closeTask(_ id: UInt64, _ m: [String: Any]) {
        let target = m["terminal"] as? String
        let isPaused = paused.contains { $0.id == target }
        guard let target, isPaused || content.terminals.contains(where: { $0.id == target && $0.isTaskAgent }) else {
            return send(["type": "error", "id": id, "code": "bad-request", "message": "only a Task closes this way"])
        }
        let open = inbox.items.filter { $0.terminal == target }.map(\.id)
        if m["worktree"] as? String != WorktreeChoice.force.rawValue,
           let why = open.lazy.compactMap({ self.content.losesWork[$0] }).first {
            return send(["type": "error", "id": id, "code": "would-lose-work", "message": why])
        }
        if isPaused {
            paused.removeAll { $0.id == target }
            sendPaused()
        } else {
            closeWithShells(target)
        }
        threads.close(target, "closed")
        change(id) { inbox in
            for item in open {
                guard let at = inbox.items.firstIndex(where: { $0.id == item }) else { continue }
                inbox.done.insert(inbox.items.remove(at: at), at: 0)
            }
            return true
        }
        sendThreads()
    }

    /// Closes the Thread's open Tasks, then marks it done, by the host's rules
    /// (ADR 0131); or opens it again.
    private func finishThread(_ id: UInt64, _ m: [String: Any]) {
        let thread = m["thread"] as? String ?? "", done = m["done"] as? Bool == true
        guard let found = threads.record(thread)?.thread else { return noThread(id) }
        if done {
            let open = found.tasks.filter { !$0.isClosed }
            let risks = open.compactMap { t in risk(t.terminal).map { "\"\(t.title)\": \($0)" } }
            if m["worktree"] as? String != WorktreeChoice.force.rawValue, !risks.isEmpty {
                return send(["type": "error", "id": id, "code": "would-lose-work", "message": risks.joined(separator: "\n")])
            }
            if found.plan?.isOpen == true { threads.editPlan(thread) { $0.state = "stopped" } }
            let ids = Set(open.map(\.terminal))
            if paused.contains(where: { ids.contains($0.id) }) {
                paused.removeAll { ids.contains($0.id) }
                sendPaused()
            }
            for t in ids {
                closeWithShells(t)
                threads.close(t, "closed")
            }
            endItems { $0.thread == thread || $0.terminal.map(ids.contains) == true }
        }
        _ = threads.setDone(thread, done)
        reply(id, [:])
        sendThreads()
    }

    /// What closing the Task would stop or lose.
    private func risk(_ terminal: String) -> String? {
        let agent = content.terminals.first { $0.id == terminal && $0.live }
        let works = agent.map { !["done", "idle"].contains($0.status?.state) } ?? false
        let waits = ["blocked", "waiting"].contains(agent?.status?.state)
        let loses = inbox.items.lazy.filter { $0.terminal == terminal }.compactMap { self.content.losesWork[$0.id] }.first
        let found = [works ? (waits ? "its agent waits for your answer" : "its agent still works") : nil, loses].compactMap { $0 }
        return found.isEmpty ? nil : found.joined(separator: "; ")
    }

    /// Keeps the Task's agent as it was, stops its loop, then ends the agent and
    /// its shells (ADR 0104). Its places and items stay.
    private func pauseTask(_ id: UInt64, _ terminal: String) {
        guard let agent = content.terminals.first(where: { $0.id == terminal }) else {
            return send(["type": "error", "id": id, "code": "not-found", "message": "no terminal \(terminal)"])
        }
        guard agent.isTaskAgent else {
            return send(["type": "error", "id": id, "code": "bad-request", "message": "only a Task's agent pauses"])
        }
        let now = Int64(Date().timeIntervalSince1970)
        let active = loops[terminal].flatMap { $0.isActive ? $0 : nil }
        var kept = agent
        kept.live = false
        kept.status = nil
        kept.stateSinceMs = now * 1000
        let record = Paused(terminal: kept, pausedAt: now,
                            loop: active.map { LoopSpec(check: $0.check, maxAttempts: $0.maxAttempts, timeout: $0.timeout) })
        paused.append(record)
        if var lp = active {
            lp.state = "stopped"
            lp.reason = "user"
            lp.since = now
            setLoop(lp)
        }
        reply(id, ["paused": json(record)])
        closeWithShells(terminal)
        sendPaused()
    }

    /// Runs a paused Task's agent again with its labels, and its loop with the
    /// attempts kept.
    private func resumeTask(_ id: UInt64, _ terminal: String) {
        guard let record = paused.first(where: { $0.id == terminal }) else {
            return send(["type": "error", "id": id, "code": "not-found", "message": "\(terminal) is not a paused Task"])
        }
        reply(id, ["terminal": json(resume(record)), "existing": false])
    }

    private func resume(_ record: Paused) -> Terminal {
        var t = record.terminal
        t.id = newTerminalID()
        t.live = true
        t.status = TerminalStatus(state: "working", app: t.agentProgram ?? "claude-code")
        t.stateSinceMs = TaskOrder.nowMs()
        content.terminals.append(t)
        content.screens[t.id] = "Resuming \(t.taskTitle ?? t.name ?? "the Task")…\r\n"
        if let spec = record.loop { setLoop(newLoop(t.id, spec.json, previous: loops[record.id])) }
        content.chats[t.id] = content.chats[record.id]
        if watching { send(["type": "changed", "terminal": json(t)]) }
        endPause(record.id, movingTo: t.id)
        return t
    }

    /// The user's message to a Task (ADR 0132); a paused one runs again with it.
    private func messageTask(_ id: UInt64, _ terminal: String, _ message: String) {
        func refuse(_ code: String, _ why: String) { send(["type": "error", "id": id, "code": code, "message": why]) }
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return refuse("bad-request", "the comment is empty; say what to change") }
        let agent: Terminal
        if let record = paused.first(where: { $0.id == terminal }) {
            agent = resume(record)
        } else if let at = content.terminals.firstIndex(where: { $0.id == terminal && $0.isTaskAgent && !$0.isWorkspaceBot }) {
            if ["blocked", "waiting"].contains(content.terminals[at].status?.state ?? "") {
                return refuse("conflict", "the agent waits on a choice; answer it in the Task's Chat first")
            }
            if !content.terminals[at].live { wake(at) }
            agent = content.terminals[at]
        } else {
            return refuse("not-found", "no Task \(terminal)")
        }
        type(agent.id, Array((text + "\r\n").utf8))
        threads.said(agent.id, "reply", text)
        let n = content.chats[agent.id]?.entries.count ?? 0
        say(agent.id, [ChatEntry(id: "m\(n)", kind: "user", text: text)])
        if let pause = content.writesSlowly {
            Task { await writeSlowly(agent.id, "m\(n + 1)", pause) }
        } else {
            say(agent.id, [ChatEntry(id: "m\(n + 1)", kind: "assistant", text: "I'm on it.")])
        }
        reply(id, ["terminal": json(agent)])
        let reviews = inbox.items.filter { $0.kind == .review && $0.terminal == agent.id }
        if !reviews.isEmpty {
            inbox.items.removeAll { reviews.contains($0) }
            inbox.done.insert(contentsOf: reviews, at: 0)
            inbox.revision += 1
            if watching { send(["type": "inbox", "inbox": inbox.wireObject]) }
        }
        sendThreads()
    }

    /// Runs a live or paused Task's agent again with Claude in Chrome on or
    /// off, as a pause and a resume do on the server (ADR 0107).
    private func restartTask(_ id: UInt64, _ terminal: String, chrome: Bool) {
        let live = content.terminals.first { $0.id == terminal && $0.live && $0.isTaskAgent }
        let record = paused.first { $0.id == terminal }
        guard let old = live ?? record?.terminal else {
            return send(["type": "error", "id": id, "code": "not-found", "message": "no Task \(terminal)"])
        }
        if chrome, !takesChrome(old) {
            return send(["type": "error", "id": id, "code": "bad-request", "message": Self.chromeRefusal])
        }
        var t = old
        t.id = newTerminalID()
        t.live = true
        t.status = TerminalStatus(state: "working", app: t.agentProgram ?? "claude-code")
        t.stateSinceMs = TaskOrder.nowMs()
        t.labels[Terminal.chromeLabel] = chrome ? "on" : nil
        content.terminals.append(t)
        content.screens[t.id] = "Restarting \(t.taskTitle ?? t.name ?? "the Task")…\r\n"
        let previous = loops[old.id]
        let spec = record?.loop ?? previous.flatMap { $0.isActive ? LoopSpec(check: $0.check, maxAttempts: $0.maxAttempts, timeout: $0.timeout) : nil }
        if let spec { setLoop(newLoop(t.id, spec.json, previous: previous)) }
        reply(id, ["terminal": json(t), "existing": false])
        if live != nil { closeWithShells(old.id) }
        if watching { send(["type": "changed", "terminal": json(t)]) }
        endPause(old.id, movingTo: t.id)
    }

    private static let chromeRefusal = "Claude in Chrome is for Claude Code only; turn it off, or start the Task on Claude Code"

    /// Only Claude Code takes Claude in Chrome; a talk is always Claude Code.
    private func takesChrome(_ t: Terminal) -> Bool {
        if t.bot != nil { return true }
        if let agent = t.agentProgram { return agent == AgentKind.claude.id }
        return content.taskWorkspaces.first { $0.name == t.labels["muxa.workspace"] }?.takesChrome == true
    }

    /// An agent runs the paused Task again: the record goes, and its open items
    /// move to the new agent.
    private func endPause(_ old: String, movingTo new: String) {
        paused.removeAll { $0.id == old }
        threads.move(old, to: new)
        let moving = inbox.items.indices.filter { inbox.items[$0].terminal == old }
        for i in moving { inbox.items[i].terminal = new }
        if !moving.isEmpty {
            inbox.revision += 1
            if watching { send(["type": "inbox", "inbox": inbox.wireObject]) }
        }
        sendPaused()
        sendThreads()
    }

    /// Records when the user opened a Task, as the server does (ADR 0106).
    private func opened(_ id: UInt64, _ terminal: String) {
        let at = TaskOrder.nowMs()
        if let i = content.terminals.firstIndex(where: { $0.id == terminal }) {
            content.terminals[i].openedMs = at
            reply(id, [:])
            if watching { send(["type": "changed", "terminal": json(content.terminals[i])]) }
        } else if let i = paused.firstIndex(where: { $0.id == terminal }) {
            paused[i].terminal.openedMs = at
            reply(id, [:])
            sendPaused()
        } else {
            send(["type": "error", "id": id, "code": "not-found", "message": "no terminal \(terminal)"])
        }
    }

    private func noThread(_ id: UInt64) {
        send(["type": "error", "id": id, "code": "not-found", "message": "no such Thread"])
    }

    private func sendThreads() {
        if watching { send(["type": "threads", "threads": json(threads.list)]) }
    }

    private func sendPaused() {
        if watching { send(["type": "paused", "paused": json(paused)]) }
    }

    /// Closes a Task's agent, then the shells in its folder, as the server does.
    private func closeWithShells(_ agent: String) {
        let dir = content.terminals.first { $0.id == agent }?.taskDir
        close(agent)
        for shell in content.terminals where shell.isTaskShell && dir != nil && shell.taskDir == dir { close(shell.id) }
    }

    /// A wheel press scrolls a program with `history` to its older lines and back.
    private func wheel(_ channel: UInt32, _ terminal: String, _ bytes: [UInt8]) {
        guard let older = content.history[terminal] else { return }
        let text = String(decoding: bytes, as: UTF8.self)
        let screen = content.screens[terminal, default: ""]
        let redraw: String
        if text.hasPrefix("\u{1b}[<64;") {
            redraw = "\u{1b}[H\u{1b}[2J" + older + screen
        } else if text.hasPrefix("\u{1b}[<65;") {
            redraw = "\u{1b}[H\u{1b}[2J" + screen
        } else {
            return
        }
        let out = Array(redraw.utf8)
        write(Frame.withU64(channel, offsets[channel, default: 0], out))
        offsets[channel, default: 0] += UInt64(out.count)
    }

    /// Codex's copy key, Ctrl+O.
    static let codexCopyKey: UInt8 = 0x0f
    /// What Codex copies in the demo: its last message, in two lines.
    static let codexCopied = "The session now refreshes before it expires.\nセッションは期限の前に更新されます。"

    /// Codex sends its copy as OSC 52 when a viewer is attached (docs/findings/codex-clipboard.md).
    /// The write is not part of the screen: a later attach does not get it again.
    private func copyLastMessage(_ terminal: String) {
        let osc = Array("\u{1b}]52;c;\(Data(Self.codexCopied.utf8).base64EncodedString())\u{07}".utf8)
        for n in channels.filter({ $0.value == terminal }).keys.sorted() {
            write(Frame.withU64(n, offsets[n, default: 0], osc))
            offsets[n, default: 0] += UInt64(osc.count)
        }
    }

    static func isMouseReport(_ bytes: [UInt8]) -> Bool {
        bytes.starts(with: [0x1b, 0x5b, 0x3c]) && (bytes.last == 0x4d || bytes.last == 0x6d)
    }

    /// Input as if the user typed it: the screen and every attached channel show it.
    private func type(_ terminal: String, _ bytes: [UInt8]) {
        content.screens[terminal, default: ""] += String(decoding: bytes, as: UTF8.self)
        for (n, t) in channels where t == terminal {
            write(Frame.withU64(n, offsets[n, default: 0], bytes))
            offsets[n, default: 0] += UInt64(bytes.count)
        }
    }

    /// An armed loop; `previous` keeps its failed checks.
    private func newLoop(_ terminal: String, _ spec: [String: Any], previous: LoopInfo?) -> LoopInfo {
        let now = Int64(Date().timeIntervalSince1970)
        return LoopInfo(
            terminal: terminal, check: spec["check"] as? String ?? "make test",
            maxAttempts: (spec["max_attempts"] as? NSNumber)?.uint32Value ?? 3,
            timeout: (spec["timeout"] as? NSNumber)?.uint64Value ?? 600, state: "armed",
            attempts: previous?.attempts ?? 0, armedAt: now, since: now)
    }

    private func setLoop(_ lp: LoopInfo) {
        loops[lp.terminal] = lp
        if watching { send(["type": "loops", "loops": json(loops.values.sorted { $0.terminal < $1.terminal })]) }
    }

    /// The kind of a Reader request on a terminal with a folder, or nil after an error.
    /// The demo's listed documents and images under `folder`, zipped as the daemon does.
    private func readerFolder(_ id: UInt64, _ asked: String) {
        let folder = asked.hasSuffix("/") ? String(asked.dropLast()) : asked
        let members: [(path: String, data: Data)] = [ReaderKind.docs, .images].flatMap { content.files[$0, default: []] }.compactMap { file in
            let path = file.entry.path
            let inside = folder.isEmpty ? path : path.hasPrefix(folder + "/") ? String(path.dropFirst(folder.count + 1)) : nil
            guard let inside, let data = file.content.text.map({ Data($0.utf8) }) ?? file.content.bytes else { return nil }
            return (path: inside, data: data)
        }
        guard !members.isEmpty else {
            let shown = folder.isEmpty ? "This folder" : folder
            return send(["type": "error", "id": id, "code": "bad-request",
                         "message": "\(shown) has no documents or images the Reader lists"])
        }
        let top = folder.isEmpty ? "app" : ReaderFolder.name(of: folder)
        var parts = StoredZip()
        let zip = members.reduce(into: Data()) { out, m in
            out.append(parts.header(path: top + "/" + m.path, data: m.data))
            out.append(m.data)
        } + parts.end()
        reply(id, ["zip": zip.base64EncodedString()])
    }

    /// HTML documents only for a client that asks, and no plain text, as the host lists them.
    private func listed(_ kind: ReaderKind, html: Bool) -> [ReaderEntry] {
        content.files[kind, default: []].map(\.entry).filter {
            switch OutputKind(path: $0.path) {
            case .html: html
            case .text: kind != .docs
            case .image, .markdown: true
            }
        }
    }

    private func readerKind(_ id: UInt64, _ m: [String: Any]) -> ReaderKind? {
        let t = content.terminals.first { $0.id == m["terminal"] as? String }
        guard t?.taskDir != nil else {
            send(["type": "error", "id": id, "code": "bad-request",
                  "message": "this terminal has no folder: only a Task's agent or a Routine run has a Reader"])
            return nil
        }
        return ReaderKind(rawValue: m["kind"] as? String ?? "")
    }

    private func attach(_ id: UInt64, _ terminal: String, cols: UInt16) {
        guard content.terminals.contains(where: { $0.id == terminal }) else {
            return send(["type": "error", "id": id, "code": "not-found", "message": "no terminal \(terminal)"])
        }
        let n = nextChannel
        nextChannel += 1
        channels[n] = terminal
        reply(id, ["channel": n])
        send(["type": "paint", "channel": n])
        let screen = Array(content.screens[terminal, default: ""].utf8)
        write(Frame.withU64(n, 0, screen))
        offsets[n] = UInt64(screen.count)
    }

    /// An existing place or the first branch is the working place; without one, a folder
    /// named after the title. A `loop` arms the new agent's Task Loop, as the server does.
    private func startTask(_ id: UInt64, _ m: [String: Any]) {
        func refuse(_ message: String) { send(["type": "error", "id": id, "code": "bad-request", "message": message]) }
        func conflict(_ message: String) { send(["type": "error", "id": id, "code": "conflict", "message": message]) }
        let title = (m["title"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return refuse("a Task needs a title") }
        let name = m["workspace"] as? String ?? ""
        guard let workspace = allWorkspaces.first(where: { $0.name == name }) else {
            return refuse("no Workspace \(name)")
        }
        let thread = m["thread"] as? String
        if let thread, threads.record(thread) == nil { return noThread(id) }
        let project = m["project"] as? String
        if let project, !workspace.projects.contains(where: { $0.name == project }) { return refuse("no Project \(project)") }
        let loopSpec = m["loop"] as? [String: Any]
        if let loopSpec, let refusal = loopRefusal(loopSpec, workspace) { return refuse(refusal) }
        let bot = m["bot"] as? String
        if let bot, !BotSpec.isValidName(bot) { return refuse("a Bot's name is 1 to 64 lowercase letters, digits, - or _") }
        let named = m["agent"] as? String
        if let named, AgentKind(rawValue: named) == nil { return refuse("agent must be claude-code or codex") }
        // The Task's own, else its Thread's (ADR 0137).
        let asked = named ?? thread.flatMap { threads.record($0)?.thread.agent }
        let places = m["places"] as? [[String: Any]] ?? []
        let checkout = places.first { $0["kind"] as? String == "checkout" }?["repo"] as? String
        let existing = (places.first { $0["kind"] as? String == "existing" }?["path"] as? String)
            ?? checkout.map { "\(workspace.root)/\($0)" }
        if existing != nil, places.contains(where: { ["folder", "branch"].contains($0["kind"] as? String) }) {
            return refuse("an existing place or a checkout is the working place: it comes without a folder or a branch")
        }
        let firstBranch = places.first { $0["kind"] as? String == "branch" }
        let branch = firstBranch?["branch"] as? String
        let repo = firstBranch?["repo"] as? String ?? checkout
        let dir = existing ?? branch.map { "\(repo ?? "/demo")-\($0)" } ?? "/demo/tasks/\(title)"
        // As the server: another Workspace's Task in the place is refused, not handed over.
        if let running = content.terminals.first(where: { $0.live && $0.isTaskAgent && $0.taskDir == dir }) {
            if let other = running.labels["muxa.workspace"], other != workspace.name {
                return conflict(inUse(branch: branch, dir: dir, workspace: other))
            }
            return reply(id, ["terminal": json(running), "existing": true])
        }
        if let other = paused.first(where: { $0.terminal.taskDir == dir })?.terminal.labels["muxa.workspace"],
           other != workspace.name
        {
            return conflict(inUse(branch: branch, dir: dir, workspace: other))
        }
        var labels = ["muxa.kind": "task", "muxa.role": "agent", "muxa.dir": dir, "muxa.workspace": workspace.name,
                      "muxa.title": title]
        if let branch { labels["muxa.branch"] = branch }
        if let repo { labels["muxa.repo"] = repo }
        if let checkout { labels["muxa.checkout"] = checkout }
        if let bot { labels["muxa.bot"] = bot }
        // Without a choice, an adopted place keeps its paused Task's (ADR 0107).
        let chrome = m["chrome"] as? Bool
            ?? (existing != nil && paused.contains { $0.terminal.taskDir == dir && $0.terminal.chrome })
        if chrome {
            let claude = asked.map { $0 == AgentKind.claude.id } ?? workspace.takesChrome
            guard bot != nil || claude else { return refuse(Self.chromeRefusal) }
            labels[Terminal.chromeLabel] = "on"
        }
        let settingsWorkspace = content.settings.workspaces.first { $0.name == workspace.name }
        let command = settingsWorkspace?.agent.command ?? workspace.agent
        let primary = AgentKind.of(command: command) ?? .claude
        let botUsesPrimary = settingsWorkspace?.claudeConnectors != true
        var program = bot == nil || botUsesPrimary ? primary.id : AgentKind.claude.id
        if let asked, asked != program {
            if bot != nil { return refuse("a talk with a Bot runs on its Workspace's agent; start it without another agent") }
            if let why = agents(of: workspace).first(where: { $0.agent == asked })?.why { return refuse(why) }
            program = asked
        }
        if !chrome, existing == nil, checkout == nil, asked == nil,
           let pick = fallback(workspace.name, bot: bot), pick.primary.id == program
        {
            program = pick.target.id
            labels[Terminal.fallbackLabel] = String(Int(pick.primaryFullUntil.timeIntervalSince1970))
            labels["muxa.subscription"] = pick.login
        }
        labels[Terminal.agentLabel] = program
        // Every agent gets all the Workspace's connections and the servers that
        // are on (ADR 0075, 0117); `connections` and `mcp` in the request are ignored.
        let connections = workspace.connections.map(\.name)
        if !connections.isEmpty { labels["muxa.connections"] = jsonText(connections) }
        let off = mcpOff(workspace.name)
        let servers = workspace.mcp.map(\.name).filter { !off.contains($0) }
        if !servers.isEmpty { labels["muxa.mcp"] = jsonText(servers) }
        let t = Terminal(
            id: newTerminalID(), name: title, live: true,
            status: TerminalStatus(state: "working", app: program),
            labels: labels, cols: 80, rows: 24, stateSinceMs: TaskOrder.nowMs())
        content.terminals.append(t)
        content.screens[t.id] = "Starting the agent for \(title)…\r\n"
        if let loopSpec { setLoop(newLoop(t.id, loopSpec, previous: nil)) }
        reply(id, ["terminal": json(t), "existing": false])
        if watching { send(["type": "changed", "terminal": json(t)]) }
        // An agent in a paused Task's working place ends the pause (ADR 0104).
        if let record = paused.first(where: { $0.terminal.taskDir == dir }) { endPause(record.id, movingTo: t.id) }
        if bot == nil {
            let read = places.first { $0["kind"] as? String == "read" }?["repo"] as? String
            threads.start(t, in: thread, goal: m["goal"] as? String, project: project ?? workspace.project(of: repo ?? read)?.name,
                          agent: named)
            sendThreads()
        }
    }

    /// The plan's one open item (ADR 0125).
    private func showPlan(_ thread: String) {
        guard let t = threads.record(thread)?.thread, let plan = t.plan else { return }
        endPlanItems(thread)
        var item = InboxItem(
            id: "d\(nextItem)", kind: .decide, title: "Approve the plan: \(t.title)",
            note: plan.summary, workspace: t.workspace, due: nil,
            created: Int64(Date.now.timeIntervalSince1970), source: "task", terminal: nil)
        item.thread = thread
        nextItem += 1
        inbox.items.insert(item, at: 0)
        inbox.revision += 1
        if watching { send(["type": "inbox", "inbox": inbox.wireObject]) }
    }

    private func endPlanItems(_ thread: String) { endItems { $0.thread == thread } }

    private func endItems(where ends: (InboxItem) -> Bool) {
        let old = inbox.items.filter(ends)
        guard !old.isEmpty else { return }
        inbox.items.removeAll(where: ends)
        inbox.done.insert(contentsOf: old, at: 0)
        inbox.revision += 1
        if watching { send(["type": "inbox", "inbox": inbox.wireObject]) }
    }

    /// Starts the first step; the demo's agents never finish it.
    private func approvePlan(_ id: UInt64, _ m: [String: Any]) {
        let thread = m["thread"] as? String ?? ""
        guard let found = threads.record(thread)?.thread, let plan = found.plan else { return noThread(id) }
        guard plan.isProposed, plan.revision == m["revision"] as? Int, let step = plan.steps.first else {
            return send(["type": "error", "id": id, "code": "conflict", "message": "the plan changed meanwhile; read it again"])
        }
        // The step's agent, else its Thread's (ADR 0137).
        let kind = (step.agent ?? found.agent).flatMap(AgentKind.init(rawValue:)) ?? .claude
        let labels = ["muxa.kind": "task", "muxa.role": "agent", "muxa.dir": "/demo/\(nextTerminal)", "muxa.workspace": found.workspace ?? "",
                      "muxa.title": step.title, "muxa.repo": step.place.repo ?? "", "muxa.branch": step.place.branch ?? "",
                      Terminal.agentLabel: kind.id]
        let t = Terminal(id: newTerminalID(), name: step.title, live: true, status: TerminalStatus(state: "working", app: kind.command),
                         labels: labels, cols: 80, rows: 24, stateSinceMs: TaskOrder.nowMs())
        content.terminals.append(t)
        content.screens[t.id] = "Starting the agent for \(step.title)…\r\n"
        threads.start(t, in: thread, goal: step.goal, byBot: true)
        threads.editPlan(thread) {
            $0.state = "active"
            $0.steps[0].state = "working"
            $0.steps[0].terminal = t.id
        }
        threads.note(thread, "plan-approved", "")
        endPlanItems(thread)
        reply(id, [:])
        if watching { send(["type": "changed", "terminal": json(t)]) }
        sendThreads()
    }

    /// The host looks for the place; the demo finds it at once (ADR 0128).
    private func fileMessage(_ id: UInt64, _ m: [String: Any]) {
        let text = (m["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let images = m["images"] as? [String] ?? []
        guard !text.isEmpty || !images.isEmpty else {
            return send(["type": "error", "id": id, "code": "bad-request", "message": "the message is empty"])
        }
        let filing = filings.add(text, images: images)
        if let place = DemoFilings.place(of: text, in: allWorkspaces) {
            return messageWorkspaceBot(id, ["workspace": place.workspace, "project": place.project as Any, "text": text, "images": images], filing: filing.id)
        }
        let asks = filings.edit(filing.id) {
            $0.state = "choose"
            $0.choices = allWorkspaces.prefix(3).map { FilingPlace(workspace: $0.name) }
        }
        reply(id, ["filing": json(asks)])
        sendFilings()
    }

    private func sendFilings() {
        if watching { send(["type": "filings", "filings": json(filings.list)]) }
    }

    private func noFiling(_ id: UInt64) {
        send(["type": "error", "id": id, "code": "not-found", "message": "no such message"])
    }

    private func messageWorkspaceBot(_ id: UInt64, _ m: [String: Any], answersItem: Bool = false, filing: String? = nil) {
        func refuse(_ message: String) { send(["type": "error", "id": id, "code": "bad-request", "message": message]) }
        let images = m["images"] as? [String] ?? []
        guard images.allSatisfy(keptImages.contains) else { return refuse("an image is no longer on the host; add it again") }
        let text = MessageImages.message((m["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                                         paths: images.map { ".muxa/uploads/\($0)" })
        guard !text.isEmpty else { return refuse("the message is empty") }
        guard let workspace = allWorkspaces.first(where: { $0.name == m["workspace"] as? String }) else {
            return refuse("no such Workspace")
        }
        let picked = m["thread"] as? String
        if let picked, threads.record(picked) == nil { return noThread(id) }
        // The demo's Bot reads the agent from the user's words (ADR 0137).
        let codex = text.lowercased().contains("codex") ? AgentKind.codex.id : nil
        func agent(_ title: String, _ dir: String, _ more: [String: String]) -> Terminal {
            let labels = ["muxa.kind": "task", "muxa.role": "agent", "muxa.dir": dir, "muxa.workspace": workspace.name,
                          "muxa.title": title, Terminal.agentLabel: AgentKind.claude.id].merging(more) { $1 }
            let app = AgentKind(rawValue: labels[Terminal.agentLabel] ?? "")?.command
            let t = Terminal(id: newTerminalID(), name: title, live: true, status: TerminalStatus(state: "working", app: app),
                             labels: labels, cols: 80, rows: 24, stateSinceMs: TaskOrder.nowMs())
            content.terminals.append(t)
            content.screens[t.id] = "Starting the agent for \(title)…\r\n"
            return t
        }
        let bot = content.terminals.first { $0.live && $0.isWorkspaceBot && $0.labels["muxa.workspace"] == workspace.name }
            ?? agent("Workspace Bot", "/demo/tasks/workspace-bot", ["muxa.bot": WorkspaceBot.name])
        let project = (m["project"] as? String) ?? workspace.project(of: workspace.repos.first)?.name
        if let filing {
            let place = FilingPlace(workspace: workspace.name, project: m["project"] as? String)
            let sent = filings.edit(filing) { $0.state = "sent"; $0.place = place; $0.terminal = bot.id; $0.choices = [] }
            reply(id, ["filing": json(sent)])
            sendFilings()
        } else if !answersItem {
            reply(id, ["terminal": json(bot)])
        }
        // An item's answer gets the Inbox, once the Bot changed it.
        defer { if answersItem { reply(id, ["inbox": inbox.wireObject]) } }
        if let picked { threads.note(picked, "message", text) }
        let writtenIn = m["project"] as? String
        if content.botThinks > .zero, !answersItem {
            return think(about: text, bot.id, workspace.name, project: writtenIn, thread: picked)
        }

        let now = Int64(Date.now.timeIntervalSince1970)
        let answer: String
        let open = picked.flatMap { threads.record($0) }?.thread.tasks.last { t in
            !t.isClosed && content.terminals.contains { $0.id == t.terminal && $0.live }
        }
        if let picked, let plan = threads.record(picked)?.thread.plan, plan.isProposed {
            threads.editPlan(picked) { $0.revision += 1; $0.summary = "Changed as you asked: \(text)" }
            showPlan(picked)
            workspaceBot.acted(workspace.name, WorkspaceBotAction(at: now, kind: "plan", title: DemoWorkspaceBot.title(text), thread: picked))
            answer = "I changed the plan. Approve it in the Inbox."
        } else if picked == nil, text.lowercased().contains("plan") {
            let title = DemoWorkspaceBot.title(text)
            let thread = threads.propose(title, workspace: workspace.name, repo: workspace.repos.first ?? "app", goal: text,
                                         project: project, agent: codex)
            threads.note(thread, "message", text)
            showPlan(thread)
            workspaceBot.acted(workspace.name, WorkspaceBotAction(at: now, kind: "plan", title: title, thread: thread))
            answer = "I split this into two steps. They start when you approve the plan in the Inbox."
        } else if let open {
            type(open.terminal, Array((text + "\r\n").utf8))
            threads.said(open.terminal, "bot-reply", text)
            workspaceBot.acted(workspace.name, WorkspaceBotAction(
                at: now, kind: "reply", title: open.title, thread: picked, terminal: open.terminal))
            answer = "I asked the agent of “\(open.title)” to do that."
        } else {
            let title = DemoWorkspaceBot.title(text)
            let repo = workspace.repos.first ?? "app"
            let on = codex ?? picked.flatMap { threads.record($0)?.thread.agent } ?? AgentKind.claude.id
            let t = agent(title, "/demo/\(repo)-\(nextTerminal)",
                          ["muxa.repo": repo, "muxa.branch": "bot/\(nextTerminal)", Terminal.agentLabel: on])
            threads.start(t, in: picked, goal: text, byBot: true, project: project, agent: codex)
            let thread = threads.thread(of: t.id)
            if picked == nil, let thread { threads.note(thread, "message", text) }
            workspaceBot.acted(workspace.name, WorkspaceBotAction(
                at: now, kind: "start-task", title: title, thread: thread, terminal: t.id))
            if watching { send(["type": "changed", "terminal": json(t)]) }
            answer = "I started a Task for this in \(repo). It asks for your review in the Inbox when it is ready."
        }
        say(bot.id, [workspaceBot.entry("user", text), workspaceBot.entry("assistant", answer)])
        if let at = content.terminals.firstIndex(where: { $0.id == bot.id }) {
            content.terminals[at].status = TerminalStatus(state: "done", app: "claude")
            if watching { send(["type": "changed", "terminal": json(content.terminals[at])]) }
        }
        workspaceBot.talk(workspace.name, project: writtenIn, thread: picked, state: .unread)
        sendBots()
        sendThreads()
    }

    private func sendBots() {
        if watching { send(["type": "workspace-bots", "bots": json(workspaceBot.bots)]) }
    }

    /// A Bot that takes its time (`botThinks`), one message after the other.
    private func think(about text: String, _ bot: String, _ workspace: String, project: String?, thread: String?) {
        func show(_ state: BotTalk.State, _ status: String) {
            workspaceBot.talk(workspace, project: project, thread: thread, state: state)
            sendBots()
            guard let at = content.terminals.firstIndex(where: { $0.id == bot }) else { return }
            content.terminals[at].status = TerminalStatus(state: status, app: "claude")
            if watching { send(["type": "changed", "terminal": json(content.terminals[at])]) }
        }
        let before = botTurn
        show(before == nil ? .working : .queued, "working")
        let time = content.botThinks
        botTurn = Task {
            await before?.value
            show(.working, "working")
            try? await Task.sleep(for: time)
            guard !Task.isCancelled else { return }
            say(bot, [workspaceBot.entry("user", text), workspaceBot.entry("assistant", "Two letters and the checklist are left.")])
            show(.unread, "done")
        }
    }

    /// Adds `entries` to the terminal's conversation, also where it is open.
    /// One reply that grows, with an image in it.
    private func writeSlowly(_ terminal: String, _ entry: String, _ pause: Duration) async {
        var lines: [String] = []
        for n in 1...DemoContent.slowLines {
            try? await Task.sleep(for: pause)
            lines.append(n == 5 ? "![Layout A with your change](Output/board.png)" : "Step \(n) of \(DemoContent.slowLines) is done.")
            say(terminal, [ChatEntry(id: entry, kind: "assistant", text: lines.joined(separator: "\n\n"))])
        }
    }

    private func say(_ terminal: String, _ entries: [ChatEntry]) {
        let before = content.chats[terminal]?.entries ?? []
        content.chats[terminal] = ChatUpdate(reset: true, entries: ChatUpdate(entries: entries).applied(to: before))
        for (n, t) in chatOf where t == terminal {
            send(["type": "chat", "chat": n, "update": json(ChatUpdate(entries: entries))])
        }
    }

    /// The Codex login a new Task of `workspace` falls back to, by the host's
    /// rule (ADR 0113); a talk only where its Bots may run on Codex (ADR 0114).
    private func fallback(_ workspace: String, bot: String?) -> AgentFallback.Pick? {
        guard let ws = content.settings.workspaces.first(where: { $0.name == workspace }) else { return nil }
        if bot != nil, ws.claudeConnectors { return nil }
        return AgentFallback.pick(for: ws, in: content.settings, usage: content.subscriptions)
    }

    private func inUse(branch: String?, dir: String, workspace: String) -> String {
        let place = branch.map { "The branch \($0)" } ?? "The folder \(dir)"
        return "\(place) is in use by a Task in the Workspace \(workspace). Pick another branch, or open that Task."
    }

    /// `ws` with its live Task agents under every connection and MCP server,
    /// as the server answers `workspaces` (ADR 0075).
    private func withTasks(_ ws: Workspace) -> Workspace {
        let agents = content.terminals
            .filter { $0.live && $0.isTaskAgent && $0.labels["muxa.workspace"] == ws.name }
            .map(\.id)
        var out = ws
        let off = mcpOff(ws.name)
        out.mcp.removeAll { off.contains($0.name) }
        for i in out.connections.indices { out.connections[i].usedBy.tasks = agents }
        for i in out.mcp.indices { out.mcp[i].usedBy.tasks = agents }
        return out
    }

    /// The servers Settings turned off: the server lists only what agents get.
    private func mcpOff(_ workspace: String) -> Set<String> {
        let ws = content.settings.workspaces.first { $0.name == workspace }
        return Set((ws?.mcp ?? []).filter { !$0.enabled }.map(\.name))
    }

    private func jsonText(_ names: [String]) -> String {
        (try? JSONEncoder().encode(names)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
    }

    /// Why the Workspace refuses this loop, or nil.
    private func loopRefusal(_ spec: [String: Any], _ workspace: Workspace) -> String? {
        guard let checks = workspace.loop?.checks else { return "\(workspace.name) runs no Task Loops" }
        let check = spec["check"] as? String
        switch checks {
        case .any:
            return check?.isEmpty == false ? nil : "name the check: \(workspace.name) allows any"
        case .list(let list):
            if let check { return list.contains(check) ? nil : "\(workspace.name) does not allow the check \(check)" }
            return list.count == 1 ? nil : "name the check: \(workspace.name) allows several"
        }
    }

    /// A terminal id not used yet, also after a Task closed, nor by a paused Task.
    private func newTerminalID() -> String {
        func used(_ id: String) -> Bool { content.terminals.contains { $0.id == id } || paused.contains { $0.id == id } }
        while used("t\(nextTerminal)") { nextTerminal += 1 }
        defer { nextTerminal += 1 }
        return "t\(nextTerminal)"
    }

    /// Applies an Inbox change; `false` means the item was not found.
    private func change(_ id: UInt64, _ f: (inout Inbox) -> Bool) {
        guard f(&inbox) else {
            return send(["type": "error", "id": id, "code": "not-found", "message": "no such item"])
        }
        inbox.revision += 1
        reply(id, ["inbox": inbox.wireObject])
        if watching { send(["type": "inbox", "inbox": inbox.wireObject]) }
    }

    private func change(_ id: UInt64, _ f: (inout Inbox) -> Void) {
        change(id) { (inbox: inout Inbox) -> Bool in
            f(&inbox)
            return true
        }
    }

    private func capture(_ text: String, today: String) -> Capture {
        var words = text.split(separator: " ").map(String.init)
        var kind = ItemKind.todo
        if let first = words.first?.lowercased(), let k = ["reply": ItemKind.reply, "read": .read, "decide": .decide][first] {
            kind = k
            words.removeFirst()
        }
        var due: String?
        if let at = words.firstIndex(where: { $0.lowercased() == "due" }), at + 1 < words.count {
            due = day(words[at + 1].lowercased(), today: today)
            if due != nil { words.removeSubrange(at...at + 1) }
        }
        var workspace: String?
        words.removeAll { w in
            guard workspace == nil, w.hasPrefix("#"),
                  let ws = content.workspaces.first(where: { $0.lowercased() == w.dropFirst().lowercased() })
            else { return false }
            workspace = ws
            return true
        }
        return Capture(kind: kind, title: words.joined(separator: " "), workspace: workspace, due: due)
    }

    private func day(_ word: String, today: String) -> String? {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        switch word {
        case "today": return today
        case "tomorrow":
            return f.date(from: today).flatMap { Calendar(identifier: .gregorian).date(byAdding: .day, value: 1, to: $0) }.map(f.string)
        default: return f.date(from: word) != nil ? word : nil
        }
    }

    private func reply(_ id: UInt64, _ fields: [String: Any]) {
        send(fields.merging(["type": "reply", "id": id]) { a, _ in a })
    }

    private func send(_ msg: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: msg) else { return }
        write(Frame.control(data))
    }

    private func write(_ frame: Frame) {
        out.yield(Data(frame.encode()))
    }

    /// The settings types spell out their wire keys.
    private func plain<T: Encodable>(_ value: T) -> Any {
        guard let data = try? Coding.plainEncoder.encode(value) else { return NSNull() }
        return (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) ?? NSNull()
    }

    private func json<T: Encodable>(_ value: T) -> Any {
        let e = JSONEncoder()
        e.keyEncodingStrategy = .convertToSnakeCase
        guard let data = try? e.encode(value) else { return NSNull() }
        return (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) ?? NSNull()
    }
}
