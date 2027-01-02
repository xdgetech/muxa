import Foundation
import MuxaSession
import MuxaTransport
import MuxaV2
import Observation

/// Which host a connection reaches (ADR 0109): a saved host, the server on
/// this Mac, or a demo host. Stable across launches, so the device's Inbox
/// order can name it.
enum HostRef: Hashable, Sendable {
    case saved(UUID)
    case local
    /// 1 is Try the Demo; 2 is the second demo host of the UI tests, 3
    /// reaches 1's host again, and `emptyDemo` is a host just set up.
    case demo(Int)

    /// The demo host with no Workspace, for Get started (ADR 0111).
    static let emptyDemo = 4
    /// The demo host whose agents wait on questions.
    static let askingDemo = 5
    /// The standard demo as a host before ADR 0134.
    static let oldDemo = 6
    /// The demo host with a Thread of long reports.
    static let historyDemo = 7
    /// The standard demo whose Bot takes some seconds to answer.
    static let slowBotDemo = 8
    /// The standard demo with a Chat of every kind of text.
    static let textDemo = 9
    /// The standard demo with a long Chat with images.
    static let imagesDemo = 10

    var stable: String {
        switch self {
        case .saved(let id): "saved:\(id.uuidString)"
        case .local: "local"
        case .demo(let n): "demo:\(n)"
        }
    }

    var isDemo: Bool { if case .demo = self { true } else { false } }
}

/// One host's connection and what it last sent, with its own ids (ADR 0109).
/// It resumes on its own after a network change. `NextModel` merges the
/// connections and qualifies their ids; requests go through it.
@MainActor
@Observable
final class HostConnection {
    let key: HostRef
    /// This host's settings, read when Settings opens.
    let settings = SettingsModel()
    private(set) var link: NextModel.Link = .offline
    /// Who the host says it is; nil from a host older than ADR 0109.
    private(set) var info: HostInfo?
    /// When the host last sent its lists: rows of a host that is not
    /// connected say "as of" this time.
    private(set) var updatedAt: Date?
    var inbox = Inbox.empty
    var terminals: [Terminal] = []
    var routines: [Routine] = []
    var routineProblems: [RoutineProblem] = []
    var routinesOff: [RoutinesOff] = []
    var chats: [UInt32: [ChatEntry]] = [:]
    var chatPrompts: [UInt32: ChatPrompt] = [:]
    var chatEnded: [UInt32: String] = [:]
    /// The chats whose host gives their images (ADR 0151).
    var chatsWithImages: Set<UInt32> = []
    var loops: [String: LoopInfo] = [:]
    var paused: [Paused] = []
    /// The host's Threads (ADR 0123), the newest first; empty on an older host.
    var threads: [WorkThread] = []
    /// Counts the changes: a new log entry leaves `threads` equal.
    private(set) var threadsChanged = 0
    /// What each Workspace Bot did last (ADR 0124); nil on a host without them.
    var workspaceBots: [WorkspaceBot]?
    /// A message to a Workspace Bot takes images (ADR 0134).
    var botTakes = BotTakes.nothing
    /// The messages without a place (ADR 0128), the oldest first; nil on a host that finds none.
    var filings: [Filing]?
    var workspaceList: [Workspace] = []
    var readerContents: [UInt32: ReaderContent] = [:]
    var readerEnded: [UInt32: String] = [:]
    /// The host has no terminal engine: `welcome` came without a backend, and
    /// only the host check and Settings answer (ADR 0111).
    private(set) var engineMissing = false
    /// Get started (ADR 0111): open on a host without a Workspace or a
    /// terminal engine, until the first Task starts or the user closes it.
    var getStarted = false
    /// The host check Get started shows; the first connection's probe sets
    /// it until the host answers.
    var hostCheck: HostCheck?
    /// The host's resources, kept current while a view watches them (ADR 0105).
    private(set) var report: HostReport?
    @ObservationIgnored private var hostWatchers = 0
    /// Workspace names a Task had that the list lacked, read for once.
    @ObservationIgnored private var askedForWorkspaces: Set<String> = []

    @ObservationIgnored private(set) var client: V2Client?
    @ObservationIgnored private var resume = V2Client.State()
    @ObservationIgnored private var events: Task<Void, Never>?
    @ObservationIgnored private var retry: Task<Void, Never>?
    /// The user turned this host off: the foreground does not connect it.
    @ObservationIgnored private var stayDisconnected = false
    /// Where each attached channel's output goes (Focus), by this host's channel.
    @ObservationIgnored var sinks: [UInt32: @MainActor (V2Event) -> Void] = [:]
    @ObservationIgnored private let channel: () async throws -> any ByteChannel
    /// Told when the host presents a key the user has not trusted.
    @ObservationIgnored var untrusted: (MuxaTransport.HostKey) -> Void = { _ in }
    /// Asked once the host said who it is: false when another connection
    /// already reaches the same host, so this one steps back.
    @ObservationIgnored var isNew: (HostConnection) -> Bool = { _ in true }
    /// Where a load error goes: the app shows one at a time.
    @ObservationIgnored var failed: (String) -> Void = { _ in }

    /// A host older than ADR 0104 answers `paused-tasks` with an error that has
    /// no id, so the request would wait forever.
    static let pausedLoadTimeout: Duration = .seconds(5)

    init(key: HostRef, channel: @escaping () async throws -> any ByteChannel) {
        self.key = key
        self.channel = channel
        settings.client = { [weak self] in
            guard let self else { throw V2Error.lost("not connected") }
            return try self.connected()
        }
    }

    var isConnected: Bool { link == .connected }

    /// Another connection reaches the same host: this one shows nothing.
    private(set) var duplicate = false

    // MARK: Connecting

    func open() async {
        stayDisconnected = false
        retry?.cancel()
        await drop()
        link = .connecting
        do {
            let c = try await V2Client.open(try await channel(), name: NextModel.clientName, state: resume)
            info = await c.host
            guard isNew(self) else {
                duplicate = true
                await c.close()
                link = .offline
                return
            }
            duplicate = false
            client = c
            listen(c)
            engineMissing = await c.backend == nil
            if !engineMissing { try await c.watch() }
            link = .connected
            await reload()
            // A watch ends with its connection.
            if hostWatchers > 0, !engineMissing { try? await c.hostWatch() }
            await openGetStartedIfNeeded()
        } catch let TransportError.hostKeyMismatch(presented) {
            link = .failed("Check the host key before you trust it.")
            untrusted(presented)
        } catch {
            link = .failed(NextModel.describe(error))
        }
    }

    /// The user turned the host off.
    func close() async {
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
        guard client == nil, link != .connecting, !stayDisconnected, !duplicate else { return }
        await open()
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
            readWorkspacesIfNew(t, from: c)
        case .removed(let id): terminals.removeAll { $0.id == id }
        case .resync:
            terminals = (try? await c.terminals()) ?? terminals
            loadPaused(from: c)
            loadThreads(from: c)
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
        case .host(let r): report = r
        case .paused(let all): paused = all
        case .threads(let all):
            threads = all
            threadsChanged += 1
        case .workspaceBots(let all): workspaceBots = all
        case .filings(let all): filings = all
        case .reader(let n, let content):
            if readerContents[n] != nil { readerContents[n] = content }
        case .readerEnded(let n, let reason):
            readerContents[n] = nil
            readerEnded[n] = reason
        case .lost(let why):
            // The server closes chats and Reader files with the connection.
            for n in chats.keys { chatEnded[n] = "The connection was lost. Open the chat again." }
            chats = [:]
            chatsWithImages = []
            chatPrompts = [:]
            for n in readerContents.keys { readerEnded[n] = "The connection was lost. Open the file again." }
            readerContents = [:]
            resume = await c.resumeState
            client = nil
            link = .reconnecting(why)
            reconnectSoon()
            return
        }
        updatedAt = .now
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

    func reload() async {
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
            updatedAt = .now
        } catch {
            failed(NextModel.describe(error))
        }
        // On its own: Focus groups Tasks by this list, so another load's
        // error must not leave it empty.
        do {
            workspaceList = try await c.workspaces()
        } catch {
            failed(NextModel.describe(error))
        }
        loadPaused(from: c)
        loadThreads(from: c)
    }

    /// A Task in a Workspace the list lacks, such as one added since: the list
    /// is read again, once per name, as a removed Workspace stays missing.
    private func readWorkspacesIfNew(_ t: Terminal, from c: V2Client) {
        guard t.isTaskAgent, let ws = t.labels["muxa.workspace"], !ws.isEmpty,
              !workspaceList.contains(where: { $0.name == ws }), !askedForWorkspaces.contains(ws)
        else { return }
        askedForWorkspaces.insert(ws)
        Task { [weak self] in
            // No error shown: the Task keeps the group its label names meanwhile.
            guard let list = try? await c.workspaces() else { return }
            self?.workspaceList = list
        }
    }

    /// On its own, so a host that never answers holds up no other load or
    /// event; it has no paused Tasks to show.
    private func loadPaused(from c: V2Client) {
        Task { self.paused = (try? await c.pausedTasks(timeout: Self.pausedLoadTimeout)) ?? [] }
    }

    /// As `loadPaused`: a host before ADR 0123 never answers.
    private func loadThreads(from c: V2Client) {
        Task {
            self.threads = (try? await c.threads(timeout: Self.pausedLoadTimeout)) ?? []
            self.threadsChanged += 1
            let bots = try? await c.workspaceBotList(timeout: Self.pausedLoadTimeout)
            self.workspaceBots = bots?.bots
            self.botTakes = bots?.takes ?? .nothing
            self.filings = try? await c.filings(timeout: Self.pausedLoadTimeout)
        }
    }

    private func drop() async {
        events?.cancel()
        if let c = client {
            resume = await c.resumeState
            await c.close()
        }
        client = nil
    }

    func connected() throws -> V2Client {
        guard let client else { throw V2Error.lost("not connected") }
        return client
    }

    // MARK: Get started

    private func openGetStartedIfNeeded() async {
        guard engineMissing || workspaceList.isEmpty else { return }
        getStarted = true
        await settings.load()
        await checkHostAgain()
    }

    /// Reads the host check again, after the user fixed something on the host.
    func checkHostAgain() async {
        // An older host has no check; Get started then shows the steps without it.
        if let c = client, let check = try? await c.hostCheck() { hostCheck = check }
    }

    // MARK: Host resources

    /// A view shows this host's resources; call `unwatch` when it goes.
    func watch() {
        hostWatchers += 1
        guard hostWatchers == 1, let c = client else { return }
        Task { try? await c.hostWatch() }
    }

    func unwatch() {
        hostWatchers = max(0, hostWatchers - 1)
        guard hostWatchers == 0, let c = client else { return }
        Task { try? await c.hostUnwatch() }
    }
}
