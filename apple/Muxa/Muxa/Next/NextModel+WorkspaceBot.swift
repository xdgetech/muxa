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

    /// What the Bot did last, the newest first, with qualified ids.
    func workspaceBotActions(in place: WorkspaceBotPlace) -> [WorkspaceBotAction] {
        let all = connections[place.host]?.workspaceBots?.first { $0.workspace == place.workspace }?.actions ?? []
        return all.reversed().map { a in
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

    /// Why a message to a Bot on `host` takes no image; nil when it does.
    func imageRefusal(on host: HostRef?) -> String? {
        if host.flatMap({ connections[$0] })?.botTakesImages == true { return nil }
        return "This host cannot give the Bot an image. Update muxa on the host, or add the image in a Task's Chat."
    }

    /// Keeps an image on the host for a message to a Bot; nil when it did not go, with `requestError` set.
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
