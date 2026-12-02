package tech.xdge.muxa.app.next

import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import tech.xdge.muxa.app.ui.Corners
import tech.xdge.muxa.app.ui.Palette
import tech.xdge.muxa.app.ui.SecondaryButton
import tech.xdge.muxa.app.ui.StateColors
import tech.xdge.muxa.session.Host
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter

// The parts of several hosts at once (ADR 0109): the host mark, the host picker, and Settings › Hosts.

/** A host's short label after a row's place, shown only while several hosts are connected. */
@Composable
fun HostMark(mark: String, modifier: Modifier = Modifier) {
    Text(
        mark,
        modifier.border(1.dp, Palette.border, Corners.chip).padding(horizontal = 5.dp),
        color = Palette.textTertiary,
        fontSize = 11.sp,
        maxLines = 1,
    )
}

/** The dot of a host's link: green connected, amber on its way back, grey otherwise. */
fun linkColor(link: HostConnection.Link): Color = when (link) {
    HostConnection.Link.Connected -> StateColors.working
    is HostConnection.Link.Reconnecting, HostConnection.Link.Connecting -> StateColors.needsYou
    else -> Palette.textTertiary
}

/** "Reconnecting…" or "Offline", with "as of 10:42" when the host's rows are older (ADR 0109 §8). */
fun offlineText(c: HostConnection): String {
    val state = when (c.link) {
        is HostConnection.Link.Reconnecting, HostConnection.Link.Connecting -> "Reconnecting…"
        else -> "Offline"
    }
    return c.asOf?.let { "$state · as of ${clock(it)}" } ?: state
}

/** `HH:mm` in the device's zone. */
fun clock(ms: Long): String = DateTimeFormatter.ofPattern("HH:mm").withZone(ZoneId.systemDefault()).format(Instant.ofEpochMilli(ms))

/**
 * The host Settings, Bots, Usage and Host resources show, one at a time (ADR 0109 §11): a picker over
 * the connected hosts, shown only while several are connected.
 */
@Composable
fun ScopePicker(model: NextModel, modifier: Modifier = Modifier) {
    val hosts = model.connections.connected
    if (hosts.size < 2) return
    val scoped = model.scoped
    var open by remember { mutableStateOf(false) }
    Box(modifier.padding(horizontal = 12.dp, vertical = 4.dp)) {
        SecondaryButton("Host: ${scoped?.title.orEmpty()}", { open = true }, Modifier.fillMaxWidth().testTag("scope.host"))
        DropdownMenu(open, { open = false }) {
            for (c in hosts) {
                DropdownMenuItem({ Text(c.title) }, {
                    open = false
                    model.scopeKey = c.key
                }, Modifier.testTag("scope.host.${c.mark}"))
            }
        }
    }
}

/**
 * Settings › Hosts: every saved host with its Connect switch (ADR 0109 §4), and the demo while it runs.
 * A host's title opens its editor.
 */
@Composable
fun HostsSection(model: NextModel, edit: (Host) -> Unit, add: () -> Unit) {
    val saved by model.hosts.contents.collectAsState()
    Column(Modifier.testTag("settings.hosts")) {
        SettingsHeader("Hosts")
        model.connections.orderError?.let { SettingsWarning(it, "settings.hosts.order") }
        SettingsCard {
            for (h in saved.hosts) {
                val c = model.connections.connection(h.id)
                HostSwitchRow(h.title, c?.let(::linkText) ?: "Not connected", "settings.host.${h.title}", h.connect, { edit(h) }) { on ->
                    if (on) model.connect(h.id) else model.disconnect(h.id)
                }
                CardDivider()
            }
            for (c in model.connections.list.filter { it.demo != null }) {
                HostSwitchRow(c.title, linkText(c), "settings.host.${c.key}", true, null) { if (!it) model.disconnect(c.key) }
                CardDivider()
            }
            ActionRow("+ Add Host", "settings.host.add", true, onClick = add)
        }
    }
}

@Composable
private fun HostSwitchRow(title: String, detail: String, tag: String, on: Boolean, edit: (() -> Unit)?, change: (Boolean) -> Unit) {
    Row(
        Modifier.fillMaxWidth().heightIn(min = 52.dp).padding(horizontal = 14.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        val open = if (edit != null) Modifier.clickable(role = Role.Button, onClick = edit).testTag(tag) else Modifier.testTag(tag)
        Column(Modifier.weight(1f).then(open)) {
            Text(title, fontSize = 15.sp, fontWeight = FontWeight.Medium)
            Text(detail, color = Palette.textTertiary, fontSize = 12.5.sp)
        }
        Switch(on, change, Modifier.testTag("$tag.connect"))
    }
}

/** One host's link in words. */
fun linkText(c: HostConnection): String = when (val link = c.link) {
    HostConnection.Link.Offline -> "Not connected"
    HostConnection.Link.Connecting -> if (c.addingKey) "Adding this device's key…" else "Connecting…"
    HostConnection.Link.Connected -> c.reloadError?.let { "Connected, but its lists could not be read: $it" } ?: "Connected"
    is HostConnection.Link.Reconnecting -> "Reconnecting: ${link.why}"
    is HostConnection.Link.Failed -> link.why
}
