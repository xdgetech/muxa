import MuxaV2

/// A message without a place (ADR 0128), on the host that looks for it.
struct HostFiling: Identifiable, Equatable {
    let host: HostRef
    let filing: Filing

    var id: String { "\(host.stable)/\(filing.id)" }
}

extension NextModel {
    /// The connected hosts that take a message without a place. One with a
    /// single Workspace needs no filing, so an older host does too.
    var writableHosts: [HostRef] {
        shown.filter { c in
            c.isConnected && c.workspaceBots != nil && !c.workspaceList.isEmpty
                && (c.filings != nil || c.workspaceList.count == 1)
        }.map(\.key)
    }

    func hasFilings(_ host: HostRef) -> Bool { connections[host]?.filings != nil }

    /// What waits for its place, and where the messages of this run went.
    var filingsShown: [HostFiling] {
        shown.flatMap { c in (c.filings ?? []).map { HostFiling(host: c.key, filing: $0) } }
            .filter { !$0.filing.isSent || filedHere.contains($0.id) }
    }

    /// Gives the message to the host, which finds the Workspace; false when it refused.
    func fileMessage(_ text: String, images: [String] = [], on host: HostRef) async -> Bool {
        if let c = connections[host], c.filings == nil, let only = c.workspaceList.first {
            return await tellWorkspaceBot(text, in: WorkspaceBotPlace(host: host, workspace: only.name), thread: nil, images: images)
        }
        var filed = false
        await run(host) { c, client in
            self.keep(try await client.fileMessage(text, images: images), on: c)
            filed = true
        }
        return filed
    }

    /// The user picked the place, also while the host still looks.
    func send(_ f: HostFiling, to place: FilingPlace) async {
        await run(f.host) { c, client in self.keep(try await client.sendFiling(f.filing.id, to: place), on: c) }
    }

    func drop(_ f: HostFiling) async {
        await run(f.host) { c, client in
            try await client.dropFiling(f.filing.id)
            c.filings?.removeAll { $0.id == f.filing.id }
        }
    }

    /// Every place of the host, for a message that fits none of the choices.
    func filingPlaces(on host: HostRef) -> [FilingPlace] {
        (connections[host]?.workspaceList ?? []).flatMap { w in
            [FilingPlace(workspace: w.name)] + w.projects.map { FilingPlace(workspace: w.name, project: $0.name) }
        }
    }

    /// The reply and the `filings` notification can come in any order.
    private func keep(_ filing: Filing, on c: HostConnection) {
        let f = HostFiling(host: c.key, filing: filing)
        filedHere.insert(f.id)
        if let at = c.filings?.firstIndex(where: { $0.id == filing.id }) {
            if c.filings?[at].isSent == false { c.filings?[at] = filing }
        } else {
            c.filings?.append(filing)
        }
    }
}

extension HostFiling {
    var project: ProjectPlace? {
        filing.place.map { ProjectPlace(at: WorkspaceBotPlace(host: host, workspace: $0.workspace), project: $0.project) }
    }
}

extension FilingPlace {
    var title: String { project.map { "\($0) · \(workspace)" } ?? workspace }
}

extension Filing {
    /// The text, and how many images go with it.
    var summary: String {
        let images = images?.count ?? 0
        let count = images == 0 ? [] : [images == 1 ? "1 image" : "\(images) images"]
        return ([text].filter { !$0.isEmpty } + count).joined(separator: " · ")
    }
}
