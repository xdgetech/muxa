package tech.xdge.muxa.app.next

import tech.xdge.muxa.v2.BotScope
import tech.xdge.muxa.v2.BotTakes
import tech.xdge.muxa.v2.MessageImages
import tech.xdge.muxa.v2.Terminal
import tech.xdge.muxa.v2.WorkThread
import tech.xdge.muxa.v2.WorkspaceBotAction
import tech.xdge.muxa.v2.isWorkspaceBot
import tech.xdge.muxa.v2.newest

/** A Workspace on its host: whose Bot the user writes to (ADR 0124). [host] is a connection's key. */
data class WorkspaceBotPlace(val host: String, val workspace: String)

/** What opens the Workspace Bot's sheet: null [place] is the last one used, [thread] the qualified id of the one a message is about. */
data class WorkspaceBotLink(val place: WorkspaceBotPlace? = null, val thread: String? = null)

/** The Workspaces of every connected host with Workspace Bots. */
val NextModel.workspaceBotPlaces: List<WorkspaceBotPlace>
    get() = connections.connected.filter { it.workspaceBots != null }.flatMap { c -> c.workspaceList.map { WorkspaceBotPlace(c.key, it.name) } }

fun NextModel.workspaceBotLink(t: Terminal): WorkspaceBotLink? {
    val workspace = t.labels["muxa.workspace"]
    val host = hostOf(t.id)?.key
    return if (!t.isWorkspaceBot || workspace == null || host == null) null else WorkspaceBotLink(WorkspaceBotPlace(host, workspace))
}

/** The Bot's live agent; null before the first message, or when it ended. */
fun NextModel.workspaceBot(place: WorkspaceBotPlace): Terminal? = terminals.firstOrNull {
    it.live && it.isWorkspaceBot && it.labels["muxa.workspace"] == place.workspace && hostOf(it.id)?.key == place.host
}

/** What a Project's page shows of the Bot. In a Workspace without Projects the only page stands for all of it. */
fun NextModel.botScope(p: ProjectPlace): BotScope =
    if (p.project == null && projectSpecs(p.at).isEmpty()) BotScope.Workspace else BotScope.Project(p.project)

/** The last [count] things the Bot did in the scope, the newest first, with qualified ids. */
fun NextModel.workspaceBotActions(place: WorkspaceBotPlace, scope: BotScope, count: Int): List<WorkspaceBotAction> {
    val c = connections.connection(place.host) ?: return emptyList()
    val actions = c.workspaceBots?.firstOrNull { it.workspace == place.workspace }?.actions.orEmpty()
    val own = if (scope is BotScope.Thread) BotScope.Thread(connections.route(scope.id)?.second ?: scope.id) else scope
    return actions.newest(count, own, c.threads).map { it.copy(thread = it.thread?.let(c::qualify), terminal = it.terminal?.let(c::qualify)) }
}

/** The open Threads a message can be about, the newest first. */
fun NextModel.openThreads(place: WorkspaceBotPlace): List<WorkThread> {
    val c = connections.connection(place.host) ?: return emptyList()
    return c.threads.filter { !it.done && it.workspace == place.workspace }.map { it.qualified(c) }
}

/** What goes with a message to a Bot on [host]. */
fun NextModel.botTakes(host: String?): BotTakes = host?.let(connections::connection)?.botTakes ?: BotTakes.NOTHING

/** Keeps a file on the host for a message to a Bot; null when it did not go, with the error shown. */
suspend fun NextModel.keepImage(data: ByteArray, name: String, host: String): String? {
    if (!fitsUpload(data, name)) return null
    var kept: String? = null
    request(connections.connection(host)) { _, client -> kept = client.messageImage(data, name) }
    return kept
}

/** Sends the message; false when the host refused it, with the error shown. A new Thread of it goes into [project], where the user wrote it. */
suspend fun NextModel.tellWorkspaceBot(
    text: String, place: WorkspaceBotPlace, thread: String?, project: String? = null, images: List<String> = emptyList(),
): Boolean {
    var sent = false
    request(connections.connection(place.host)) { c, client ->
        val t = client.workspaceMessage(text, place.workspace, thread?.let { connections.route(it)?.second }, project, images)
        if (c.terminals.none { it.id == t.id }) c.terminals += t
        sent = true
    }
    if (sent && thread == null) said = said + (ProjectPlace(place, project) to text.ifEmpty { MessageImages.count(images).orEmpty() })
    return sent
}

/** What the Bot did, in words; a kind a newer host added stays as it is. */
val WorkspaceBotAction.heading: String
    get() = when (kind) {
        "start-task" -> if (error == null) "Started “$title”" else "Did not start “$title”"
        "reply" -> if (error == null) "Replied to “$title”" else "Did not reply to “$title”"
        "plan" if error == null -> "Proposed a plan: “$title”"
        "accept" if error == null -> "Accepted “$title”"
        "change" if error == null -> "Asked for a change in “$title”"
        "ask" if error == null -> "Asks you about “$title”"
        "report" if error == null -> "Finished “$title”"
        else -> "$kind $title"
    }
