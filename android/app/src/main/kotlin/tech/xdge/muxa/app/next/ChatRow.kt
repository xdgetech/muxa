package tech.xdge.muxa.app.next

import android.content.ClipData
import android.content.ClipboardManager
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.delay
import tech.xdge.muxa.app.ui.Icons
import tech.xdge.muxa.app.ui.MonoFont
import tech.xdge.muxa.app.ui.Palette
import tech.xdge.muxa.app.ui.Theme
import tech.xdge.muxa.v2.ChatEntry

/** One entry of a Chat. Touch and hold selects a part of its text; its button copies all of it. */
@Composable
internal fun ChatRow(e: ChatEntry, images: ChatImageSource) {
    val pad = Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 6.dp)
    when (e.kind) {
        "user" -> Column(pad, horizontalAlignment = Alignment.End) {
            SelectionContainer {
                Text(
                    e.text.orEmpty(),
                    Modifier
                        .widthIn(max = 520.dp)
                        .background(Theme.userBubble, RoundedCornerShape(14.dp))
                        .padding(horizontal = 12.dp, vertical = 8.dp)
                        .testTag("chat.user"),
                )
            }
            CopyButton("Copy message", "chat.copy", { e.copyText })
        }
        "tool" -> Row(
            pad.background(Theme.toolCard, RoundedCornerShape(10.dp)).border(1.dp, Palette.border, RoundedCornerShape(10.dp))
                .padding(start = 10.dp, top = 10.dp, bottom = 10.dp).testTag("chat.tool"),
        ) {
            Column(Modifier.weight(1f)) {
                SelectionContainer {
                    Text("${e.tool?.name ?: "Tool"} ${e.tool?.summary.orEmpty()}", fontSize = 12.5.sp, color = Palette.text,
                        fontFamily = MonoFont.family, maxLines = 2, overflow = TextOverflow.Ellipsis)
                }
                e.tool?.result?.let {
                    SelectionContainer {
                        Text(it, Modifier.testTag("chat.tool.result"), fontSize = 11.5.sp, fontFamily = MonoFont.family, maxLines = 4,
                            color = if (e.tool?.error == true) Theme.failure else Palette.textSecondary)
                    }
                }
                e.tool?.images?.takeIf { it.isNotEmpty() }?.let { ToolImages(it, images) }
            }
            CopyButton("Copy message", "chat.copy", { e.copyText })
        }
        "notice" -> SelectionContainer { Text(e.text.orEmpty(), pad, fontSize = 12.sp, color = Palette.textTertiary) }
        else -> Column(pad) {
            MarkdownText(e.text.orEmpty(), Modifier.testTag("chat.assistant"), copiesCode = true, images = images)
            // Its icon lines up with the text.
            CopyButton("Copy message", "chat.copy", { e.copyText }, Modifier.offset(x = (-10).dp))
        }
    }
}

/** A small copy icon that shows a check mark once it copied. */
@Composable
internal fun CopyButton(description: String, tag: String, text: () -> String, modifier: Modifier = Modifier) {
    val context = LocalContext.current
    var copied by remember { mutableStateOf(false) }
    LaunchedEffect(copied) {
        if (copied) {
            delay(COPIED_MS)
            copied = false
        }
    }
    IconButton(
        {
            context.getSystemService(ClipboardManager::class.java)?.setPrimaryClip(ClipData.newPlainText("muxa chat", text()))
            copied = true
        },
        modifier.size(36.dp).testTag(tag),
    ) {
        Icon(if (copied) Icons.check else Icons.copy, description, Modifier.size(15.dp), tint = if (copied) Palette.accent else Palette.textTertiary)
    }
}

private const val COPIED_MS = 1_500L
