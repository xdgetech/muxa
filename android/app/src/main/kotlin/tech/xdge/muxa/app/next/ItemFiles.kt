package tech.xdge.muxa.app.next

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import tech.xdge.muxa.app.ui.LinkButton
import tech.xdge.muxa.app.ui.Palette
import tech.xdge.muxa.v2.InboxItem
import tech.xdge.muxa.v2.PreviewFile
import tech.xdge.muxa.v2.ReaderKind
import tech.xdge.muxa.v2.Terminal

/** Rows before All Files takes over. */
private const val LIMIT = 6

/**
 * The files of the Task behind [item]: what the agent named and what changed.
 * A file opens in the Reader over the Inbox, so the user reviews without
 * Focus (ADR 0122).
 */
@Composable
fun ItemFiles(model: NextModel, item: InboxItem) {
    val terminal = model.terminals.firstOrNull { it.id == item.terminal && it.taskDir != null } ?: return
    var files by remember(item.id) { mutableStateOf(emptyList<PreviewFile>()) }
    var reading by remember(item.id) { mutableStateOf(false) }
    var start by remember(item.id) { mutableStateOf<ReaderTarget?>(null) }
    // Read again when the agent's turn ends or its review changes.
    LaunchedEffect(terminal.id, terminal.status?.state, item.note) {
        val docs = model.readerList(terminal.id, ReaderKind.DOCS)
        // Outside a repo the server refuses to list changes.
        val changes = if (docs?.root == null) null else model.readerList(terminal.id, ReaderKind.CHANGES)
        files = PreviewFile.pick(item.files, docs, changes, model.readerList(terminal.id, ReaderKind.IMAGES))
    }
    if (files.isNotEmpty()) {
        ItemBox("Files", Modifier.testTag("detail.files")) {
            for (f in files.take(LIMIT)) {
                FileLine(f) {
                    start = ReaderTarget(f.kind, f.entry.path, f.scope)
                    reading = true
                }
            }
            LinkButton(if (files.size > LIMIT) "All ${files.size} Files" else "All Files", {
                start = null
                reading = true
            }, Modifier.testTag("detail.files.all"))
        }
    }
    if (reading) ItemReader(model, terminal, start) { reading = false }
}

@Composable
private fun FileLine(f: PreviewFile, open: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().clickable(onClick = open).heightIn(min = 40.dp).testTag("detail.file.${f.entry.path}"),
        horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(f.entry.path, Modifier.weight(1f), fontSize = 14.sp, maxLines = 1, overflow = TextOverflow.MiddleEllipsis)
        val (added, removed) = f.entry.added to f.entry.removed
        if (added != null && removed != null) Text("+$added −$removed", fontSize = 12.sp, color = Palette.textSecondary)
    }
}

/** The Reader over the whole window. */
@Composable
internal fun ItemReader(model: NextModel, terminal: Terminal, start: ReaderTarget?, kind: ReaderKind = ReaderKind.DOCS, close: () -> Unit) {
    Dialog(close, DialogProperties(usePlatformDefaultWidth = false)) {
        Surface(Modifier.fillMaxSize(), color = Palette.ground) {
            Column(Modifier.safeDrawingPadding()) {
                Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text(terminal.title, Modifier.weight(1f), fontSize = 16.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    LinkButton("Done", close, Modifier.testTag("detail.reader.done"))
                }
                ReaderPanel(model, terminal, Modifier.weight(1f), start, kind)
            }
        }
    }
}
