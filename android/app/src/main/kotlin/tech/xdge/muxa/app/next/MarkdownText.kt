package tech.xdge.muxa.app.next

import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.platform.UriHandler
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLinkStyles
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.mikepenz.markdown.compose.components.markdownComponents
import com.mikepenz.markdown.compose.elements.MarkdownCodeBlock
import com.mikepenz.markdown.compose.elements.MarkdownCodeFence
import com.mikepenz.markdown.compose.elements.MarkdownParagraph
import com.mikepenz.markdown.compose.elements.MarkdownTable
import com.mikepenz.markdown.m3.Markdown
import com.mikepenz.markdown.m3.elements.MarkdownCheckBox
import com.mikepenz.markdown.m3.markdownColor
import com.mikepenz.markdown.m3.markdownTypography
import com.mikepenz.markdown.model.markdownAnnotator
import com.mikepenz.markdown.model.markdownAnnotatorConfig
import com.mikepenz.markdown.model.markdownPadding
import org.intellij.markdown.MarkdownElementTypes
import org.intellij.markdown.MarkdownTokenTypes
import org.intellij.markdown.ast.getTextInNode
import tech.xdge.muxa.app.ui.MonoFont
import tech.xdge.muxa.app.ui.Palette

/**
 * An agent's or the user's Markdown (an Inbox item's note, a Chat reply) in the
 * app's palette. Web links open in the browser; other links do nothing. An
 * image on the host shows where it is written when [images] can read it (ADR 0151); any other is never
 * loaded. HTML shows as its source. [lineBreaks] shows a
 * single line break as written; Markdown joins the lines. [copiesCode] puts
 * a copy button on each code block.
 */
@Composable
fun MarkdownText(
    text: String,
    modifier: Modifier = Modifier,
    fontSize: TextUnit = 15.sp,
    color: Color = Palette.text,
    lineBreaks: Boolean = false,
    copiesCode: Boolean = false,
    images: ChatImageSource? = null,
) {
    val context = LocalContext.current
    val webOnly = remember(context) {
        object : UriHandler {
            override fun openUri(uri: String) = openWebLink(context, uri)
        }
    }
    val body = TextStyle(color = color, fontSize = fontSize, lineHeight = fontSize * LINE_HEIGHT)
    fun heading(scale: Float) = body.copy(fontSize = fontSize * scale, lineHeight = fontSize * scale * LINE_HEIGHT, fontWeight = FontWeight.SemiBold)
    val inlineCode = SpanStyle(color = color, fontFamily = MonoFont.family, fontSize = fontSize * CODE_SCALE, background = Palette.control)
    CompositionLocalProvider(LocalUriHandler provides webOnly) {
        CopiesListMarkers { SelectionContainer(modifier) {
            Markdown(
                content = text,
                modifier = Modifier.fillMaxWidth(),
                colors = markdownColor(
                    text = color,
                    codeBackground = Palette.terminal,
                    inlineCodeBackground = Palette.control,
                    dividerColor = Palette.divider,
                    tableBackground = Palette.surface,
                ),
                typography = markdownTypography(
                    h1 = heading(1.4f), h2 = heading(1.25f), h3 = heading(1.1f),
                    h4 = heading(1f), h5 = heading(1f), h6 = heading(1f),
                    text = body,
                    paragraph = body,
                    ordered = body,
                    bullet = body,
                    list = body,
                    table = body,
                    code = body.copy(fontFamily = MonoFont.family, fontSize = fontSize * CODE_SCALE),
                    inlineCode = body.copy(fontFamily = MonoFont.family, fontSize = fontSize * CODE_SCALE),
                    quote = body.copy(color = Palette.textSecondary),
                    textLink = TextLinkStyles(SpanStyle(color = Palette.accent)),
                ),
                padding = markdownPadding(block = 4.dp, codeBlock = PaddingValues(12.dp)),
                // The renderer drops HTML, so `Vec<String>` would lose a word.
                annotator = markdownAnnotator(
                    annotate = { content, child ->
                        when (child.type) {
                            MarkdownTokenTypes.HTML_TAG -> append(child.getTextInNode(content).toString())
                            // The renderer puts spaces around it, which a selection copies.
                            MarkdownElementTypes.CODE_SPAN -> withStyle(inlineCode) { append(codeSpanText(child.getTextInNode(content).toString())) }
                            // Its place in a line is only its text; the image is a card of its own.
                            MarkdownElementTypes.IMAGE -> if (images != null) append(imageOf(content, child).alt) else return@markdownAnnotator false
                            else -> return@markdownAnnotator false
                        }
                        true
                    },
                    config = markdownAnnotatorConfig(eolAsNewLine = lineBreaks),
                ),
                components = markdownComponents(
                    codeFence = {
                        if (copiesCode) MarkdownCodeFence(it.content, it.node, it.typography.code) { code, _, style -> CopiedCode(code, style) }
                        else MarkdownCodeFence(it.content, it.node, it.typography.code)
                    },
                    codeBlock = {
                        if (copiesCode) MarkdownCodeBlock(it.content, it.node, it.typography.code) { code, _, style -> CopiedCode(code, style) }
                        else MarkdownCodeBlock(it.content, it.node, it.typography.code)
                    },
                    paragraph = {
                        if (images == null) MarkdownParagraph(it.content, it.node, style = it.typography.paragraph)
                        else ImageParagraph(it.content, it.node, it.typography.paragraph, images)
                    },
                    table = {
                        MarkdownTable(it.content, it.node, it.typography.table)
                        if (images != null) ImagesAfter(it.content, it.node, images)
                    },
                    checkbox = { MarkdownCheckBox(it.content, it.node, it.typography.text) },
                    custom = { type, model ->
                        if (type == MarkdownElementTypes.HTML_BLOCK) Text(model.node.getTextInNode(model.content).toString(), style = body)
                    },
                ),
            )
        } }
    }
}

/** What is between the backticks of a code span; one space at both ends belongs to them. */
internal fun codeSpanText(source: String): String {
    val ticks = source.takeWhile { it == '`' }.length
    val code = source.drop(ticks).dropLast(ticks).replace('\n', ' ')
    return if (code.isNotBlank() && code.startsWith(' ') && code.endsWith(' ')) code.substring(1, code.length - 1) else code
}

/** A code block with a button that copies only it. */
@Composable
private fun CopiedCode(code: String, style: TextStyle) {
    Row(Modifier.fillMaxWidth().padding(vertical = 4.dp).background(Palette.terminal, RoundedCornerShape(8.dp)).testTag("chat.code")) {
        Text(code, Modifier.weight(1f).horizontalScroll(rememberScrollState()).padding(12.dp), style = style)
        CopyButton("Copy code", "chat.copy.code", { code })
    }
}

/** Opens an `http` or `https` link in the browser; any other link does nothing. */
fun openWebLink(context: Context, uri: String) {
    val parsed = Uri.parse(uri)
    if (parsed.scheme?.lowercase() in WEB_SCHEMES) context.startActivity(Intent(Intent.ACTION_VIEW, parsed))
}

private val WEB_SCHEMES = setOf("http", "https")
private const val LINE_HEIGHT = 1.47f
private const val CODE_SCALE = 0.88f
