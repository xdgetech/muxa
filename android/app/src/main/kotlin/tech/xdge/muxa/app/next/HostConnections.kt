package tech.xdge.muxa.app.next

import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlin.time.Duration.Companion.seconds
import kotlinx.serialization.SerializationException
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.builtins.serializer
import kotlinx.serialization.json.Json
import tech.xdge.muxa.app.ClientKeyStore
import tech.xdge.muxa.session.HostStore
import tech.xdge.muxa.v2.BotTakes
import tech.xdge.muxa.v2.DemoContent
import tech.xdge.muxa.v2.HostInfo
import tech.xdge.muxa.v2.Inbox
import tech.xdge.muxa.v2.LoopInfo
import tech.xdge.muxa.v2.Paused
import tech.xdge.muxa.v2.Terminal
import java.io.File
import java.io.IOException

/**
 * Every host this app process is connected to (ADR 0109): one [HostConnection] per host, shared by
 * the windows, and the lists merged across them with qualified ids. Main thread only.
 */
class HostConnections(
    val scope: CoroutineScope,
    val hosts: HostStore,
    internal val keys: ClientKeyStore,
    private val clientName: String,
    /** The device's Inbox order across hosts; null keeps it in memory only. */
    private val orderFile: File?,
) {
    /** The connections, in the order the hosts were first connected: the host order of ties. */
    var list: List<HostConnection> by mutableStateOf(emptyList())
        private set

    val handles = Handles()

    /** Each host key's ordinal, for the life of the process, so a qualified id never changes meaning. */
    private val ordinals = mutableMapOf<String, Int>()

    /** The host the user last started a Task on; Start Task's default without a context. */
    var lastStartHost: String? = null

    /** Why the device's Inbox order could not be read or saved; null when it could. */
    var orderError: String? by mutableStateOf(null)
        private set

    /** The device's Inbox order as stable keys ([stableKey]); hosts not connected keep their place in it. */
    private var order: List<String> by mutableStateOf(loadOrder())

    val connected: List<HostConnection> get() = list.filter { it.isConnected }

    /** Marks and per-host lines show only while several hosts are connected (ADR 0109 §5). */
    val several: Boolean get() = list.count { it.sameAs == null } >= 2

    fun connection(key: String?): HostConnection? = list.firstOrNull { it.key == key }

    /** The connection and the bare id behind a qualified id. */
    fun route(qualified: String): Pair<HostConnection, String>? {
        val (raw, ordinal) = HostIds.split(qualified)
        return list.firstOrNull { it.ordinal == ordinal }?.let { it to raw }
    }

    // Connecting

    /**
     * At start and in the foreground: connects every host with its flag, in parallel. A host whose flag
     * was cleared leaves. While the demo runs, it alone is resumed: nothing of it reaches a host.
     */
    fun connectAll() {
        if (list.none { it.demo != null }) {
            val saved = hosts.contents.value.connected
            list.filter { saved.none { s -> s.id == it.key } }.forEach { remove(it) }
            saved.forEach { ensure(it.id, null) }
        }
        list.forEach { c -> scope.launch { c.resumeIfNeeded() } }
    }

    /** Connects a saved host beside the others and keeps its flag. */
    fun connect(id: String): HostConnection {
        val c = add(id)
        scope.launch { c.connect() }
        return c
    }

    /** Keeps [id]'s flag and its connection, not connected yet: a key setup connects it after. */
    fun add(id: String): HostConnection {
        hosts.setConnect(id, true)
        return ensure(id, null)
    }

    /**
     * Try the Demo: the in-app server as one host, or as two with [second], in place of the hosts; their
     * flags stay. [twice] reaches the first demo host a second way, for the UI tests; [empty] makes it a
     * host just set up, for Get started (ADR 0111); [asking] has agents waiting on questions; [text] has a
     * Chat with every kind of text, [images] a long one with images. Each start begins afresh.
     */
    fun startDemo(
        second: Boolean = false, twice: Boolean = false, empty: Boolean = false, asking: Boolean = false, old: Boolean = false, slowBot: Boolean = false,
        text: Boolean = false, images: Boolean = false,
    ) {
        list.forEach(::remove)
        val first = when {
            empty -> DemoContent.EMPTY_HOST
            asking -> DemoContent.ASKING
            old -> DemoContent.STANDARD.copy(botTakes = BotTakes.NOTHING, chatImages = null)
            text -> DemoContent.CHAT_TEXT
            images -> DemoContent.CHAT_IMAGES
            slowBot -> DemoContent.STANDARD.copy(botThinks = 4.seconds)
            else -> DemoContent.STANDARD
        }
        val demos = listOf(DEMO to first) +
            (if (second) listOf(DEMO_SECOND to DemoContent.SECOND) else emptyList()) +
            (if (twice) listOf(DEMO_TWICE to DemoContent.STANDARD) else emptyList())
        for ((key, content) in demos) {
            val c = ensure(key, content)
            scope.launch { c.connect() }
        }
    }

    /** The user disconnects a host: its flag clears and its rows go (ADR 0109 §4, §8). */
    fun disconnect(key: String) {
        val c = connection(key) ?: return
        if (c.demo == null) hosts.setConnect(key, false)
        remove(c)
    }

    suspend fun suspendAll() = coroutineScope {
        list.forEach { launch { it.suspend() } }
    }

    private fun ensure(key: String, demo: DemoContent?): HostConnection = connection(key) ?: HostConnection(
        key, ordinals.getOrPut(key) { ordinals.size }, scope, hosts, keys, clientName, demo, handles, ::claim,
    ).also { c -> list = (list + c).sortedBy { it.ordinal } }

    private fun remove(c: HostConnection) {
        list = list - c
        scope.launch { c.close() }
    }

    /** One connection per host id: a second way to the same daemon is refused. */
    private fun claim(c: HostConnection, info: HostInfo): String? =
        list.firstOrNull { it !== c && it.info?.id == info.id && it.link !is HostConnection.Link.Failed }?.title

    // The merged view

    val terminals: List<Terminal> by derivedStateOf { list.flatMap { it.qTerminals } }
    val paused: List<Paused> by derivedStateOf { list.flatMap { it.qPaused } }
    val loops: Map<String, LoopInfo> by derivedStateOf { list.fold(emptyMap()) { all, c -> all + c.qLoops } }
    val needsYou: List<Terminal> get() = list.flatMap { it.needsYou }

    /** Every host's Inbox, interleaved in the device's order; Done items host by host. */
    val inbox: Inbox by derivedStateOf {
        val parts = list.map { it.qInbox }
        Inbox(
            revision = parts.sumOf { it.revision },
            items = InboxMerge.merge(parts.map { it.items }, order) { stableKey(it.id) },
            done = parts.flatMap { it.done },
            bots = parts.flatMap { it.bots },
        )
    }

    /** The link of the whole: connected while any host is. */
    val link: HostConnection.Link get() {
        val links = list.map { it.link }
        return links.firstOrNull { it == HostConnection.Link.Connected }
            ?: links.firstOrNull { it is HostConnection.Link.Reconnecting }
            ?: links.firstOrNull { it == HostConnection.Link.Connecting }
            ?: links.firstOrNull { it is HostConnection.Link.Failed }
            ?: HostConnection.Link.Offline
    }

    /** A key that survives a restart, unlike a qualified id: the host's key and the bare id. */
    fun stableKey(qualified: String): String = route(qualified)?.let { (c, raw) -> "${c.key}/$raw" } ?: qualified

    /** The device's new order for [qualified], the merged Inbox's ids; hosts not shown keep theirs. */
    fun reorder(qualified: List<String>) {
        val shown = list.map { it.key + "/" }
        val kept = order.filter { k -> shown.none { k.startsWith(it) } }
        order = qualified.map(::stableKey) + kept
        saveOrder()
    }

    private fun loadOrder(): List<String> {
        val file = orderFile ?: return emptyList()
        if (!file.exists()) return emptyList()
        return try {
            json.decodeFromString(ListSerializer(String.serializer()), file.readText())
        } catch (e: IOException) {
            orderError = "The Inbox order could not be read: ${e.message}"
            emptyList()
        } catch (e: SerializationException) {
            orderError = "The Inbox order could not be read: ${e.message}"
            emptyList()
        }
    }

    private fun saveOrder() {
        val file = orderFile ?: return
        try {
            file.parentFile?.mkdirs()
            // Written beside the file and moved over it, so a crash never leaves half a file.
            val tmp = File(file.parentFile, file.name + ".tmp")
            tmp.writeText(json.encodeToString(ListSerializer(String.serializer()), order))
            if (!tmp.renameTo(file)) throw IOException("cannot replace ${file.name}")
            orderError = null
        } catch (e: IOException) {
            orderError = "The Inbox order could not be saved: ${e.message}"
        }
    }

    companion object {
        /** The demo hosts' keys: they have no saved host. */
        const val DEMO = "demo"
        const val DEMO_SECOND = "demo2"
        const val DEMO_TWICE = "demo-twice"
        private val json = Json { ignoreUnknownKeys = true }
    }
}
