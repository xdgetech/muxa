import Foundation
import MuxaSession
import MuxaTransport
import MuxaV2
import Observation

/// The app on protocol v2 (ADR 0066, 0067): a connection to each host the
/// user turned on (ADR 0109), merged into one Inbox and one Task list. Ids
/// are qualified by their host (`NextModel+Hosts.swift`); requests go to the
/// host an id came from (`NextModel+Requests.swift`).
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
    /// The connections by host; a host the user turned off has none.
    private(set) var connections: [HostRef: HostConnection] = [:]
    /// The host Settings, Routines, Bots and Host resources show; nil is the
    /// first connected one.
    var scopeKey: HostRef?
    /// The host New Bot used last; it defaults there (ADR 0109, addendum 2).
    var lastBotHost: HostRef?
    /// A host key the user has not trusted yet; `trust(_:)` pins it.
    var untrustedKey: MuxaTransport.HostKey?
    /// The saved host whose key or password the user is asked about.
    private(set) var trustHost: UUID?
    /// Logging in with the password to add this device's key.
    private(set) var addingKey = false
    /// The password of a key setup that waits for the user to trust the host key.
    @ObservationIgnored private var setUpAfterTrust: String?
    /// muxa is not on the host the user set up: the install sheet (ADR 0111).
    var installNeeded: InstallNeeded?
    /// The password of that setup, kept only while the install sheet is open.
    @ObservationIgnored private var installPassword: String?
    /// Why the last request failed, shown until the next one.
    var requestError: String?
    /// The messages without a place this run of the app wrote (ADR 0128), by `HostFiling.id`.
    var filedHere: Set<String> = []
    /// The last message sent from each Project's page.
    var said: [ProjectPlace: String] = [:]
    let drafts = MessageDrafts()
    /// Why the last Reader folder could not be saved, shared or dragged.
    var readerFolderFailure: String?
    /// The order of the merged Inbox on this device (ADR 0109), by stable item key.
    var inboxOrder: [String] = UserDefaults.standard.stringArray(forKey: NextModel.inboxOrderKey) ?? [] {
        didSet { UserDefaults.standard.set(inboxOrder, forKey: Self.inboxOrderKey) }
    }

    /// Each host's number in qualified ids, for this run of the app: the first
    /// host keeps bare ids (`t3`), the others get `t3@1`.
    @ObservationIgnored var ordinals: [HostRef: Int] = [:]
    /// App-wide numbers of chats, Reader files and attached channels, each
    /// standing for one host's own number.
    @ObservationIgnored var chatHandles = Handles()
    @ObservationIgnored var readerHandles = Handles()
    @ObservationIgnored var channelHandles = Handles()
    /// The channel each shown terminal is attached on, for Chat's input; by qualified id.
    @ObservationIgnored var channelOf: [String: UInt32] = [:]
    /// Try the Demo runs: it replaces the saved hosts until Disconnect, so a
    /// host left on does not join it.
    @ObservationIgnored private var demoRuns = false

    static let clientName = "muxa-ios \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?")"
    static let inboxOrderKey = "next.inboxOrder"
    private static let localKey = "next.connectsLocally"
    private static let lastStartKey = "next.lastStartHost"
    private static let keyComment = "muxa-ios"

    /// Settings of no host, shown while none is connected.
    @ObservationIgnored private let noSettings = SettingsModel()

    init(hosts: HostStore) {
        self.hosts = hosts
    }

    // MARK: Connecting

    /// Connects every host the user turned on: at launch, and in the foreground.
    func connectAll() async {
        guard !demoRuns else { return }
        var keys = hosts.connected.map { HostRef.saved($0.id) }
        #if os(macOS)
        if prefersLocal, serverIsLocal { keys.insert(.local, at: 0) }
        #endif
        await withTaskGroup(of: Void.self) { group in
            for key in keys where connections[key] == nil {
                let c = connection(key)
                group.addTask { await c.open() }
            }
        }
    }

    func connect(to id: UUID) async {
        guard hosts.host(id) != nil else { return }
        hosts.setConnects(id, true)
        hosts.markUsed(id)
        await connection(.saved(id)).open()
    }

    /// Try the Demo: the in-app server, no host. The UI tests add demo hosts
    /// by their numbers (`demoHosts`).
    func startDemo(hosts: [Int] = [1]) async {
        demoRuns = true
        for key in connections.keys where !key.isDemo { await disconnect(key, keepsSwitch: true) }
        await withTaskGroup(of: Void.self) { group in
            for n in hosts {
                let c = connection(.demo(n))
                group.addTask { await c.open() }
            }
        }
    }

    /// The demo hosts the launch arguments ask for, nil for none: `-demo`,
    /// `-demo2` adds Studio, `-demo-twice` reaches Demo's host a second way,
    /// `-demo-empty` is a host just set up, for Get started (ADR 0111),
    /// `-demo-asking` has agents waiting on questions, `-demo-old` is a host
    /// before images for the Bot (ADR 0134), `-demo-history` has a Thread of
    /// long reports, `-demo-slow-bot` has a Bot that takes 4 s to answer, and
    /// `-demo-text` has a Chat with every kind of text, and `-demo-images` a long one with images.
    static func demoHosts(_ args: [String]) -> [Int]? {
        if args.contains("-demo-empty") { return [HostRef.emptyDemo] }
        if args.contains("-demo-asking") { return [HostRef.askingDemo] }
        if args.contains("-demo-history") { return [HostRef.historyDemo] }
        if args.contains("-demo-old") { return [HostRef.oldDemo] }
        if args.contains("-demo-slow-bot") { return [HostRef.slowBotDemo] }
        if args.contains("-demo-text") { return [HostRef.textDemo] }
        if args.contains("-demo-images") { return [HostRef.imagesDemo] }
        if args.contains("-demo-twice") { return [1, 3] }
        if args.contains("-demo2") { return [1, 2] }
        if args.contains("-demo") { return [1] }
        return nil
    }

    #if os(macOS)
    /// The muxa server on this Mac (ADR 0070 decision 3).
    func connectLocal() async {
        UserDefaults.standard.set(true, forKey: Self.localKey)
        await connection(.local).open()
    }

    /// The daemon runs here: its socket exists.
    var serverIsLocal: Bool { FileManager.default.fileExists(atPath: UnixSocketBytes.serverSocket.path) }

    /// The user turned "This Mac" on.
    var prefersLocal: Bool { UserDefaults.standard.bool(forKey: Self.localKey) }
    #endif

    /// Turns every host off: the app shows the hosts again.
    func disconnect() async {
        for key in Array(connections.keys) { await disconnect(key) }
        demoRuns = false
    }

    /// Turns one host off: its rows go, and the foreground does not connect
    /// it. `keepsSwitch` only closes it, for the demo.
    func disconnect(_ key: HostRef, keepsSwitch: Bool = false) async {
        guard let c = connections.removeValue(forKey: key) else { return }
        await c.close()
        switch key {
        case .saved(let id) where !keepsSwitch: hosts.setConnects(id, false)
        case .local where !keepsSwitch: UserDefaults.standard.set(false, forKey: Self.localKey)
        default: break
        }
        if key.isDemo, !connections.keys.contains(where: \.isDemo) { demoRuns = false }
        chatHandles.drop(key)
        readerHandles.drop(key)
        channelHandles.drop(key)
        channelOf = channelOf.filter { channelHandles.raw($0.value) != nil }
        if scopeKey == key { scopeKey = nil }
    }

    /// Leaves for the background: each server keeps its session for a resume.
    func suspend() async {
        await withTaskGroup(of: Void.self) { group in
            for c in connections.values { group.addTask { await c.suspend() } }
        }
    }

    /// Back in the foreground, or the network came back: every host at once,
    /// so a slow one holds up no other.
    func resumeIfNeeded() async {
        await withTaskGroup(of: Void.self) { group in
            for c in connections.values { group.addTask { await c.resumeIfNeeded() } }
        }
        await connectAll()
    }

    /// The connection of `key`, made on first use.
    func connection(_ key: HostRef) -> HostConnection {
        if let c = connections[key] { return c }
        let c = HostConnection(key: key) { [weak self] in
            guard let self else { throw V2Error.lost("not connected") }
            return try await self.channel(for: key)
        }
        c.untrusted = { [weak self] presented in
            guard let self, case .saved(let id) = key else { return }
            self.trustHost = id
            self.untrustedKey = presented
        }
        // A connection holds its host from `welcome` on, not only once it is
        // connected: hosts open in parallel, and both would pass otherwise.
        c.isNew = { [weak self] me in
            guard let self, let id = me.info?.id else { return true }
            return !self.connections.values.contains { $0 !== me && !$0.duplicate && $0.info?.id == id }
        }
        c.failed = { [weak self] message in self?.requestError = message }
        if ordinals[key] == nil { ordinals[key] = ordinals.count }
        connections[key] = c
        return c
    }

    private func channel(for key: HostRef) async throws -> any ByteChannel {
        switch key {
        case .saved(let id):
            guard let host = hosts.host(id) else { throw V2Error.lost("the host was removed") }
            return try await SSHExec.connect(
                to: host.target, key: try ClientKeyStore.loadOrCreate(), command: host.target.command + " connect")
        case .local:
            #if os(macOS)
            return try UnixSocketBytes(path: UnixSocketBytes.serverSocket.path)
            #else
            throw V2Error.lost("no server on this device")
            #endif
        case .demo(let n):
            switch n {
            case 2: return DemoChannel(content: .second)
            case HostRef.emptyDemo: return DemoChannel(content: .emptyHost)
            case HostRef.askingDemo: return DemoChannel(content: .asking)
            case HostRef.historyDemo: return DemoChannel(content: .longHistory)
            case HostRef.textDemo: return DemoChannel(content: .chatText)
            case HostRef.imagesDemo: return DemoChannel(content: .chatWithImages)
            case HostRef.oldDemo:
                var content = DemoContent.standard
                content.botTakes = .nothing
                content.chatImages = nil
                return DemoChannel(content: content)
            case HostRef.slowBotDemo:
                var content = DemoContent.standard
                content.botThinks = .seconds(4)
                return DemoChannel(content: content)
            default: return DemoChannel(content: .standard)
            }
        }
    }

    // MARK: Host keys

    /// The saved host a trust sheet or key setup is about.
    var currentHost: MuxaSession.Host? { hosts.host(trustHost) ?? hosts.connected.first }

    /// Pins the presented host key, then goes on with what it stopped. It takes
    /// the key: on the Mac, closing the sheet clears `untrustedKey` first.
    func trust(_ key: MuxaTransport.HostKey) async {
        guard let id = trustHost, var host = hosts.host(id) else { return }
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
    }

    /// Logs in with the password to find the bridge and check the host, adds
    /// this device's key restricted to the bridge it found, then connects. The
    /// password is not kept, except while the install sheet is open.
    func setUpKey(on id: UUID, password: String) async {
        guard var host = hosts.host(id) else { return }
        trustHost = id
        addingKey = true
        defer { addingKey = false }
        var firstCheck: HostCheck?
        do {
            // A command the user typed is theirs; the default one is found.
            if host.target.command == SSHTarget.defaultCommand {
                let probe = try await FirstLogin.probe(host.target, password: password)
                guard let bridge = probe.bridge else {
                    installPassword = password
                    installNeeded = InstallNeeded(id: id, host: host.title)
                    requestError = Self.notInstalled(host.title)
                    return
                }
                guard FirstLogin.isPlainPath(bridge) else {
                    requestError = "muxa is at \(bridge) on \(host.title). A path with spaces or symbols cannot go into this device's key. Install it into ~/.local/bin."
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
            requestError = "The host refused the password. Check the user and password."
            return
        } catch {
            requestError = Self.describe(error)
            return
        }
        closeInstall()
        if let firstCheck { connection(.saved(id)).hostCheck = firstCheck }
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
        requestError = nil
        await setUpKey(on: sheet.id, password: password)
        guard var still = installNeeded else { return }
        still.running = false
        if let why = requestError, still.stopped == nil, why != Self.notInstalled(sheet.host) {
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

    private static func notInstalled(_ host: String) -> String { "muxa is not installed on \(host)." }

    /// The `authorized_keys` line for this device, to add by hand.
    func authorizedKeyLine(command: String) -> String? {
        guard let key = try? ClientKeyStore.loadOrCreate() else { return nil }
        return try? KeySetup.authorizedLine(for: key, command: command, comment: Self.keyComment)
    }

    // MARK: Start Task's host

    /// The host Start Task picks when the place it opened from names none.
    var lastStartHost: HostRef? {
        get {
            let stable = UserDefaults.standard.string(forKey: Self.lastStartKey)
            return shown.first { $0.key.stable == stable }?.key
        }
        set { UserDefaults.standard.set(newValue?.stable, forKey: Self.lastStartKey) }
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

    /// Settings of the host in scope; an empty model while none is connected.
    var settings: SettingsModel { scope?.settings ?? noSettings }
}

/// App-wide numbers for one host's chat, Reader or channel numbers.
struct Handles {
    private var next: UInt32 = 0
    private var raws: [UInt32: (key: HostRef, raw: UInt32)] = [:]

    mutating func make(_ key: HostRef, _ raw: UInt32) -> UInt32 {
        if let found = raws.first(where: { $0.value.key == key && $0.value.raw == raw }) { return found.key }
        next += 1
        raws[next] = (key, raw)
        return next
    }

    func raw(_ handle: UInt32) -> (key: HostRef, raw: UInt32)? { raws[handle] }

    func handle(_ key: HostRef, _ raw: UInt32) -> UInt32? {
        raws.first { $0.value.key == key && $0.value.raw == raw }?.key
    }

    mutating func remove(_ handle: UInt32) { raws[handle] = nil }

    mutating func drop(_ key: HostRef) { raws = raws.filter { $0.value.key != key } }

    var all: [(handle: UInt32, key: HostRef, raw: UInt32)] { raws.map { ($0.key, $0.value.key, $0.value.raw) } }
}
