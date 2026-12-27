package tech.xdge.muxa.app.next

import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import tech.xdge.muxa.app.ui.Icons
import tech.xdge.muxa.app.ui.Palette

/**
 * The sidebar's hosts in one row, and the host menu at its end (ADR 0140). One host shows its CPU,
 * memory and free disk. Several show only what is wrong, the hosts with a problem first, because
 * the row scrolls when they do not fit. A tap opens Settings › Host resources.
 */
@Composable
fun SidebarHosts(model: NextModel, settings: () -> Unit, resources: () -> Unit) {
    val hosts = if (model.several) model.connections.list.filter { it.sameAs == null } else listOfNotNull(model.scoped)
    Row(Modifier.fillMaxWidth().padding(start = 8.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
        Row(Modifier.weight(1f).horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
            for (host in hosts.sortedBy { !needsLook(it) }) {
                HostPart(host, model.several) {
                    model.scopeKey = host.key
                    resources()
                }
            }
        }
        HostMenuBox(model, settings) { open ->
            IconButton(open, Modifier.testTag("home.host")) {
                Icon(Icons.settings, "${hostLine(model)}, host menu", tint = Palette.textSecondary)
            }
        }
    }
}

private fun needsLook(host: HostConnection) = !host.isConnected || host.hostReport?.alerts?.isNotEmpty() == true

@Composable
private fun HostPart(host: HostConnection, several: Boolean, open: () -> Unit) {
    if (host.isConnected) WatchHost(host)
    val values = host.hostReport?.takeIf { host.isConnected }?.let(::summaryValues).orEmpty()
    val state = if (host.isConnected) "" else offlineText(host)
    val spoken = "${host.title}: " + values.joinToString(", ") { if (it.alerted) "${it.spoken}, warning" else it.spoken }.ifEmpty { state }
    Row(
        Modifier
            .testTag(if (several) "host.summary.${host.mark}" else "host.summary")
            .height(48.dp)
            .widthIn(min = 48.dp)
            .clip(RoundedCornerShape(8.dp))
            .clickable(role = Role.Button, onClick = open)
            .clearAndSetSemantics {
                contentDescription = spoken
                role = Role.Button
                onClick { open(); true }
            }
            .padding(horizontal = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(5.dp),
    ) {
        Dot(linkColor(host.link), 8.dp)
        Text(if (several) host.mark else host.title, color = Palette.text, fontSize = SIZE, fontWeight = FontWeight.Medium, maxLines = 1)
        if (state.isNotEmpty()) Text(state, color = Palette.textTertiary, fontSize = SIZE, maxLines = 1)
        for (v in values) if (v.alerted || !several) SummaryText(v, SIZE)
    }
}

private val SIZE = 12.5.sp
