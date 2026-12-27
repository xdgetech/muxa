package tech.xdge.muxa.app.next

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.FloatingActionButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import tech.xdge.muxa.app.ui.Icons
import tech.xdge.muxa.app.ui.LocalPhoneLayout
import tech.xdge.muxa.app.ui.Palette
import tech.xdge.muxa.app.ui.PrimaryButton
import tech.xdge.muxa.app.ui.StateColors
import tech.xdge.muxa.app.ui.Theme
import tech.xdge.muxa.v2.BotWork

/**
 * Bots (ADR 0086): a main place in place of Routines. Every shown host's Bots by (Workspace, host), then
 * the Routines without a Bot (ADR 0109 addendum 2); a phone shows the list or one Bot's page, a tablet
 * both. It reads each connected host's settings itself, and again when that host's Inbox changes, since
 * an applied proposal changes them. A host not connected keeps its Bots as last read, dimmed and read-only.
 */
@Composable
fun BotsScreen(model: NextModel, nav: Nav) {
    val hosts = model.connections.list.filter { it.sameAs == null }
    // By connection, not key: a host connected again is a new connection with its own client.
    val editors = remember(model) { mutableMapOf<HostConnection, SettingsEditor>() }
    for (c in hosts) {
        val editor = editors.getOrPut(c) { SettingsEditor(model.settingsHostOf(c.key)) { c.isConnected } }
        key(c.key) {
            LaunchedEffect(editor, c.isConnected, c.inbox.revision) { if (c.isConnected) editor.load() }
            LaunchedEffect(c, c.isConnected) { if (c.isConnected) model.refreshRoutines(c.key) }
        }
    }
    val editorOf = { key: String? -> hosts.firstOrNull { it.key == key }?.let { editors[it] } }
    var creating by remember { mutableStateOf(false) }
    val entries = hosts.flatMap { c -> botEntries(editors[c]?.settings, c.qInbox, c.qTerminals, c.routines, c.key, c.ordinal) }
    val routines = hosts.flatMap { c -> c.routines.map { HostRoutine(it, c.key, c.ordinal) } }
    val bots = nav.bots
    val entry = entries.firstOrNull { it.pick == bots.pick }
    val routine = routines.firstOrNull { it.id == bots.routine }
    // A talk that sets up a Bot not added yet (ADR 0083) has no page; it shows on its own.
    val loneTalk = model.terminals.firstOrNull { it.id == bots.terminal && it.live }?.takeIf { entry == null }
    val list: @Composable () -> Unit = { BotList(model, hosts, editors, entries, routines, bots) { creating = true } }
    val detail: @Composable (Modifier) -> Unit = { m ->
        Box(m) {
            when {
                entry != null -> BotPage(model, nav, editorOf(entry.host) ?: return@Box, entry)
                loneTalk != null && bots.pick != null -> BotConversation(model, bots.pick ?: return@Box, loneTalk) { bots.back() }
                routine != null -> RoutinePane(model, routine.routine, routine.host)
                // A Bot just added shows once the settings are read again.
                bots.pick != null -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
                else -> Empty("Select a Bot")
            }
        }
    }
    if (LocalPhoneLayout.current) {
        if (bots.pick == null && routine == null) {
            Box(Modifier.fillMaxSize()) {
                PhoneTabs(nav) {
                    LargeTitle("Bots")
                    Box(Modifier.weight(1f)) { list() }
                }
                NewBotButton(Modifier.align(Alignment.BottomEnd).padding(end = 18.dp, bottom = 92.dp)) { creating = true }
            }
        } else {
            BackHandler { bots.back() }
            Column(Modifier.fillMaxSize()) {
                if (routine != null || (entry == null && loneTalk == null)) {
                    IconButton({ bots.back() }, Modifier.padding(start = 4.dp).testTag("bots.back")) {
                        Icon(Icons.backChevron, "Bots", tint = Palette.accent)
                    }
                }
                detail(Modifier.weight(1f).fillMaxWidth())
            }
        }
    } else {
        Row(Modifier.fillMaxSize()) {
            Sidebar(model, nav) {
                Box(Modifier.weight(1f)) {
                    list()
                    NewBotButton(Modifier.align(Alignment.BottomEnd).padding(12.dp)) { creating = true }
                }
            }
            (nav.task ?: detail)(Modifier.weight(1f).fillMaxHeight())
        }
    }
    if (creating) NewBotSheet(model, nav, newBotHost(model, entries, bots), editorOf) { creating = false }
}

/** New Bot, over the end of the list. */
@Composable
private fun NewBotButton(modifier: Modifier, create: () -> Unit) {
    FloatingActionButton(create, modifier.testTag("bots.new"), containerColor = Palette.picked, contentColor = Palette.accent) {
        Icon(Icons.add, "New Bot")
    }
}

/** New Bot's host: the picked Bot's, else the host last used to start a Task, else the scope host. */
private fun newBotHost(model: NextModel, entries: List<BotEntry>, bots: BotNav): String? {
    val connected = model.connections.connected.map { it.key }
    val picked = entries.firstOrNull { it.pick == bots.pick }?.host
    return listOfNotNull(picked, model.connections.lastStartHost, model.scoped?.key).firstOrNull { it in connected }
        ?: connected.firstOrNull()
}

/** The Bots by (Workspace, host), then every host's Routines without a Bot, failed or held ones first. */
@Composable
private fun BotList(
    model: NextModel,
    hosts: List<HostConnection>,
    editors: Map<HostConnection, SettingsEditor>,
    entries: List<BotEntry>,
    routines: List<HostRoutine>,
    bots: BotNav,
    create: () -> Unit,
) {
    val phone = LocalPhoneLayout.current
    val loose = routinesWithoutBotAcross(routines)
    val byOrdinal = hosts.associateBy { it.ordinal }
    val markOf = { ordinal: Int -> if (model.several) byOrdinal[ordinal]?.mark else null }
    LazyColumn(
        Modifier.fillMaxSize().testTag("bots.list"),
        contentPadding = PaddingValues(start = 12.dp, end = 12.dp, top = 4.dp, bottom = 96.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        for (c in hosts) {
            val e = editors[c] ?: continue
            val error = e.loadError?.takeIf { e.settings == null } ?: continue
            item(key = "error-${c.key}") { SettingsNote(if (model.several) "${c.title}: $error" else error) }
        }
        when {
            hosts.isNotEmpty() && hosts.all { editors[it]?.settings == null && editors[it]?.loadError == null } -> item {
                Box(Modifier.fillMaxWidth().padding(24.dp), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
            }
            entries.isEmpty() && hosts.any { editors[it]?.settings != null } -> item { NoBots(create) }
        }
        for (g in botGroups(entries)) {
            val c = byOrdinal[g.ordinal]
            val live = c?.isConnected == true
            item(key = "ws-${g.tag}") { GroupTitle(g.workspace, g.tag, markOf(g.ordinal), c?.takeIf { !live }?.let(::offlineText)) }
            items(g.bots, key = { "bot-${it.tag}" }) { e ->
                BotCard(e, e.pick == bots.pick, live) { bots.pickBot(e) }
            }
        }
        if (loose.isNotEmpty()) {
            item(key = "loose") { GroupTitle("Routines without a Bot", "bots.routines") }
            items(loose, key = { "routine-${it.id}" }) { r ->
                val live = byOrdinal[r.ordinal]?.isConnected == true
                LooseRoutine(r, markOf(r.ordinal), live, r.id == bots.routine) { bots.routine = r.id; bots.pick = null }
            }
        }
        val problems = hosts.flatMap { c -> c.routineProblems.map { c to it } }
        if (problems.isNotEmpty()) {
            item { GroupTitle("Cannot read", "bots.problems") }
            items(problems, key = { (c, p) -> "problem-${c.key}-${p.workspace}" }) { (c, p) ->
                Column(Modifier.padding(horizontal = 6.dp, vertical = 4.dp)) {
                    Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text(p.workspace)
                        markOf(c.ordinal)?.let { HostMark(it) }
                    }
                    Text(p.reason, color = Theme.failure, style = MaterialTheme.typography.labelMedium)
                }
            }
        }
    }
}

/** A group's title, with its host's mark while several hosts are shown, and why its host is not live. */
@Composable
private fun GroupTitle(title: String, tag: String, mark: String? = null, offline: String? = null) {
    Row(
        Modifier.padding(start = 6.dp, top = 10.dp, bottom = 2.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Text(title, Modifier.testTag(tag), style = MaterialTheme.typography.titleSmall, color = Palette.textSecondary)
        mark?.let { HostMark(it, Modifier.testTag("$tag.mark")) }
        offline?.let { Text(it, Modifier.testTag("$tag.offline"), color = Palette.textTertiary, fontSize = 12.sp, maxLines = 1) }
    }
}

@Composable
private fun NoBots(create: () -> Unit) {
    Column(Modifier.fillMaxWidth().padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Text("No Bots yet", fontSize = 18.sp, fontWeight = FontWeight.SemiBold)
        Text(
            "A Bot watches something for you and adds what needs you to the Inbox. It starts with a chat, " +
                "and proposes the Routines you apply.",
            color = Palette.textSecondary,
        )
        PrimaryButton("New Bot", create, Modifier.testTag("bots.empty.new"))
    }
}

/**
 * A Bot as a card: its glyph, name and state, and how much needs you. A Bot of a host not connected is
 * dimmed and counts nothing, since what waits on its host is not known now.
 */
@Composable
private fun BotCard(e: BotEntry, picked: Boolean, live: Boolean, onClick: () -> Unit) {
    val count = if (live) e.work.needsYou.size else 0
    Row(
        Modifier
            .fillMaxWidth()
            .alpha(if (live) 1f else OFFLINE_ALPHA)
            .clip(CARD)
            .background(if (picked) Palette.picked else Palette.raised)
            .semantics { selected = picked }
            .clickable(role = Role.Button, onClick = onClick)
            .padding(horizontal = 14.dp, vertical = 12.dp)
            .testTag(e.tag),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        BotGlyph(e.name, e.bot.enabled, 40)
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(e.name, fontSize = 16.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(
                statusLine(e), fontSize = 13.sp, color = Palette.textTertiary, maxLines = 1, overflow = TextOverflow.Ellipsis,
            )
        }
        if (count > 0) {
            Text(
                "$count", Modifier.background(StateColors.needsYouBackground, RoundedCornerShape(50)).padding(horizontal = 9.dp, vertical = 2.dp)
                    .testTag("${e.tag}.count"),
                color = StateColors.needsYou, fontSize = 13.sp, fontWeight = FontWeight.SemiBold,
            )
        }
    }
}

/** "Needs you", "Running", "Paused", or its description. */
fun statusLine(e: BotEntry): String = when (e.work.status) {
    BotWork.Status.NEEDS_YOU -> "Needs you"
    BotWork.Status.RUNNING -> "Running"
    BotWork.Status.PAUSED -> "Paused"
    BotWork.Status.IDLE -> e.bot.description ?: "Idle"
}

/** The Bot's state as a color: amber when it needs you, green when it runs. */
fun statusColor(s: BotWork.Status): Color = when (s) {
    BotWork.Status.NEEDS_YOU -> StateColors.needsYou
    BotWork.Status.RUNNING -> StateColors.working
    BotWork.Status.PAUSED -> Palette.textTertiary
    BotWork.Status.IDLE -> StateColors.idle
}

/** A Bot's first letter in a rounded square; dimmed while it is turned off. */
@Composable
fun BotGlyph(name: String, enabled: Boolean, size: Int) {
    Box(
        Modifier.size(size.dp).clip(RoundedCornerShape((size * 0.3f).dp)).background(if (enabled) Palette.picked else Palette.control),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            name.take(1).uppercase(), fontSize = (size * 0.42f).sp, fontWeight = FontWeight.SemiBold,
            color = if (enabled) Palette.accent else Palette.textTertiary,
        )
    }
}

@Composable
private fun LooseRoutine(r: HostRoutine, mark: String?, live: Boolean, picked: Boolean, onClick: () -> Unit) {
    RoutineRow(
        r.routine,
        Modifier.alpha(if (live) 1f else OFFLINE_ALPHA).clip(CARD).background(if (picked) Palette.picked else Palette.raised)
            .semantics { selected = picked }.clickable(onClick = onClick),
        tag = HostIds.qualify("routine.${r.routine.name}", r.ordinal),
        mark = mark,
    )
}

private val CARD = RoundedCornerShape(16.dp)

/** As Tasks of a host not connected are dimmed (ADR 0109 §8). */
private const val OFFLINE_ALPHA = 0.55f
