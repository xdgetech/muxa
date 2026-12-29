import Foundation
import MuxaV2

/// What the top of a Thread's page shows: something that waits for the user, or
/// what happened last (ADR 0132).
enum ThreadTopic: Identifiable, Equatable {
    case item(InboxItem)
    /// Its agent asks, and no item shows it.
    case agent(Terminal)
    /// The plan waits and no item answers it.
    case plan
    /// An open Task while nothing waits.
    case task(ThreadTask)
    /// No open Task: the Bot has the Thread, or it is done.
    case rest

    var id: String {
        switch self {
        case .item(let i): i.id
        case .agent(let t): t.id
        case .plan: "plan"
        case .task(let t): t.terminal
        case .rest: "rest"
        }
    }
}

extension NextModel {
    /// Never empty. What asks first, then the items in the Inbox's order.
    func cards(of thread: WorkThread) -> [ThreadTopic] {
        let waits = waits(of: thread)
        let waiting = waits.agents.map(ThreadTopic.agent) + waits.items.map(ThreadTopic.item) + (waits.plan ? [.plan] : [])
        if !waiting.isEmpty { return waiting }
        let open = thread.isDone ? [] : thread.tasks.filter { !$0.isClosed }
        let working = open.filter { t in focusTasks.contains { $0.id == t.terminal && taskState($0) == .working } }
        let rest = open.filter { !working.contains($0) }
        let tasks = (working.reversed() + rest.reversed()).map(ThreadTopic.task)
        return tasks.isEmpty ? [.rest] : tasks
    }

    /// The Task's agent behind a card; nil for the Bot's.
    func agentID(of card: ThreadTopic) -> String? {
        switch card {
        case .item(let i): i.terminal
        case .agent(let t): t.id
        case .task(let t): t.terminal
        case .plan, .rest: nil
        }
    }

    /// The live agent that asks with a menu, so text cannot reach it.
    func asking(_ card: ThreadTopic) -> Terminal? {
        switch card {
        case .agent(let t): t
        case .item(let i) where i.isWaiting: terminals.first { $0.id == i.terminal && $0.live }
        default: nil
        }
    }

    func topic(of card: ThreadTopic) -> MessageDraft.Topic { .init(card: card.id, agent: agentID(of: card)) }

    /// The card an unsent text is about; when it is gone, another one of the same agent.
    func card(about topic: MessageDraft.Topic?, in cards: [ThreadTopic]) -> ThreadTopic? {
        guard let topic else { return nil }
        return cards.first { $0.id == topic.card } ?? cards.first { topic.agent != nil && agentID(of: $0) == topic.agent }
    }

    func title(of card: ThreadTopic, in thread: WorkThread) -> String {
        agentID(of: card).flatMap { id in thread.tasks.first { $0.terminal == id }?.title } ?? "Workspace Bot"
    }

    /// Gives the user's text to whom the card is about; false when it was not sent, with `requestError` set.
    /// `images`: what the Bot's host keeps for the message; for a Task the paths are in the text.
    func tell(_ text: String, images: [String] = [], about card: ThreadTopic, in thread: WorkThread) async -> Bool {
        switch card {
        case .item(let item):
            return await act(.inboxRequestChanges(item: item.id, comment: text, images: images))
        case .agent(let t): return await tellTask(text, t.id)
        case .task(let t): return await tellTask(text, t.terminal)
        case .plan, .rest:
            guard let place = botPlace(of: thread) else { return false }
            return await tellWorkspaceBot(text, in: place, thread: thread.id, images: images)
        }
    }

    /// A message to a Task's agent, which starts again when it ended or paused.
    func tellTask(_ text: String, _ terminal: String) async -> Bool {
        var sent = false
        await run(on: terminal) { c, client, raw in
            let t = try await client.taskMessage(text, to: raw)
            if !c.terminals.contains(where: { $0.id == t.id }) { c.terminals.append(t) }
            sent = true
        }
        return sent
    }

    /// Runs an Inbox request; false when the host refused, with `requestError` set.
    func act(_ r: V2Request) async -> Bool {
        await inbox(r)
        return requestError == nil
    }

    /// Where the Bot of the Thread's Workspace is; nil on a host without one.
    func botPlace(of thread: WorkThread) -> WorkspaceBotPlace? {
        guard let workspace = thread.workspace, let host = hostRef(of: thread.id) else { return nil }
        let place = WorkspaceBotPlace(host: host, workspace: workspace)
        return workspaceBotPlaces.contains(place) ? place : nil
    }

    /// The Thread's log and outputs; nil when the host refused, with `requestError` set.
    func threadRecord(_ id: String) async -> ThreadRecord? {
        var record: ThreadRecord?
        await run(on: id) { c, client, raw in
            var r = try await client.thread(raw)
            r.thread = self.qualified(r.thread, c)
            for i in r.log.indices { r.log[i].terminal = r.log[i].terminal.map { self.qualify($0, c.key) } }
            r.outputs = r.outputs?.map { o in
                var o = o
                o.terminal = self.qualify(o.terminal, c.key)
                return o
            }
            record = r
        }
        return record
    }

    /// One file of the Thread's outputs. The error is the file's, not the page's.
    func threadOutput(_ thread: String, terminal: String, path: String) async -> Result<ReaderContent, ReaderFolderError> {
        guard let (c, raw) = resolve(thread), let task = resolve(terminal)?.1, let client = c.client else {
            return .failure(ReaderFolderError(message: "Not connected."))
        }
        do {
            return .success(try await client.threadOutput(raw, terminal: task, path: path))
        } catch {
            return .failure(ReaderFolderError(message: Self.describe(error)))
        }
    }

    /// The changes in a Task's place; nil outside a repo, which the host refuses.
    /// Not `readerList`: its refusal would show as the page's error.
    func changesList(_ terminal: String) async -> ReaderList? {
        guard let (c, raw) = resolve(terminal), let client = c.client else { return nil }
        return try? await client.readerList(raw, kind: .changes)
    }
}
