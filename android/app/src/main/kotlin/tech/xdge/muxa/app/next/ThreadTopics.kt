package tech.xdge.muxa.app.next

import kotlin.coroutines.cancellation.CancellationException
import tech.xdge.muxa.v2.InboxItem
import tech.xdge.muxa.v2.ReaderContent
import tech.xdge.muxa.v2.ReaderKind
import tech.xdge.muxa.v2.ReaderList
import tech.xdge.muxa.v2.Terminal
import tech.xdge.muxa.v2.ThreadRecord
import tech.xdge.muxa.v2.ThreadTask
import tech.xdge.muxa.v2.V2Request
import tech.xdge.muxa.v2.WorkThread

/** What the top of a Thread's page shows: something that waits for the user, or what happened last (ADR 0132). */
sealed interface ThreadTopic {
    val id: String

    /** The Task's agent behind it; null for the Bot's. */
    val agent: String? get() = null

    data class Item(val item: InboxItem) : ThreadTopic {
        override val id get() = item.id
        override val agent get() = item.terminal
    }

    /** Its agent asks, and no item shows it. */
    data class Asks(val terminal: Terminal) : ThreadTopic {
        override val id get() = terminal.id
        override val agent get() = terminal.id
    }

    /** The plan waits and no item answers it. */
    data object Plan : ThreadTopic {
        override val id = "plan"
    }

    /** An open Task while nothing waits. */
    data class Task(val task: ThreadTask) : ThreadTopic {
        override val id get() = task.terminal
        override val agent get() = task.terminal
    }

    /** No open Task: the Bot has the Thread, or it is done. */
    data object Rest : ThreadTopic {
        override val id = "rest"
    }

    companion object {
        /** Never empty. What asks first, then the items in the Inbox's order. */
        fun of(thread: WorkThread, waits: ThreadWaits, groups: TerminalGroups): List<ThreadTopic> {
            val waiting = waits.agents.map(::Asks) + waits.items.map(::Item) + listOfNotNull(Plan.takeIf { waits.plan })
            if (waiting.isNotEmpty()) return waiting
            val open = if (thread.done) emptyList() else thread.tasks.filterNot { it.closed }
            val (working, rest) = open.partition { t -> groups.tasks.any { it.id == t.terminal && groups.stateOf(it) == TaskState.WORKING } }
            return (working.reversed() + rest.reversed()).map(::Task).ifEmpty { listOf(Rest) }
        }
    }
}

/** The live agent that asks with a menu, so text cannot reach it. */
fun NextModel.asking(topic: ThreadTopic): Terminal? = when (topic) {
    is ThreadTopic.Asks -> topic.terminal
    is ThreadTopic.Item -> if (topic.item.waiting) terminals.firstOrNull { it.id == topic.item.terminal && it.live } else null
    else -> null
}

fun WorkThread.titleOf(topic: ThreadTopic): String = tasks.firstOrNull { it.terminal == topic.agent }?.title ?: "Workspace Bot"

/** Gives the user's text to whom the topic is about; false when it was not sent, with the error shown. [images]: what the Bot's host keeps for the message. */
suspend fun NextModel.tell(text: String, topic: ThreadTopic, thread: WorkThread, images: List<String> = emptyList()): Boolean = when (topic) {
    is ThreadTopic.Item -> {
        inboxNow(V2Request.InboxRequestChanges(topic.item.id, text, images))
        requestError == null
    }
    is ThreadTopic.Asks -> tellTask(text, topic.terminal.id)
    is ThreadTopic.Task -> tellTask(text, topic.task.terminal)
    ThreadTopic.Plan, ThreadTopic.Rest -> botPlace(thread)?.let { tellWorkspaceBot(text, it, thread.id, images = images) } ?: false
}

/** A message to a Task's agent, which starts again when it ended or paused. */
suspend fun NextModel.tellTask(text: String, terminal: String): Boolean {
    val (conn, raw) = connections.route(terminal) ?: return false.also { requestError = "Not connected." }
    var sent = false
    request(conn) { c, client ->
        val t = client.taskMessage(text, raw)
        if (c.terminals.none { it.id == t.id }) c.terminals += t
        sent = true
    }
    return sent
}

/** Where the Bot of the Thread's Workspace is; null on a host without one. */
fun NextModel.botPlace(thread: WorkThread): WorkspaceBotPlace? {
    val host = hostOf(thread.id)?.key ?: return null
    return thread.workspace?.let { WorkspaceBotPlace(host, it) }?.takeIf { it in workspaceBotPlaces }
}

fun NextModel.taskSeed(thread: WorkThread) = TaskSeed(workspace = thread.workspace, host = hostOf(thread.id)?.key, thread = thread)

/** The Thread's log and outputs; null when the host refused, with the error shown. */
suspend fun NextModel.threadRecord(id: String): ThreadRecord? {
    val (c, raw) = connections.route(id) ?: return null
    var record: ThreadRecord? = null
    request(c) { _, client ->
        record = client.thread(raw).let { r ->
            ThreadRecord(
                r.thread.qualified(c),
                r.log.map { e -> e.copy(terminal = e.terminal?.let(c::qualify)) },
                r.outputs.map { it.copy(terminal = c.qualify(it.terminal)) },
            )
        }
    }
    return record
}

/** One file of the Thread's outputs. The error is the file's, not the page's. */
suspend fun NextModel.threadOutput(thread: String, terminal: String, path: String): Result<ReaderContent> {
    val (c, raw) = connections.route(thread) ?: return Result.failure(IllegalStateException("Not connected."))
    val task = connections.route(terminal)?.second
    val client = c.client
    if (task == null || client == null) return Result.failure(IllegalStateException("Not connected."))
    return try {
        Result.success(client.threadOutput(raw, task, path))
    } catch (e: CancellationException) {
        throw e
    } catch (e: Exception) {
        Result.failure(e)
    }
}

/**
 * The changes in a Task's place; null outside a repo, which the host refuses. Not `readerList`: its
 * refusal would show as the page's error.
 */
suspend fun NextModel.changesList(terminal: String): ReaderList? {
    val (c, raw) = connections.route(terminal) ?: return null
    return try {
        c.client?.readerList(raw, ReaderKind.CHANGES)
    } catch (e: CancellationException) {
        throw e
    } catch (_: Exception) {
        null
    }
}
