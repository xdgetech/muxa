package tech.xdge.muxa.app.next

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import tech.xdge.muxa.app.ui.Icons
import tech.xdge.muxa.app.ui.LinkButton
import tech.xdge.muxa.app.ui.Palette
import tech.xdge.muxa.v2.answerTo

/**
 * A Project (ADR 0128): its Threads, and the chat of its Workspace's Bot. The message field stays
 * below, with the answer to what was sent from here.
 */
@Composable
fun ProjectPage(model: NextModel, nav: Nav, place: ProjectPlace, modifier: Modifier) {
    // Settings may have changed the Projects since.
    LaunchedEffect(place.at.host) { model.workspaces(place.at.host) }
    val bot = model.workspaceBot(place.at)
    // One conversation for the Chat and the answer above the field.
    val chat = bot?.let { key(it.id) { rememberChat(model, it) } }
    Column(modifier.imePadding(), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Header(model, nav, place)
        Segmented(
            listOf(Segment("Threads", "project.threads"), Segment("Chat", "project.chat")),
            if (nav.work.chat) 1 else 0, { nav.work.chat = it == 1 }, Modifier.fillMaxWidth().padding(horizontal = 16.dp),
        )
        if (nav.work.chat) {
            Column(Modifier.weight(1f).padding(start = 16.dp, end = 16.dp, bottom = 10.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Text(
                    "The Bot's conversation for ${place.at.workspace}. It covers all of the Workspace's Projects.",
                    Modifier.testTag("project.chat.note"), fontSize = 12.5.sp, color = Palette.textTertiary,
                )
                WorkspaceBotTalk(model, place.at, null, chat, nav.open, place.project)
            }
        } else {
            Threads(model, nav, place)
            Column(Modifier.fillMaxWidth().topBorder().padding(horizontal = 16.dp, vertical = 10.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                model.said[place]?.let { said -> Answer(model, place, said, chat) { nav.work.chat = true } }
                BotMessageField(model, MessageTarget.InProject(place), nav.newTask, openChat = { nav.work.chat = true })
            }
        }
    }
}

@Composable
private fun Header(model: NextModel, nav: Nav, place: ProjectPlace) {
    val spec = model.projectSpecs(place.at).firstOrNull { it.name == place.project }
    val about = listOfNotNull(model.titleOf(place.at).takeIf { model.workPlaces.size > 1 && it != model.titleOf(place) }, spec?.description)
    Row(Modifier.padding(start = 16.dp, end = 4.dp, top = 8.dp)) {
        Column(Modifier.weight(1f).padding(top = 4.dp)) {
            Text(model.titleOf(place), Modifier.testTag("project.title"), fontSize = 22.sp, fontWeight = FontWeight.Bold)
            if (about.isNotEmpty()) Text(about.joinToString(" · "), fontSize = 13.5.sp, color = Palette.textSecondary)
            spec?.repos?.takeIf { it.isNotEmpty() }?.let {
                Text("Repos: ${it.joinToString(", ")}", fontSize = 13.5.sp, color = Palette.textSecondary)
            }
        }
        IconButton({ nav.workspaceSettings(place.at) }, Modifier.testTag("project.settings")) {
            Icon(Icons.settings, "Project Settings", tint = Palette.textSecondary)
        }
    }
}

@Composable
private fun ColumnScope.Threads(model: NextModel, nav: Nav, place: ProjectPlace) {
    var showDone by rememberSaveable { mutableStateOf(false) }
    val groups = TerminalGroups.of(model.terminals, model.paused)
    val open = model.openThreads(place) { workState(it, model.inbox.items, groups) }
    val done = model.doneThreads(place)
    val show = { id: String -> nav.work.openThread(id, place) }
    Column(
        Modifier.weight(1f).fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal = 16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        if (open.isEmpty()) {
            Text("No work is open here. Write what you want done, and the Bot starts it.", fontSize = 14.sp, color = Palette.textSecondary)
        } else {
            ThreadCard(model, open, groups, show)
        }
        if (done.isNotEmpty()) {
            LinkButton(if (showDone) "Hide Done" else "Show Done (${done.size})", { showDone = !showDone }, Modifier.testTag("work.done"))
            if (showDone) ThreadCard(model, done, groups, show)
        }
    }
}

/** What was last sent from here, and what the Bot said to it. */
@Composable
private fun Answer(model: NextModel, place: ProjectPlace, said: String, chat: ChatLink?, open: () -> Unit) {
    val reply = chat?.entries?.answerTo(said)
    val shape = RoundedCornerShape(12.dp)
    val waits = model.workspaceBot(place.at)?.status?.state in setOf("blocked", "waiting")
    Row(
        Modifier.fillMaxWidth().clip(shape).background(Palette.raised).border(1.dp, Palette.border, shape)
            .clickable(role = Role.Button, onClickLabel = "Open the chat", onClick = open)
            .padding(horizontal = 14.dp, vertical = 10.dp).testTag("project.answer"),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text("You: $said", fontSize = 12.5.sp, color = Palette.textSecondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(
                reply ?: if (waits) "The Bot waits for you in Chat." else "The Bot has your message.",
                fontSize = 14.sp, color = if (reply == null) Palette.textSecondary else Palette.text, maxLines = 4, overflow = TextOverflow.Ellipsis,
            )
        }
        Icon(Icons.chevron, null, Modifier.size(16.dp), tint = Palette.textTertiary)
    }
}
