import Foundation
import MuxaV2

/// Requests, each sent to the host its id came from (ADR 0109). Views pass
/// qualified ids; the host gets its own.
extension NextModel {
    // MARK: Running a request

    /// Runs `body` on the host of `key` (the host in scope when nil).
    func run(_ key: HostRef?, _ body: (HostConnection, V2Client) async throws -> Void) async {
        guard let c = key.flatMap({ connections[$0] }) ?? scope, let client = c.client else {
            requestError = "Not connected."
            return
        }
        do {
            requestError = nil
            try await body(c, client)
        } catch V2Error.refused(let code, _) where code == "backend" && c.engineMissing {
            requestError = Self.engineMissingNotice
        } catch {
            requestError = Self.describe(error)
        }
    }

    static let engineMissingNotice = "The host has no terminal engine yet. Get started on the Inbox shows how to install it."

    /// Runs `body` on the host of the qualified `id`, with the host's own id.
    func run(on id: String, _ body: (HostConnection, V2Client, String) async throws -> Void) async {
        guard let (c, raw) = resolve(id) else {
            requestError = "Not connected."
            return
        }
        await run(c.key) { c, client in try await body(c, client, raw) }
    }

    // MARK: Inbox

    /// Runs an Inbox request on the host of its item; the reply replaces that
    /// host's Inbox. Capture goes to the host in scope; Delete Older to every
    /// host; a move counts in the merged list (`moveItem`).
    func inbox(_ r: V2Request) async {
        switch r {
        case .inboxDeleteOlder, .inboxDeleteCategory:
            for c in shown where c.isConnected {
                await run(c.key) { c, client in c.inbox = try await client.inbox(r) }
            }
        case .inboxAdd:
            await run(nil) { c, client in c.inbox = try await client.inbox(r) }
        case let .inboxMove(item, index):
            await moveItem(item, to: index)
        case .inboxLater(let item):
            // Later moves the item to the bottom of this device's order too.
            if let key = stable(item) { inboxOrder = inbox.items.compactMap { stable($0.id) }.filter { $0 != key } + [key] }
            await run(on: item) { c, client, raw in c.inbox = try await client.inbox(.inboxLater(item: raw)) }
        default:
            guard let (item, rewrite) = Self.itemOf(r) else {
                return await run(nil) { c, client in c.inbox = try await client.inbox(r) }
            }
            await run(on: item) { c, client, raw in c.inbox = try await client.inbox(rewrite(raw)) }
        }
    }

    /// The item an Inbox request names, and the request with another id.
    private static func itemOf(_ r: V2Request) -> (String, (String) -> V2Request)? {
        switch r {
        case .inboxDone(let i): (i, { .inboxDone(item: $0) })
        case .inboxReopen(let i): (i, { .inboxReopen(item: $0) })
        case .inboxDelete(let i): (i, { .inboxDelete(item: $0) })
        case .inboxProtect(let i): (i, { .inboxProtect(item: $0) })
        case .inboxUnprotect(let i): (i, { .inboxUnprotect(item: $0) })
        case .inboxRetry(let i): (i, { .inboxRetry(item: $0) })
        case .inboxApply(let i): (i, { .inboxApply(item: $0) })
        case let .inboxSuggestion(i, accept): (i, { .inboxSuggestion(item: $0, accept: accept) })
        case let .inboxApprove(i, worktree): (i, { .inboxApprove(item: $0, worktree: worktree) })
        case let .inboxRequestChanges(i, comment, images): (i, { .inboxRequestChanges(item: $0, comment: comment, images: images) })
        default: nil
        }
    }

    /// Moves an item to `index` of the merged list. The device keeps the new
    /// order; the item's host moves it too, among its own items.
    func moveItem(_ id: String, to index: Int) async {
        var order = inbox.items
        guard let from = order.firstIndex(where: { $0.id == id }) else { return }
        let moved = order.remove(at: from)
        order.insert(moved, at: min(max(index, 0), order.count))
        inboxOrder = order.compactMap { stable($0.id) }
        guard let host = hostRef(of: id) else { return }
        let own = order.filter { hostRef(of: $0.id) == host }
        guard let at = own.firstIndex(where: { $0.id == id }) else { return }
        await run(on: id) { c, client, raw in c.inbox = try await client.inbox(.inboxMove(item: raw, index: at)) }
    }

    /// Closes the Review item's Task. A worktree that holds work stops it:
    /// the server's message comes back, for the user to confirm `force`.
    func approve(_ item: String, force: Bool = false) async -> String? {
        var wouldLoseWork: String?
        await run(on: item) { c, client, raw in
            do {
                c.inbox = try await client.inbox(.inboxApprove(item: raw, worktree: force ? .force : nil))
            } catch V2Error.refused(let code, let message) where code == "would-lose-work" {
                wouldLoseWork = message
            }
        }
        return wouldLoseWork
    }

    /// Closes a Task from Focus, without its item (ADR 0079). Like `approve`,
    /// a worktree that holds work stops it and the message comes back.
    func closeTask(_ terminal: String, force: Bool = false) async -> String? {
        var wouldLoseWork: String?
        await run(on: terminal) { c, client, raw in
            do {
                c.inbox = try await client.inbox(.closeTask(terminal: raw, worktree: force ? .force : nil))
                c.paused.removeAll { $0.id == raw }
            } catch V2Error.refused(let code, let message) where code == "would-lose-work" {
                wouldLoseWork = message
            }
        }
        return wouldLoseWork
    }

    // MARK: Task order

    /// The user opened a Task: Recent shows it at once, and the host tells
    /// every other device (ADR 0106). An older host refuses the request; the
    /// local time still orders this device's Recent.
    func opened(_ id: String) {
        guard let (c, raw) = resolve(id) else { return }
        let now = TaskOrder.nowMs()
        if let at = c.terminals.firstIndex(where: { $0.id == raw }) {
            guard c.terminals[at].isTaskAgent else { return }
            c.terminals[at].openedMs = now
        } else if let at = c.paused.firstIndex(where: { $0.id == raw }) {
            c.paused[at].terminal.openedMs = now
        } else {
            return
        }
        guard let client = c.client else { return }
        Task {
            do {
                try await client.opened(raw)
            } catch {
                // Not an error to show: only the other devices miss this open.
                return
            }
        }
    }

    // MARK: Paused Tasks

    /// Pauses the Task of the agent `terminal` (ADR 0104). The record is kept
    /// at once, so an open Task shows its Paused view instead of closing.
    @discardableResult
    func pauseTask(_ terminal: String) async -> Bool {
        var done = false
        await run(on: terminal) { c, client, raw in
            let p = try await client.pauseTask(raw)
            if !c.paused.contains(where: { $0.id == p.id }) { c.paused.append(p) }
            c.terminals.removeAll { $0.id == raw }
            done = true
        }
        return done
    }

    /// Runs a paused Task's agent again; its new terminal, kept at once so the
    /// Task can open on it.
    func resumePaused(_ p: Paused) async -> Terminal? {
        var started: Terminal?
        await run(on: p.id) { c, client, raw in
            let (t, _) = try await client.resumeTask(raw)
            c.paused.removeAll { $0.id == raw }
            Self.keep(t, in: c)
            started = self.qualify(t, c)
        }
        return started
    }

    /// Runs the Task's agent again with Claude in Chrome turned the other
    /// way, keeping its conversation (ADR 0107); its new terminal.
    func restartTask(_ agent: Terminal) async -> Terminal? {
        var started: Terminal?
        await run(on: agent.id) { c, client, raw in
            let (t, _) = try await client.restartTask(raw, chrome: !agent.chrome)
            c.terminals.removeAll { $0.id == raw }
            Self.keep(t, in: c)
            started = self.qualify(t, c)
        }
        return started
    }

    /// A live Task whose agent is Claude Code: a talk, an agent that says so,
    /// the one the host started (ADR 0137), else the Workspace's.
    func takesChrome(_ t: Terminal) -> Bool {
        guard t.isTaskAgent, t.live else { return false }
        if t.bot != nil || t.status?.app == "claude-code" { return true }
        if let agent = t.agentProgram { return agent == AgentKind.claude.id }
        return workspaceList(hostRef(of: t.id)).first { $0.name == t.labels["muxa.workspace"] }?.takesChrome == true
    }

    // MARK: Uploads

    /// Copies a file into the Task's working place (ADR 0081), then types its
    /// path into `terminal`, without Enter, for the user to send on.
    func upload(_ data: Data, name: String, to terminal: String) async {
        if let path = await uploadFile(data, name: name, to: terminal) { await send(Self.typed(path) + " ", to: terminal) }
    }

    /// Copies a file into the Task's folder and types nothing; nil when it did not go, with `requestError` set.
    func uploadFile(_ data: Data, name: String, to terminal: String) async -> String? {
        guard fitsUpload(data, name: name) else { return nil }
        var path: String?
        await run(on: terminal) { _, client, raw in path = try await client.upload(data, name: name, to: raw) }
        return path
    }

    /// False for a file the host would refuse, with `requestError` set.
    func fitsUpload(_ data: Data, name: String) -> Bool {
        if data.count <= V2Client.maxUpload { return true }
        requestError = "\(name) is larger than \(V2Client.maxUpload / 1024 / 1024) MB."
        return false
    }

    /// A path a shell and an agent both read as one word.
    static func typed(_ path: String) -> String {
        let plain = path.allSatisfy { $0.isLetter || $0.isNumber || "._-/".contains($0) }
        return plain ? path : "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    // MARK: Task shells

    /// A new shell beside the Task's agent, kept at once so Focus shows it.
    func startShell(beside agent: String) async -> Terminal? {
        var started: Terminal?
        await run(on: agent) { c, client, raw in
            let t = try await client.taskShell(raw)
            if !c.terminals.contains(where: { $0.id == t.id }) { c.terminals.append(t) }
            started = self.qualify(t, c)
        }
        return started
    }

    /// The login terminal of a subscription (ADR 0103 §7) on the host in
    /// scope, kept at once so Focus shows it.
    func startLogin(_ subscription: String) async -> Terminal? {
        var started: Terminal?
        await run(nil) { c, client in
            let (t, _) = try await client.loginStart(subscription)
            Self.keep(t, in: c)
            started = self.qualify(t, c)
        }
        return started
    }

    func closeShell(_ terminal: String) async {
        await run(on: terminal) { c, client, raw in
            try await client.closeTerminal(raw)
            c.terminals.removeAll { $0.id == raw }
        }
    }

    // MARK: Start Task

    /// The Workspaces of `key`'s host, read again.
    func workspaces(on key: HostRef?) async throws -> [Workspace] {
        guard let c = key.flatMap({ connections[$0] }) ?? scope else { throw V2Error.lost("not connected") }
        return try await c.connected().workspaces()
    }

    /// Reads every host's Workspaces again: a repo's branch may have moved.
    func refreshWorkspaces() async {
        for c in shown where c.isConnected {
            await run(c.key) { c, client in c.workspaceList = try await client.workspaces() }
        }
    }

    /// Starts the agent in the repo's own checkout (ADR 0077) on `host`; when
    /// one runs there already, the server returns it.
    func startCheckout(workspace: Workspace, repo: String, on host: HostRef?) async -> Terminal? {
        let title = [repo, workspace.branches[repo]].compactMap { $0 }.joined(separator: " ")
        var started: Terminal?
        await run(host) { _, _ in
            started = try await self.startTask(TaskRequest(
                workspace: workspace.name, title: title, places: [.checkout(repo: repo)], plan: false, host: host))
        }
        return started
    }

    /// Starts a Task on its host and keeps its agent terminal, so Focus can show it at once.
    func startTask(_ request: TaskRequest) async throws -> Terminal {
        guard let c = request.host.flatMap({ connections[$0] }) ?? scope else { throw V2Error.lost("not connected") }
        let (t, _) = try await c.connected().startTask(
            workspace: request.workspace, title: request.title, goal: request.goal, places: request.places,
            plan: request.plan, loop: request.loop, bot: request.bot, chrome: request.chrome ? true : nil,
            agent: request.agent, thread: request.thread.flatMap(resolve)?.1, project: request.project)
        Self.keep(t, in: c)
        if request.bot == nil { lastStartHost = c.key }
        return qualify(t, c)
    }

    /// Starts a talk with a Bot of `workspace` on `host` (the host in scope
    /// when nil), or with one to set up (ADR 0083).
    func startTalk(workspace: String, bot: String, title: String, goal: String? = nil, on host: HostRef?) async -> Terminal? {
        var started: Terminal?
        let host = host ?? scope?.key
        await run(host) { _, _ in
            started = try await self.startTask(TaskRequest(
                workspace: workspace, title: title, goal: goal, places: [], plan: false, bot: bot, host: host))
        }
        return started
    }

    /// Applies a Bot's proposed settings (ADR 0083). Loaded settings are read
    /// again: the host changed them, or they changed since the proposal.
    /// True when the host refused it as `conflict`; `requestError` has its words.
    @discardableResult
    func applyProposal(_ item: InboxItem) async -> Bool {
        var stale = false
        var settings: SettingsModel?
        await run(on: item.id) { c, client, raw in
            settings = c.settings
            do {
                c.inbox = try await client.inbox(.inboxApply(item: raw))
            } catch V2Error.refused(let code, let message) where code == "conflict" {
                stale = true
                throw V2Error.refused(code: code, message: message)
            }
        }
        if let settings, settings.settings != nil { await settings.load() }
        return stale
    }

    /// Resume Task: starts the agent in the item's place, then marks the item Done.
    /// The agent's terminal comes back once it started, even when Done failed.
    func resumeTask(_ item: InboxItem) async -> Terminal? {
        guard let place = item.place else { return nil }
        var started: Terminal?
        await run(on: item.id) { c, client, raw in
            started = try await self.startTask(TaskRequest(
                workspace: place.workspace, title: item.resumeTitle, places: [.existing(path: place.path)], plan: false,
                host: c.key))
            c.inbox = try await client.inbox(.inboxDone(item: raw))
        }
        return started
    }

    func parseCapture(_ text: String) async -> Capture? {
        var parsed: Capture?
        await run(nil) { _, client in parsed = try await client.parseCapture(text, today: Self.today()) }
        return parsed
    }

    // MARK: Routines (on their own host; the host in scope when nil)

    func runRoutine(_ r: Routine, on host: HostRef?) async {
        await run(host) { c, client in
            try await client.runRoutine(workspace: r.workspace, name: r.name)
            (c.routines, c.routineProblems, c.routinesOff) = try await client.routines()
        }
    }

    func refreshRoutines(on host: HostRef?) async {
        await run(host) { c, client in (c.routines, c.routineProblems, c.routinesOff) = try await client.routines() }
    }

    /// Opens the Routines gate of `workspace` on `host` at the current
    /// settings revision, keeping its direct writes as they are.
    func turnOnRoutines(in workspace: String, on host: HostRef?) async {
        let settings = settings(on: host)
        if settings.settings == nil { await settings.load() }
        guard let w = settings.workspace(workspace) else {
            requestError = settings.loadError ?? "\(workspace) is not in the settings any more."
            return
        }
        let failure = await settings.save([.routinesGate(workspace: workspace, enabled: true, directWrites: w.directWrites)])
        await refreshRoutines(on: host)
        if let failure { requestError = failure }
    }

    // MARK: Host resources

    /// A view shows a host's resources (the host in scope when nil); call
    /// `unwatchHost` with the same host when it goes.
    func watchHost(_ key: HostRef? = nil) {
        (key.flatMap { connections[$0] } ?? scope)?.watch()
    }

    func unwatchHost(_ key: HostRef? = nil) {
        (key.flatMap { connections[$0] } ?? scope)?.unwatch()
    }

    /// The disk use of Task places and leftovers on the host in scope; nil
    /// after an error, shown in `requestError`.
    func scanDisk() async -> [DiskRow]? {
        var rows: [DiskRow]?
        await run(nil) { _, client in rows = try await client.disk() }
        return rows
    }

    // MARK: Chat

    /// Follows the conversation of a Task's agent; it stays in `chats` until `closeChat`.
    func openChat(_ terminal: String) async -> UInt32? {
        var opened: UInt32?
        await run(on: terminal) { c, client, raw in
            opened = self.show(try await client.chatOpen(raw), c)
        }
        return opened
    }

    /// As `openChat`, for an agent that may have just started: its session
    /// shows up some seconds after the terminal, so "no agent here" is tried
    /// again each second for up to `seconds` before it is an error.
    func openChatWhenReady(_ terminal: String, seconds: Int = 20) async -> UInt32? {
        for _ in 1..<max(seconds, 1) {
            guard let (c, raw) = resolve(terminal), let client = c.client else { break }
            do {
                return show(try await client.chatOpen(raw), c)
            } catch V2Error.refused(_, let message) where message.contains("no Claude Code or Codex runs") {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return nil }
            } catch {
                break
            }
        }
        // The user left: no second try, and no error on the next page.
        if Task.isCancelled { return nil }
        return await openChat(terminal)
    }

    private func show(_ opened: OpenedChat, _ c: HostConnection) -> UInt32 {
        let n = opened.chat
        c.chats[n] = opened.update.applied(to: [])
        c.chatPrompts[n] = opened.update.prompt
        if opened.images { c.chatsWithImages.insert(n) }
        return chatHandles.make(c.key, n)
    }

    /// An image that the conversation names (ADR 0151). The error is the image's, not the page's.
    func chatImage(_ handle: UInt32?, path: String) async -> Result<ReaderContent, ReaderFolderError> {
        guard let (key, n) = handle.flatMap({ chatHandles.raw($0) }), let c = connections[key], let client = c.client else {
            return .failure(ReaderFolderError(message: "Not connected."))
        }
        guard c.chatsWithImages.contains(n) else {
            return .failure(ReaderFolderError(message: "Update muxa on the host to see images in Chat."))
        }
        do {
            return .success(try await client.chatImage(n, path: path))
        } catch {
            return .failure(ReaderFolderError(message: Self.describe(error)))
        }
    }

    func closeChat(_ handle: UInt32) async {
        guard let (key, n) = chatHandles.raw(handle), let c = connections[key] else { return }
        chatHandles.remove(handle)
        let open = c.chats.removeValue(forKey: n) != nil
        c.chatPrompts[n] = nil
        c.chatEnded[n] = nil
        c.chatsWithImages.remove(n)
        if open { try? await c.client?.chatClose(n) }
    }

    /// Types `text` into the terminal through the channel Focus shows it on.
    /// Attaching only for this would resize the agent's terminal.
    func send(_ text: String, to terminal: String) async {
        guard let ch = channelOf[terminal] else {
            requestError = "Show the Task's terminal to answer it."
            return
        }
        requestError = nil
        await input(ch, Array(text.utf8))
    }

    /// Sends a prompt's choice to an agent whose terminal may not be on screen
    /// (ADR 0121). It attaches at the terminal's own size, so nothing resizes.
    func answer(_ input: String, to terminal: Terminal) async {
        if channelOf[terminal.id] != nil { return await send(input, to: terminal.id) }
        requestError = nil
        guard let (c, raw) = resolve(terminal.id), let client = c.client else {
            requestError = "Not connected. Try again when the host is back."
            return
        }
        do {
            let ch = try await client.attach(raw, cols: terminal.cols, rows: terminal.rows)
            do { try await client.input(ch, Array(input.utf8)) } catch { requestError = Self.describe(error) }
            try? await client.detach(ch)
        } catch {
            requestError = Self.describe(error)
        }
    }

    /// Types a message and sends it: the text, then Return on its own
    /// after a pause, so the agent never reads the Return as pasted text.
    /// False when the text did not reach it, with `requestError` set.
    func sendMessage(_ text: String, to terminal: Terminal) async -> Bool {
        let message = KeyBytes.message(text, app: terminal.status?.app)
        await send(message.text, to: terminal.id)
        guard requestError == nil else { return false }
        try? await Task.sleep(for: KeyBytes.submitPause)
        await send(message.submit, to: terminal.id)
        return true
    }

    // MARK: Task Loop

    /// Starts or restarts the loop of a Task's agent.
    func startLoop(_ terminal: String, spec: LoopSpec, reset: Bool) async {
        await run(on: terminal) { c, client, raw in c.loops[raw] = try await client.loopStart(raw, spec: spec, reset: reset) }
    }

    func stopLoop(_ terminal: String) async {
        await run(on: terminal) { c, client, raw in c.loops[raw] = try await client.loopStop(raw) }
    }

    // MARK: Reader

    /// The files of `kind` in the terminal's folder; documents with HTML ones.
    func readerList(_ terminal: String, kind: ReaderKind) async -> ReaderList? {
        var list: ReaderList?
        await run(on: terminal) { _, client, raw in list = try await client.readerList(raw, kind: kind, html: kind == .docs) }
        return list
    }

    /// A Reader folder as a zip (ADR 0101). A failure also lands in
    /// `readerFolderFailure`: a share or a drag has no place to show it.
    func readerFolder(_ terminal: String, folder: String) async throws -> Data {
        do {
            guard let (c, raw) = resolve(terminal), let client = c.client else {
                throw ReaderFolderError(message: "Not connected.")
            }
            return try await client.readerFolder(raw, folder: folder)
        } catch {
            let failure = ReaderFolderError(message: (error as? ReaderFolderError)?.message ?? Self.describe(error))
            readerFolderFailure = failure.message
            throw failure
        }
    }

    /// Opens a listed file; its content stays in `readerContents` until `closeReader`.
    func openReader(_ terminal: String, kind: ReaderKind, path: String, scope: DiffScope) async -> UInt32? {
        var opened: UInt32?
        await run(on: terminal) { c, client, raw in
            let (n, content) = try await client.readerOpen(raw, kind: kind, path: path, html: kind == .docs, scope: scope)
            c.readerContents[n] = content
            opened = self.readerHandles.make(c.key, n)
        }
        return opened
    }

    func closeReader(_ handle: UInt32) async {
        guard let (key, n) = readerHandles.raw(handle), let c = connections[key] else { return }
        readerHandles.remove(handle)
        let open = c.readerContents.removeValue(forKey: n) != nil
        c.readerEnded[n] = nil
        if open { try? await c.client?.readerClose(n) }
    }

    // MARK: Terminals (Focus)

    /// Attaches `terminal`; its events go to `sink` until `detach`, with the
    /// app's channel number in place of the host's.
    func attach(_ terminal: String, cols: UInt16, rows: UInt16, sink: @escaping @MainActor (V2Event) -> Void) async -> UInt32? {
        guard let (c, raw) = resolve(terminal), let client = c.client else { return nil }
        do {
            let ch = try await client.attach(raw, cols: cols, rows: rows, history: 2000)
            let handle = channelHandles.make(c.key, ch)
            c.sinks[ch] = { e in sink(Self.renumbered(e, handle)) }
            channelOf[terminal] = handle
            return handle
        } catch {
            requestError = Self.describe(error)
            return nil
        }
    }

    func detach(_ handle: UInt32) async {
        channelOf = channelOf.filter { $0.value != handle }
        guard let (key, ch) = channelHandles.raw(handle), let c = connections[key] else { return }
        channelHandles.remove(handle)
        c.sinks[ch] = nil
        try? await c.client?.detach(ch)
    }

    func input(_ handle: UInt32, _ bytes: [UInt8]) async {
        guard let (key, ch) = channelHandles.raw(handle) else { return }
        try? await connections[key]?.client?.input(ch, bytes)
    }

    func resize(_ handle: UInt32, cols: UInt16, rows: UInt16) async {
        guard let (key, ch) = channelHandles.raw(handle) else { return }
        await connections[key]?.client?.resize(ch, cols: cols, rows: rows)
    }

    private static func renumbered(_ e: V2Event, _ handle: UInt32) -> V2Event {
        switch e {
        case .output(_, let bytes): .output(channel: handle, bytes: bytes)
        case .paint: .paint(channel: handle)
        case .closed(_, let exit): .closed(channel: handle, exit: exit)
        default: e
        }
    }

    // MARK: Helpers

    static func keep(_ t: Terminal, in c: HostConnection) {
        if let at = c.terminals.firstIndex(where: { $0.id == t.id }) { c.terminals[at] = t } else { c.terminals.append(t) }
    }

    func qualify(_ t: Terminal, _ c: HostConnection) -> Terminal {
        var t = t
        t.id = qualify(t.id, c.key)
        return t
    }
}
