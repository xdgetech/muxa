package tech.xdge.muxa.app.next

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import com.mikepenz.markdown.annotator.annotatorSettings
import com.mikepenz.markdown.annotator.buildMarkdownAnnotatedString
import com.mikepenz.markdown.compose.elements.MarkdownParagraph
import org.intellij.markdown.MarkdownElementTypes
import org.intellij.markdown.MarkdownTokenTypes
import org.intellij.markdown.ast.ASTNode
import org.intellij.markdown.ast.findChildOfType
import org.intellij.markdown.ast.getTextInNode

/** An image as a message names it; [path] is null when it is not a file on the host. */
internal data class NamedImage(val alt: String, val path: String?)

/** A paragraph cut at its images. */
internal sealed interface ParagraphPart {
    data class Words(val nodes: List<ASTNode>) : ParagraphPart
    data class Picture(val image: NamedImage) : ParagraphPart
}

internal fun imageOf(content: String, node: ASTNode): NamedImage {
    val link = node.findChildOfType(MarkdownElementTypes.INLINE_LINK)
    val label = (link ?: node.children.lastOrNull())?.findChildOfType(MarkdownElementTypes.LINK_TEXT)
    val alt = label?.getTextInNode(content)?.toString()?.removeSurrounding("[", "]").orEmpty()
    val target = link?.findChildOfType(MarkdownElementTypes.LINK_DESTINATION)?.getTextInNode(content)?.toString().orEmpty()
    val path = ESCAPED.replace(target.removeSurrounding("<", ">"), "$1")
    val scheme = SCHEME.find(path)?.groupValues?.get(1)?.lowercase()
    return NamedImage(ESCAPED.replace(alt, "$1"), path.takeIf { it.isNotEmpty() && (scheme == null || scheme == "file") })
}

/** The images on the host under [node], in order. One inside a link stays the link's text. */
internal fun imagesIn(content: String, node: ASTNode): List<NamedImage> = when (node.type) {
    MarkdownElementTypes.IMAGE -> listOf(imageOf(content, node)).filter { it.path != null }
    MarkdownElementTypes.INLINE_LINK, MarkdownElementTypes.FULL_REFERENCE_LINK, MarkdownElementTypes.SHORT_REFERENCE_LINK -> emptyList()
    else -> node.children.flatMap { imagesIn(content, it) }
}

/** An image comes where it is written; one inside bold text comes after that text. */
internal fun splitAtImages(content: String, paragraph: ASTNode): List<ParagraphPart> {
    val parts = mutableListOf<ParagraphPart>()
    var words = mutableListOf<ASTNode>()
    fun close() {
        val kept = words.dropWhile(::isSpace).dropLastWhile(::isSpace)
        if (kept.isNotEmpty()) parts += ParagraphPart.Words(kept)
        words = mutableListOf()
    }
    for (child in paragraph.children) {
        val images = imagesIn(content, child)
        if (images.isEmpty() || child.type != MarkdownElementTypes.IMAGE) words += child
        if (images.isEmpty()) continue
        close()
        parts += images.map(ParagraphPart::Picture)
    }
    close()
    return parts
}

private fun isSpace(node: ASTNode) = node.type == MarkdownTokenTypes.EOL || node.type == MarkdownTokenTypes.WHITE_SPACE

@Composable
internal fun ImageParagraph(content: String, node: ASTNode, style: TextStyle, source: ChatImageSource) {
    val parts = remember(content, node) { splitAtImages(content, node) }
    if (parts.none { it is ParagraphPart.Picture }) return MarkdownParagraph(content, node, style = style)
    val settings = annotatorSettings()
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        for (part in parts) when (part) {
            is ParagraphPart.Words -> Text(
                buildAnnotatedString { withStyle(style.toSpanStyle()) { buildMarkdownAnnotatedString(content, part.nodes, settings) } },
                style = style,
            )
            is ParagraphPart.Picture -> ChatImageCard(part.image, source)
        }
    }
}

/** The images of a table: a cell is too small for one. */
@Composable
internal fun ImagesAfter(content: String, node: ASTNode, source: ChatImageSource) {
    val images = remember(content, node) { imagesIn(content, node) }
    for (image in images) ChatImageCard(image, source, Modifier.padding(top = 8.dp))
}

private val ESCAPED = Regex("""\\([!-/:-@\[-`{-~])""")
private val SCHEME = Regex("^([a-zA-Z][a-zA-Z0-9+.-]*):")
