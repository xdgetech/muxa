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
    /// Why the last request failed, shown until the next one.
    var requestError: String?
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
    /// `-demo2` adds Studio, `-demo-twice` reaches Demo's host a second way.
    static func demoHosts(_ args: [String]) -> [Int]? {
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
    private func connection(_ key: HostRef) -> HostConnection {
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
            return DemoChannel(content: n == 2 ? .second : .standard)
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

    /// Logs in once with the password to add this device's key, restricted to
    /// the bridge, then connects. The password is not kept.
    func setUpKey(on id: UUID, password: String) async {
        guard let host = hosts.host(id) else { return }
        trustHost = id
        addingKey = true
        defer { addingKey = false }
        do {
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
        await connect(to: id)
    }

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
        case V2Error.refused(_, let message): return message
        case V2Error.lost(let why): return "The connection was lost: \(why)"
        case TransportError.notAuthorized: return "The host refused this device's key. Add it in Settings."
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
