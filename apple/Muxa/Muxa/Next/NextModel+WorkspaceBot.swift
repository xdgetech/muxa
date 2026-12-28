import Foundation
import MuxaV2
import Observation

/// A Workspace on its host: whose Bot the user writes to (ADR 0124).
struct WorkspaceBotPlace: Hashable {
    let host: HostRef
    let workspace: String
}

/// What opens the Workspace Bot's sheet. Without a place it opens on the last one used.
struct WorkspaceBotLink: Identifiable, Equatable {
    var place: WorkspaceBotPlace?
    /// The qualified id of the Thread the message is about.
    var thread: String?

    var id: String { [place?.host.stable, place?.workspace, thread].compactMap { $0 }.joined(separator: "/") }
}

extension NextModel {
    /// The Workspaces of every connected host with Workspace Bots.
    var workspaceBotPlaces: [WorkspaceBotPlace] {
        shown.filter { $0.isConnected && $0.workspaceBots != nil }.flatMap { c in
            c.workspaceList.map { WorkspaceBotPlace(host: c.key, workspace: $0.name) }
        }
    }

    func workspaceBotLink(for t: Terminal) -> WorkspaceBotLink? {
        guard t.isWorkspaceBot, let host = hostRef(of: t.id), let workspace = t.labels["muxa.workspace"] else { return nil }
        return WorkspaceBotLink(place: WorkspaceBotPlace(host: host, workspace: workspace))
    }

    /// The Bot's live agent; nil before the first message, or when it ended.
    func workspaceBot(in place: WorkspaceBotPlace) -> Terminal? {
        terminals.first {
            $0.live && $0.isWorkspaceBot && $0.labels["muxa.workspace"] == place.workspace && hostRef(of: $0.id) == place.host
        }
    }

    /// What a Project's page shows of the Bot. In a Workspace without Projects the only page stands for all of it.
    func botScope(of p: ProjectPlace) -> BotScope {
        p.project == nil && projectSpecs(in: p.at).isEmpty ? .workspace : .project(p.project)
    }

    /// The last `count` things the Bot did in the scope, the newest first, with qualified ids.
    func workspaceBotActions(in place: WorkspaceBotPlace, _ scope: BotScope, newest count: Int) -> [WorkspaceBotAction] {
        guard let c = connections[place.host] else { return [] }
        let all = c.workspaceBots?.first { $0.workspace == place.workspace }?.actions ?? []
        var own = scope
        if case let .thread(id) = scope { own = .thread(resolve(id)?.1 ?? id) }
        return all.newest(count, in: own, threads: c.threads).map { a in
            var a = a
            a.thread = a.thread.map { qualify($0, place.host) }
            a.terminal = a.terminal.map { qualify($0, place.host) }
            return a
        }
    }

    /// The open Threads a message can be about, the newest first.
    func openThreads(in place: WorkspaceBotPlace) -> [WorkThread] {
        guard let c = connections[place.host] else { return [] }
        return c.threads.filter { !$0.isDone && $0.workspace == place.workspace }.map { qualified($0, c) }
    }

    /// What goes with a message to a Bot on `host`.
    func botTakes(on host: HostRef?) -> BotTakes { host.flatMap { connections[$0] }?.botTakes ?? .nothing }

    /// Keeps a file on the host for a message to a Bot; nil when it did not go, with `requestError` set.
    func keepImage(_ data: Data, name: String, on host: HostRef) async -> String? {
        guard fitsUpload(data, name: name) else { return nil }
        var kept: String?
        await run(host) { _, client in kept = try await client.messageImage(data, name: name) }
        return kept
    }

    /// Sends the message; false when the host refused it, with `requestError` set.
    /// A new Thread of it goes into `project`, where the user wrote it.
    func tellWorkspaceBot(_ text: String, in place: WorkspaceBotPlace, thread: String?, project: String? = nil,
                          images: [String] = []) async -> Bool {
        var sent = false
        await run(place.host) { c, client in
            let raw = thread.flatMap { self.resolve($0)?.1 }
            let t = try await client.workspaceMessage(text, to: place.workspace, thread: raw, project: project, images: images)
            if !c.terminals.contains(where: { $0.id == t.id }) { c.terminals.append(t) }
            sent = true
        }
        if sent, thread == nil { said[ProjectPlace(at: place, project: project)] = text.isEmpty ? "Image" : text }
        return sent
    }
}
