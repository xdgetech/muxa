import Foundation
import MuxaSession
import MuxaTransport
import MuxaV2
import Observation

/// The app on protocol v2 (ADR 0066, 0067): one connection to a host's muxa
/// server, resumed after a network change or a return from the background.
/// It keeps the Inbox, the terminals and the Routines current from events.
@MainActor
@Observable
final class NextModel {
    enum Link: Equatable {
        case offline
        case connecting
        case connected
        /// The connection is gone; it is resumed on its own.
        case reconnecting(String)
        case failed(String)
    }

    let hosts: HostStore
    /// The host's settings, read when Settings opens.
    let settings = SettingsModel()
    private(set) var link: Link = .offline
    private(set) var hostID: UUID?
    private(set) var demo = false
    /// Connected to the server on this Mac through its socket, without SSH.
    private(set) var local = false
    /// A host key the user has not trusted yet; `trust(_:)` pins it.
    var untrustedKey: HostKey?
    /// Logging in with the password to add this device's key.
    private(set) var addingKey = false
    /// The password of a key setup that waits for the user to trust the host key.
    private var setUpAfterTrust: String?
    /// muxa is not on the host the user set up: the install sheet (ADR 0109).
    var installNeeded: InstallNeeded?
    /// The password of that setup, kept only while the install sheet is open.
    private var installPassword: String?
    /// The host check the first connection got, for Get started.
    private(set) var firstCheck: HostCheck?
    /// The host has no terminal engine: `welcome` came without a backend, and
    /// only the host check and Settings answer (ADR 0109).
    private(set) var engineMissing = false
    /// Get started on the Inbox (ADR 0109): open on a host without a Workspace
    /// or a terminal engine, until the first Task starts or the user closes it.
    var getStarted = false
    /// The host check Get started shows; `firstCheck` until the host answers.
    private(set) var hostCheck: HostCheck?
    /// The user pressed Disconnect: coming back to the foreground does not connect.
    private var stayDisconnected = false
    /// What the demo serves: its server lives with the connection, so a resume starts it again.
    private var demoContent = DemoContent.standard
    private(set) var inbox = Inbox.empty
    private(set) var terminals: [Terminal] = []
    private(set) var routines: [Routine] = []
    private(set) var routineProblems: [RoutineProblem] = []
    /// Workspaces whose Routines are in their file but turned off.
    private(set) var routinesOff: [RoutinesOff] = []
    /// Why the last request failed, shown until the next one.
    var requestError: String?
    /// Why the last Reader folder could not be saved, shared or dragged.
    var readerFolderFailure: String?
    /// Followed conversations by chat number.
    private(set) var chats: [UInt32: [ChatEntry]] = [:]
    private(set) var chatPrompts: [UInt32: ChatPrompt] = [:]
    /// Why a chat ended, until it is closed.
    private(set) var chatEnded: [UInt32: String] = [:]
    /// Task Loops by agent terminal.
    private(set) var loops: [String: LoopInfo] = [:]
    /// The paused Tasks, oldest first (ADR 0104).
    private(set) var paused: [Paused] = []
    /// The Workspaces with their repos and branches, for Focus's sidebar.
    private(set) var workspaceList: [Workspace] = []
    /// Open Reader files by reader number, as the server last sent them.
    private(set) var readerContents: [UInt32: ReaderContent] = [:]
    /// Why a Reader file ended, by reader number, until it is closed.
    private(set) var readerEnded: [UInt32: String] = [:]
    /// The host's resources, kept current while a view watches them (ADR 0105).
    private(set) var host: HostReport?
    /// Views showing `host`: the first starts the watch, the last ends it.
    private var hostWatchers = 0

    private var client: V2Client?
    private var resume = V2Client.State()
    private var events: Task<Void, Never>?
    private var retry: Task<Void, Never>?
    /// Where each attached channel's output goes (Focus).
    private var sinks: [UInt32: @MainActor (V2Event) -> Void] = [:]
    /// The channel each shown terminal is attached on, for Chat's input.
    private var channelOf: [String: UInt32] = [:]

    /// A host older than ADR 0104 answers `paused-tasks` with an error that has
    /// no id, so the request would wait forever.
    static let pausedLoadTimeout: Duration = .seconds(5)

    static let clientName = "muxa-ios \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?")"

    init(hosts: HostStore) {
        self.hosts = hosts
        settings.client = { [weak self] in
            guard let self else { throw V2Error.lost("not connected") }
            return try self.connected()
        }
    }

    /// Agents waiting on the user: a short-lived state, never an Inbox item.
    /// Every kind counts, Routine runs and team members too (ADR 0086 §6).
    var needsYou: [Terminal] {
        terminals.filter {
            $0.live && $0.labels["muxa.role"] == "agent" && ["blocked", "waiting"].contains($0.status?.state ?? "")
        }
    }

    var isConnected: Bool { link == .connected }

    // MARK: Connecting

    func connect(to id: UUID) async {
        guard let host = hosts.host(id) else { return }
        stayDisconnected = false
        if hostID != id { forget() }
        hostID = id
        demo = false
        local = false
        UserDefaults.standard.set(false, forKey: Self.localKey)
        hosts.markUsed(id)
        await open {
            try await SSHExec.connect(
                to: host.target, key: try ClientKeyStore.loadOrCreate(), command: host.target.command + " connect")
        }
    }

    /// Try the Demo: the in-app server, no host. The UI tests also start it
    /// as a host just set up (`.emptyHost`).
    func startDemo(_ content: DemoContent = .standard) async {
        stayDisconnected = false
        forget()
        hostID = nil
        demo = true
        demoContent = content
        local = false
        await open { DemoChannel(content: content) }
    }

    #if os(macOS)
    /// The muxa server on this Mac (ADR 0070 decision 3).
    func connectLocal() async {
        stayDisconnected = false
        if !local { forget() }
        hostID = nil
        demo = false
        local = true
        UserDefaults.standard.set(true, forKey: Self.localKey)
        await open { try UnixSocketBytes(path: UnixSocketBytes.serverSocket.path) }
    }

    /// The daemon runs here: its socket exists.
    var serverIsLocal: Bool { FileManager.default.fileExists(atPath: UnixSocketBytes.serverSocket.path) }

    /// The user's last choice was this Mac.
    var prefersLocal: Bool { UserDefaults.standard.bool(forKey: Self.localKey) }
    #endif

    private static let localKey = "next.connectsLocally"

    /// What Home calls the connection.
    var connectionTitle: String {
        if demo { return "Demo" }
        if local { return "This Mac" }
        return currentHost?.title ?? "Host"
    }

    var currentHost: MuxaSession.Host? { hosts.host(hostID) }

    /// Pins the presented host key, then goes on with what it stopped. It takes
    /// the key: on the Mac, closing the sheet clears `untrustedKey` first.
    func trust(_ key: HostKey) async {
        guard let id = hostID, var host = hosts.host(id) else { return }
        host.target.hostKey = key
        hosts.upsert(host)
        untrustedKey = nil
        if let password = setUpAfterTrust {
            setUpAfterTrust = nil
            await setUpKey(on: id, password: password)
        } else {
            await connect(to: id)
        }
    }

    func cancelTrust() {
        untrustedKey = nil
        setUpAfterTrust = nil
        link = .offline
    }

    /// Logs in with the password to find the bridge and check the host, adds
    /// this device's key restricted to the bridge it found, then connects. The
    /// password is not kept, except while the install sheet is open.
    func setUpKey(on id: UUID, password: String) async {
        guard var host = hosts.host(id) else { return }
        hostID = id
        addingKey = true
        defer { addingKey = false }
        do {
            // A command the user typed is theirs; the default one is found.
            if host.target.command == SSHTarget.defaultCommand {
                let probe = try await FirstLogin.probe(host.target, password: password)
                guard let bridge = probe.bridge else {
                    installPassword = password
                    installNeeded = InstallNeeded(id: id, host: host.title)
                    link = .failed("muxa is not installed on \(host.title).")
                    return
                }
                guard FirstLogin.isPlainPath(bridge) else {
                    link = .failed("muxa is at \(bridge) on \(host.title). A path with spaces or symbols cannot go into this device's key. Install it into ~/.local/bin.")
                    return
                }
                firstCheck = HostCheck.decode(probe.report)
                host.target.command = bridge
                hosts.upsert(host)
            }
            let key = try ClientKeyStore.loadOrCreate()
            let line = try KeySetup.authorizedLine(for: key, command: host.target.command, comment: Self.keyComment)
            _ = try await KeySetup.install(line, on: host.target, password: password)
        } catch let TransportError.hostKeyMismatch(presented) {
            setUpAfterTrust = password
            untrustedKey = presented
            return
        } catch TransportError.notAuthorized {
            link = .failed("The host refused the password. Check the user and password.")
            return
        } catch {
            link = .failed(Self.describe(error))
            return
        }
        closeInstall()
        await connect(to: id)
    }

    /// "Install for me": runs muxa's install line on the host, then checks again.
    func installForMe() async {
        guard var sheet = installNeeded, let password = installPassword, let host = hosts.host(sheet.id) else { return }
        sheet.running = true
        sheet.stopped = nil
        installNeeded = sheet
        do {
            _ = try await FirstLogin.install(host.target, password: password)
        } catch {
            sheet.running = false
            sheet.stopped = Self.describe(error)
            installNeeded = sheet
            return
        }
        await setUpAgain(sheet, password: password, notFound: "The install finished, but muxa is still not found on \(host.title).")
    }

    /// "Check again", after the user installed muxa by hand.
    func checkInstallAgain() async {
        guard let sheet = installNeeded, let password = installPassword else { return }
        await setUpAgain(sheet, password: password, notFound: "muxa is still not found on \(sheet.host).")
    }

    /// Sets the host up again; a sheet still open says why.
    private func setUpAgain(_ sheet: InstallNeeded, password: String, notFound: String) async {
        await setUpKey(on: sheet.id, password: password)
        guard var still = installNeeded else { return }
        still.running = false
        if case .failed(let why) = link, still.stopped == nil, why != "muxa is not installed on \(sheet.host)." {
            still.stopped = why
        } else {
            still.stopped = notFound
        }
        installNeeded = still
    }

    /// Closes the install sheet and forgets its password.
    func closeInstall() {
        installNeeded = nil
        installPassword = nil
    }

    /// The `authorized_keys` line for this device, to add by hand.
    func authorizedKeyLine(command: String) -> String? {
        guard let key = try? ClientKeyStore.loadOrCreate() else { return nil }
        return try? KeySetup.authorizedLine(for: key, command: command, comment: Self.keyComment)
    }

    private static let keyComment = "muxa-ios"

    func disconnect() async {
        stayDisconnected = true
        retry?.cancel()
        await drop()
        link = .offline
    }

    /// Leaves for the background: the server keeps the session for a resume.
    func suspend() async {
        retry?.cancel()
        await drop()
        if link == .connected { link = .offline }
    }

    /// Back in the foreground, or the network came back.
    func resumeIfNeeded() async {
        guard client == nil, link != .connecting, !stayDisconnected else { return }
        if demo { return await startDemo(demoContent) }
        #if os(macOS)
        if local { return await connectLocal() }
        #endif
        if let hostID { await connect(to: hostID) }
    }

    private func open(_ channel: @escaping () async throws -> any ByteChannel) async {
        retry?.cancel()
        await drop()
        link = .connecting
        do {
            let c = try await V2Client.open(try await channel(), name: Self.clientName, state: resume)
            client = c
            listen(c)
            engineMissing = await c.backend == nil
            if !engineMissing { try await c.watch() }
            link = .connected
            await reload()
            // A watch ends with its connection.
            if hostWatchers > 0, !engineMissing { await run { try await $0.hostWatch() } }
            await openGetStartedIfNeeded()
        } catch let TransportError.hostKeyMismatch(presented) {
            untrustedKey = presented
            link = .failed("Check the host key before you trust it.")
        } catch {
            link = .failed(Self.describe(error))
        }
    }

    private func listen(_ c: V2Client) {
        events = Task { [weak self] in
            for await e in c.events {
                guard let self else { return }
                await self.handle(e, from: c)
            }
        }
    }

    private func handle(_ e: V2Event, from c: V2Client) async {
        switch e {
        case .inbox(let i): inbox = i
        case .changed(let t):
            if let at = terminals.firstIndex(where: { $0.id == t.id }) { terminals[at] = t } else { terminals.append(t) }
        case .removed(let id): terminals.removeAll { $0.id == id }
        case .resync:
            terminals = (try? await c.terminals()) ?? terminals
            loadPaused(from: c)
        case .output(let ch, _), .paint(let ch), .closed(let ch, _): sinks[ch]?(e)
        case .chat(let n, let update):
            guard let entries = chats[n] else { break }
            chats[n] = update.applied(to: entries)
            chatPrompts[n] = update.prompt
        case .chatEnded(let n, let reason):
            chats[n] = nil
            chatPrompts[n] = nil
            chatEnded[n] = reason
        case .loops(let all): loops = Dictionary(all.map { ($0.terminal, $0) }) { _, b in b }
        case .host(let report): host = report
        case .paused(let all): paused = all
        case .reader(let n, let content):
            if readerContents[n] != nil { readerContents[n] = content }
        case .readerEnded(let n, let reason):
            readerContents[n] = nil
            readerEnded[n] = reason
        case .lost(let why):
            // The server closes chats and Reader files with the connection.
            for n in chats.keys { chatEnded[n] = "The connection was lost. Open the chat again." }
            chats = [:]
            chatPrompts = [:]
            for n in readerContents.keys { readerEnded[n] = "The connection was lost. Open the file again." }
            readerContents = [:]
            resume = await c.resumeState
            client = nil
            link = .reconnecting(why)
            reconnectSoon()
        }
    }

    /// Tries again with growing waits while the connection is down.
    private func reconnectSoon() {
        retry = Task { [weak self] in
            var wait: Duration = .seconds(1)
            while !Task.isCancelled {
                try? await Task.sleep(for: wait)
                guard let self, !Task.isCancelled, self.client == nil else { return }
                await self.resumeIfNeeded()
                if self.isConnected { return }
                wait = min(wait * 2, .seconds(30))
            }
        }
    }

    private func reload() async {
        guard let c = client else { return }
        if engineMissing {
            // Terminals, the Inbox and Routines need the engine; Workspaces do not.
            workspaceList = (try? await c.workspaces()) ?? []
            return
        }
        do {
            inbox = try await c.inbox()
            terminals = try await c.terminals()
            (routines, routineProblems, routinesOff) = try await c.routines()
            loops = Dictionary(try await c.loops().map { ($0.terminal, $0) }) { _, b in b }
            workspaceList = try await c.workspaces()
        } catch {
            requestError = Self.describe(error)
        }
        loadPaused(from: c)
    }

    /// On its own, so a host that never answers holds up no other load or
    /// event; it has no paused Tasks to show.
    private func loadPaused(from c: V2Client) {
        Task { self.paused = (try? await c.pausedTasks(timeout: Self.pausedLoadTimeout)) ?? [] }
    }

    private func drop() async {
        events?.cancel()
        if let c = client {
            resume = await c.resumeState
            await c.close()
        }
        client = nil
    }

    /// A new host or the demo: nothing of the old session carries over.
    private func forget() {
        resume = V2Client.State()
        sinks = [:]
        inbox = .empty
        terminals = []
        routines = []
        routineProblems = []
        readerContents = [:]
        readerEnded = [:]
        loops = [:]
        paused = []
        workspaceList = []
        host = nil
        hostCheck = nil
        getStarted = false
        engineMissing = false
        chats = [:]
        chatPrompts = [:]
        chatEnded = [:]
        channelOf = [:]
        settings.reset()
    }

    // MARK: Requests

    /// Runs an Inbox request; the reply replaces the Inbox.
    func inbox(_ r: V2Request) async {
        await run { self.inbox = try await $0.inbox(r) }
    }

    /// Closes the Review item's Task. A worktree that holds work stops it:
    /// the server's message comes back, for the user to confirm `force`.
    func approve(_ item: String, force: Bool = false) async -> String? {
        var wouldLoseWork: String?
        await run { c in
            do {
                self.inbox = try await c.inbox(.inboxApprove(item: item, worktree: force ? .force : nil))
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
        await run { c in
            do {
                self.inbox = try await c.inbox(.closeTask(terminal: terminal, worktree: force ? .force : nil))
                self.paused.removeAll { $0.id == terminal }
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
        let now = TaskOrder.nowMs()
        if let at = terminals.firstIndex(where: { $0.id == id }) {
            guard terminals[at].isTaskAgent else { return }
            terminals[at].openedMs = now
        } else if let at = paused.firstIndex(where: { $0.id == id }) {
            paused[at].terminal.openedMs = now
        } else {
            return
        }
        guard let c = client else { return }
        Task {
            do {
                try await c.opened(id)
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
        await run { c in
            let p = try await c.pauseTask(terminal)
            if !self.paused.contains(where: { $0.id == p.id }) { self.paused.append(p) }
            self.terminals.removeAll { $0.id == terminal }
            done = true
        }
        return done
    }

    /// Runs a paused Task's agent again; its new terminal, kept at once so the
    /// Task can open on it.
    func resumePaused(_ p: Paused) async -> Terminal? {
        var started: Terminal?
        await run { c in
            let (t, _) = try await c.resumeTask(p.id)
            self.paused.removeAll { $0.id == p.id }
            if let at = self.terminals.firstIndex(where: { $0.id == t.id }) { self.terminals[at] = t } else { self.terminals.append(t) }
            started = t
        }
        return started
    }

    /// Runs the Task's agent again with Claude in Chrome turned the other
    /// way, keeping its conversation (ADR 0107); its new terminal.
    func restartTask(_ agent: Terminal) async -> Terminal? {
        var started: Terminal?
        await run { c in
            let (t, _) = try await c.restartTask(agent.id, chrome: !agent.chrome)
            self.terminals.removeAll { $0.id == agent.id }
            if let at = self.terminals.firstIndex(where: { $0.id == t.id }) { self.terminals[at] = t } else { self.terminals.append(t) }
            started = t
        }
        return started
    }

    /// A live Task whose agent is Claude Code: a talk, a Workspace whose agent
    /// is `claude`, or an agent that says it is Claude Code.
    func takesChrome(_ t: Terminal) -> Bool {
        guard t.isTaskAgent, t.live else { return false }
        if t.bot != nil || t.status?.app == "claude-code" { return true }
        return workspaceList.first { $0.name == t.labels["muxa.workspace"] }?.takesChrome == true
    }

    // MARK: Uploads

    /// Copies a file into the Task's working place (ADR 0081), then types its
    /// path into `terminal`, without Enter, for the user to send on.
    func upload(_ data: Data, name: String, to terminal: String) async {
        guard data.count <= V2Client.maxUpload else {
            requestError = "\(name) is larger than \(V2Client.maxUpload / 1024 / 1024) MB."
            return
        }
        var path: String?
        await run { path = try await $0.upload(data, name: name, to: terminal) }
        if let path { await send(Self.typed(path) + " ", to: terminal) }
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
        await run { c in
            let t = try await c.taskShell(agent)
            if !self.terminals.contains(where: { $0.id == t.id }) { self.terminals.append(t) }
            started = t
        }
        return started
    }

    /// The login terminal of a subscription (ADR 0103 §7), kept at once so Focus shows it.
    func startLogin(_ subscription: String) async -> Terminal? {
        var started: Terminal?
        await run { c in
            let (t, _) = try await c.loginStart(subscription)
            if let at = self.terminals.firstIndex(where: { $0.id == t.id }) { self.terminals[at] = t } else { self.terminals.append(t) }
            started = t
        }
        return started
    }

    func closeShell(_ terminal: String) async {
        await run { c in
            try await c.closeTerminal(terminal)
            self.terminals.removeAll { $0.id == terminal }
        }
    }

    // MARK: Get started

    private func openGetStartedIfNeeded() async {
        guard engineMissing || workspaceList.isEmpty else { return }
        getStarted = true
        hostCheck = hostCheck ?? firstCheck
        await settings.load()
        await checkHostAgain()
    }

    /// Reads the host check again, after the user fixed something on the host.
    func checkHostAgain() async {
        // An older host has no check; Get started then shows the steps without it.
        if let c = client, let check = try? await c.hostCheck() { hostCheck = check }
    }

    /// Get started's second step: the Workspace, then the check without its warning.
    func addFirstWorkspace(name: String, root: String) async -> String? {
        if let error = await settings.save([.workspaceAdd(name: name, root: root)]) { return error }
        await refreshWorkspaces()
        await checkHostAgain()
        return nil
    }

    /// The agent `workspace`'s Tasks run.
    func pickAgent(_ kind: AgentKind, for workspace: String) async -> String? {
        let current = settings.workspace(workspace)?.agent.command
        guard AgentKind.of(command: current) != kind || current == nil else { return nil }
        let error = await settings.save([.workspaceUpdate(workspace: workspace, agentCommand: .set(kind.command))])
        if error == nil { await refreshWorkspaces() }
        return error
    }

    /// The agent's login terminal on its default login (ADR 0103 §7), which first
    /// becomes a subscription when none names that folder.
    func logIn(_ kind: AgentKind) async -> Terminal? {
        let subs = settings.settings?.subscriptions ?? []
        var name = subs.first { $0.agent == kind.rawValue && $0.home == kind.home }?.name
        if name == nil {
            let free = kind.command
            let taken = subs.contains { $0.name == free }
            let spec = SubscriptionSpec(name: taken ? "\(free)-default" : free, agent: kind.rawValue, home: kind.home)
            if let error = await settings.save([.subscriptionAdd(subscription: spec)]) {
                requestError = error
                return nil
            }
            name = spec.name
        }
        guard let name else { return nil }
        return await startLogin(name)
    }

    /// Opens Start Task on `workspace` and closes Get started.
    func startFirstTask(in workspace: String, nav: NextNavigation) {
        getStarted = false
        nav.newTask = TaskSeed(workspace: workspace)
    }

    // MARK: Start Task

    func workspaces() async throws -> [Workspace] {
        try await connected().workspaces()
    }

    /// Reads the Workspaces again: a repo's branch may have moved.
    func refreshWorkspaces() async {
        await run { self.workspaceList = try await $0.workspaces() }
    }

    /// Starts the agent in the repo's own checkout (ADR 0077); when one runs
    /// there already, the server returns it.
    func startCheckout(workspace: Workspace, repo: String) async -> Terminal? {
        let title = [repo, workspace.branches[repo]].compactMap { $0 }.joined(separator: " ")
        var started: Terminal?
        await run { _ in
            started = try await self.startTask(TaskRequest(
                workspace: workspace.name, title: title, places: [.checkout(repo: repo)], plan: false))
        }
        return started
    }

    /// Starts a Task and keeps its agent terminal, so Focus can show it at once.
    func startTask(_ request: TaskRequest) async throws -> Terminal {
        let (t, _) = try await connected().startTask(
            workspace: request.workspace, title: request.title, goal: request.goal, places: request.places,
            plan: request.plan, loop: request.loop, bot: request.bot, chrome: request.chrome ? true : nil)
        if let at = terminals.firstIndex(where: { $0.id == t.id }) { terminals[at] = t } else { terminals.append(t) }
        return t
    }

    /// Starts a talk with a Bot of `workspace`, or with one to set up (ADR 0083).
    func startTalk(workspace: String, bot: String, title: String, goal: String? = nil) async -> Terminal? {
        var started: Terminal?
        await run { _ in
            started = try await self.startTask(TaskRequest(
                workspace: workspace, title: title, goal: goal, places: [], plan: false, bot: bot))
        }
        return started
    }

    /// Applies a Bot's proposed settings (ADR 0083). Loaded settings are read
    /// again: the host changed them, or they changed since the proposal.
    /// True when the host refused it as `conflict`; `requestError` has its words.
    @discardableResult
    func applyProposal(_ item: InboxItem) async -> Bool {
        var stale = false
        await run { c in
            do {
                self.inbox = try await c.inbox(.inboxApply(item: item.id))
            } catch V2Error.refused(let code, let message) where code == "conflict" {
                stale = true
                throw V2Error.refused(code: code, message: message)
            }
        }
        if settings.settings != nil { await settings.load() }
        return stale
    }

    /// Resume Task: starts the agent in the item's place, then marks the item Done.
    /// The agent's terminal comes back once it started, even when Done failed.
    func resumeTask(_ item: InboxItem) async -> Terminal? {
        guard let place = item.place else { return nil }
        var started: Terminal?
        await run { c in
            started = try await self.startTask(TaskRequest(
                workspace: place.workspace, title: item.resumeTitle, places: [.existing(path: place.path)], plan: false))
            self.inbox = try await c.inbox(.inboxDone(item: item.id))
        }
        return started
    }

    private func connected() throws -> V2Client {
        guard let client else { throw V2Error.lost("not connected") }
        return client
    }

    func parseCapture(_ text: String) async -> Capture? {
        var parsed: Capture?
        await run { parsed = try await $0.parseCapture(text, today: Self.today()) }
        return parsed
    }

    func runRoutine(_ r: Routine) async {
        await run {
            try await $0.runRoutine(workspace: r.workspace, name: r.name)
            (self.routines, self.routineProblems, self.routinesOff) = try await $0.routines()
        }
    }

    func refreshRoutines() async {
        await run { (self.routines, self.routineProblems, self.routinesOff) = try await $0.routines() }
    }

    /// Opens the Routines gate of `workspace` at the current settings
    /// revision, keeping its direct writes as they are.
    func turnOnRoutines(in workspace: String) async {
        if settings.settings == nil { await settings.load() }
        guard let w = settings.workspace(workspace) else {
            requestError = settings.loadError ?? "\(workspace) is not in the settings any more."
            return
        }
        let failure = await settings.save([.routinesGate(workspace: workspace, enabled: true, directWrites: w.directWrites)])
        await refreshRoutines()
        if let failure { requestError = failure }
    }

    private func run(_ body: (V2Client) async throws -> Void) async {
        guard let c = client else {
            requestError = "Not connected."
            return
        }
        do {
            requestError = nil
            try await body(c)
        } catch V2Error.refused(let code, _) where code == "backend" && engineMissing {
            requestError = Self.engineMissingNotice
        } catch {
            requestError = Self.describe(error)
        }
    }

    static let engineMissingNotice = "The host has no terminal engine yet. Get started on the Inbox shows how to install it."

    // MARK: Host resources

    /// A view shows the host's resources; call `unwatchHost` when it goes.
    func watchHost() {
        hostWatchers += 1
        guard hostWatchers == 1, client != nil else { return }
        Task { await run { try await $0.hostWatch() } }
    }

    func unwatchHost() {
        hostWatchers = max(0, hostWatchers - 1)
        guard hostWatchers == 0, client != nil else { return }
        Task { await run { try await $0.hostUnwatch() } }
    }

    /// The disk use of Task places and leftovers; nil after an error, shown in `requestError`.
    func scanDisk() async -> [DiskRow]? {
        var rows: [DiskRow]?
        await run { rows = try await $0.disk() }
        return rows
    }

    // MARK: Chat

    /// Follows the conversation of a Task's agent; it stays in `chats` until `closeChat`.
    func openChat(_ terminal: String) async -> UInt32? {
        var opened: UInt32?
        await run {
            let (n, update) = try await $0.chatOpen(terminal)
            self.chats[n] = update.applied(to: [])
            self.chatPrompts[n] = update.prompt
            opened = n
        }
        return opened
    }

    /// As `openChat`, for an agent that may have just started: its session
    /// shows up some seconds after the terminal, so "no agent here" is tried
    /// again each second for up to `seconds` before it is an error.
    func openChatWhenReady(_ terminal: String, seconds: Int = 20) async -> UInt32? {
        for _ in 1..<max(seconds, 1) {
            guard let c = client else { break }
            do {
                let (n, update) = try await c.chatOpen(terminal)
                chats[n] = update.applied(to: [])
                chatPrompts[n] = update.prompt
                return n
            } catch V2Error.refused(_, let message) where message.contains("no Claude Code or Codex runs") {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return nil }
            } catch {
                break
            }
        }
        return await openChat(terminal)
    }

    func closeChat(_ n: UInt32) async {
        let open = chats.removeValue(forKey: n) != nil
        chatPrompts[n] = nil
        chatEnded[n] = nil
        if open { try? await client?.chatClose(n) }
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

    /// Types a message and sends it: the text, then Return on its own
    /// after a pause, so the agent never reads the Return as pasted text.
    func sendMessage(_ text: String, to terminal: String) async {
        let message = KeyBytes.message(text)
        await send(message.text, to: terminal)
        guard requestError == nil else { return }
        try? await Task.sleep(for: KeyBytes.submitPause)
        await send(message.submit, to: terminal)
    }

    // MARK: Task Loop

    /// Starts or restarts the loop of a Task's agent.
    func startLoop(_ terminal: String, spec: LoopSpec, reset: Bool) async {
        await run { self.loops[terminal] = try await $0.loopStart(terminal, spec: spec, reset: reset) }
    }

    func stopLoop(_ terminal: String) async {
        await run { self.loops[terminal] = try await $0.loopStop(terminal) }
    }

    // MARK: Reader

    /// The files of `kind` in the terminal's folder; documents with HTML ones.
    func readerList(_ terminal: String, kind: ReaderKind) async -> ReaderList? {
        var list: ReaderList?
        await run { list = try await $0.readerList(terminal, kind: kind, html: kind == .docs) }
        return list
    }

    /// A Reader folder as a zip (ADR 0101). A failure also lands in
    /// `readerFolderFailure`: a share or a drag has no place to show it.
    func readerFolder(_ terminal: String, folder: String) async throws -> Data {
        do {
            guard let c = client else { throw ReaderFolderError(message: "Not connected.") }
            return try await c.readerFolder(terminal, folder: folder)
        } catch {
            let failure = ReaderFolderError(message: (error as? ReaderFolderError)?.message ?? Self.describe(error))
            readerFolderFailure = failure.message
            throw failure
        }
    }

    /// Opens a listed file; its content stays in `readerContents` until `closeReader`.
    func openReader(_ terminal: String, kind: ReaderKind, path: String, scope: DiffScope) async -> UInt32? {
        var opened: UInt32?
        await run {
            let (n, content) = try await $0.readerOpen(terminal, kind: kind, path: path, html: kind == .docs, scope: scope)
            self.readerContents[n] = content
            opened = n
        }
        return opened
    }

    func closeReader(_ n: UInt32) async {
        let open = readerContents.removeValue(forKey: n) != nil
        readerEnded[n] = nil
        if open { try? await client?.readerClose(n) }
    }

    // MARK: Terminals (Focus)

    /// Attaches `terminal`; its events go to `sink` until `detach`.
    func attach(_ terminal: String, cols: UInt16, rows: UInt16, sink: @escaping @MainActor (V2Event) -> Void) async -> UInt32? {
        guard let c = client else { return nil }
        do {
            let ch = try await c.attach(terminal, cols: cols, rows: rows, history: 2000)
            sinks[ch] = sink
            channelOf[terminal] = ch
            return ch
        } catch {
            requestError = Self.describe(error)
            return nil
        }
    }

    func detach(_ channel: UInt32) async {
        sinks[channel] = nil
        channelOf = channelOf.filter { $0.value != channel }
        try? await client?.detach(channel)
    }

    func input(_ channel: UInt32, _ bytes: [UInt8]) async {
        try? await client?.input(channel, bytes)
    }

    func resize(_ channel: UInt32, cols: UInt16, rows: UInt16) async {
        await client?.resize(channel, cols: cols, rows: rows)
    }

    // MARK: Helpers

    /// The device's local date, `YYYY-MM-DD`, as Capture reads `due`.
    static func today(_ now: Date = .now) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: now)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    static func describe(_ error: any Error) -> String {
        switch error {
        case V2Error.refused(let code, let message) where code == "version":
            return "The host runs an older muxa: \(message). Update it with make install on the host."
        case V2Error.refused(let code, _) where code == "daemon":
            return "muxa is not running on this host. On the host, run: muxa-bridge daemon install"
        case V2Error.refused(_, let message): return message
        case V2Error.lost(let why): return "The connection was lost: \(why)"
        case TransportError.notAuthorized: return "The host refused this device's key. Add it in Settings."
        case TransportError.sshRefused:
            return "The host does not accept SSH. On a Mac, turn on Remote Login in System Settings › General › Sharing. On Linux, start the SSH server."
        case TransportError.bridgeMissing:
            return "muxa is not installed on this host. Set the host up again with its password to install it."
        case TransportError.installFailed(let code, let output):
            let tail = output.split(separator: "\n").suffix(3).joined(separator: "\n")
            return "The install stopped (exit \(code))." + (tail.isEmpty ? "" : "\n" + tail)
        case TransportError.failed(let why): return why
        default: return error.localizedDescription
        }
    }
}
