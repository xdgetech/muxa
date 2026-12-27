package tech.xdge.muxa.app.next

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.launch
import tech.xdge.muxa.app.ui.Icons
import tech.xdge.muxa.app.ui.LinkButton
import tech.xdge.muxa.app.ui.Palette
import tech.xdge.muxa.app.ui.SecondaryButton
import tech.xdge.muxa.app.ui.Theme
import tech.xdge.muxa.v2.FilingPlace

/** The messages without a place (ADR 0128): where each went, or the places to pick from. */
@Composable
fun FilingRows(model: NextModel, openChat: (ProjectPlace) -> Unit) {
    for (f in model.filingsShown) key(f.id) { FilingRow(model, f, openChat) }
}

@Composable
private fun FilingRow(model: NextModel, f: HostFiling, openChat: (ProjectPlace) -> Unit) {
    val scope = rememberCoroutineScope()
    val filing = f.filing
    val shape = RoundedCornerShape(12.dp)
    Column(
        Modifier.fillMaxWidth().background(Palette.raised, shape).border(1.dp, Palette.border, shape)
            .padding(start = 14.dp, end = 4.dp, top = 4.dp, bottom = 4.dp).testTag("filing.${filing.id}"),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text(heading(filing.state, filing.place), Modifier.testTag("filing.state"), fontSize = 14.sp, fontWeight = FontWeight.Medium)
                Text(filing.summary, fontSize = 12.5.sp, color = Palette.textSecondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            val project = f.project
            if (filing.isSent && project != null) LinkButton("Open Chat", { openChat(project) }, Modifier.testTag("work.chat"))
            IconButton({ scope.launch { model.dropFiling(f) } }, Modifier.testTag("filing.drop")) {
                Icon(Icons.close, if (filing.isSent) "Hide" else "Delete Message", Modifier.size(18.dp), tint = Palette.textTertiary)
            }
        }
        if (!filing.isSent) {
            filing.error?.let { Text(it, fontSize = 13.sp, color = Theme.failure) }
            Places(filing.choices, model.filingPlaces(f.host)) { p -> scope.launch { model.sendFiling(f, p) } }
        }
    }
}

private fun heading(state: String, place: FilingPlace?): String = when (state) {
    "sent" -> "Sent to ${place?.title ?: "the Bot"}"
    "finding" -> "Finding the place…"
    "choose" -> "Where does this belong?"
    else -> state
}

@Composable
private fun Places(choices: List<FilingPlace>, all: List<FilingPlace>, pick: (FilingPlace) -> Unit) {
    var menu by remember { mutableStateOf(false) }
    for (p in choices) SecondaryButton(p.title, { pick(p) }, Modifier.testTag("filing.choice.${p.title}"))
    Box {
        LinkButton(if (choices.isEmpty()) "Choose a Place" else "Another Place", { menu = true }, Modifier.testTag("filing.places"))
        DropdownMenu(menu, { menu = false }) {
            for (p in all) {
                DropdownMenuItem({ Text(p.title) }, {
                    menu = false
                    pick(p)
                }, Modifier.testTag("filing.place.${p.title}"))
            }
        }
    }
}
