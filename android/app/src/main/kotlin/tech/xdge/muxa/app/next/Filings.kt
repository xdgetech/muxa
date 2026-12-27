package tech.xdge.muxa.app.next

import tech.xdge.muxa.v2.Filing
import tech.xdge.muxa.v2.FilingPlace

/** A message without a place (ADR 0128), on the host that looks for it. [host] is a connection's key. */
data class HostFiling(val host: String, val filing: Filing) {
    val id: String get() = "$host/${filing.id}"
    val project: ProjectPlace? get() = filing.place?.let { ProjectPlace(WorkspaceBotPlace(host, it.workspace), it.project) }
}

/** The text, and how many images go with it. */
val Filing.summary: String
    get() = listOfNotNull(text.ifEmpty { null }, imageCount(images.size)).joinToString(" · ")

fun imageCount(n: Int): String? = when (n) {
    0 -> null
    1 -> "1 image"
    else -> "$n images"
}

val FilingPlace.title: String get() = project?.let { "$it · $workspace" } ?: workspace

/**
 * The connected hosts that take a message without a place. One with a single Workspace needs no
 * filing, so an older host does too.
 */
val NextModel.writableHosts: List<HostConnection>
    get() = connections.connected.filter { c ->
        c.workspaceBots != null && c.workspaceList.isNotEmpty() && (c.filings != null || c.workspaceList.size == 1)
    }

/** What waits for its place, and where the messages of this run went. */
val NextModel.filingsShown: List<HostFiling>
    get() = connections.list.filter { it.sameAs == null }
        .flatMap { c -> c.filings.orEmpty().map { HostFiling(c.key, it) } }
        .filter { !it.filing.isSent || it.id in filedHere }

/** Gives the message to the host, which finds the Workspace; false when it refused, with the error shown. */
suspend fun NextModel.fileMessage(text: String, host: HostConnection, images: List<String> = emptyList()): Boolean {
    val only = host.workspaceList.firstOrNull()
    if (host.filings == null && only != null) return tellWorkspaceBot(text, WorkspaceBotPlace(host.key, only.name), null, images = images)
    var filed = false
    request(host) { c, client ->
        keep(client.fileMessage(text, images), c)
        filed = true
    }
    return filed
}

/** The user picked the place, also while the host still looks. */
suspend fun NextModel.sendFiling(f: HostFiling, place: FilingPlace) =
    request(connections.connection(f.host)) { c, client -> keep(client.sendFiling(f.filing.id, place), c) }

suspend fun NextModel.dropFiling(f: HostFiling) = request(connections.connection(f.host)) { c, client ->
    client.dropFiling(f.filing.id)
    c.filings = c.filings?.filter { it.id != f.filing.id }
}

/** Every place of the host, for a message that fits none of the choices. */
fun NextModel.filingPlaces(host: String): List<FilingPlace> = connections.connection(host)?.workspaceList.orEmpty().flatMap { w ->
    listOf(FilingPlace(w.name)) + w.projects.map { FilingPlace(w.name, it.name) }
}

/** The reply and the `filings` notification can come in any order. */
private fun NextModel.keep(filing: Filing, c: HostConnection) {
    filedHere = filedHere + HostFiling(c.key, filing).id
    val all = c.filings ?: return
    c.filings = if (all.none { it.id == filing.id }) all + filing else all.map { if (it.id == filing.id && !it.isSent) filing else it }
}
