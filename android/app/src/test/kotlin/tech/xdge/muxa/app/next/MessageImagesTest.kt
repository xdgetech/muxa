package tech.xdge.muxa.app.next

import org.intellij.markdown.MarkdownElementTypes
import org.intellij.markdown.ast.ASTNode
import org.intellij.markdown.ast.getTextInNode
import org.intellij.markdown.flavours.gfm.GFMFlavourDescriptor
import org.intellij.markdown.parser.MarkdownParser
import org.junit.Assert.assertEquals
import org.junit.Test

class MessageImagesTest {
    private fun parse(text: String): ASTNode = MarkdownParser(GFMFlavourDescriptor()).buildMarkdownTreeFromString(text)

    private fun parts(text: String): List<String> =
        splitAtImages(text, parse(text).children.first { it.type == MarkdownElementTypes.PARAGRAPH }).map { part ->
            when (part) {
                is ParagraphPart.Words -> part.nodes.joinToString("") { it.getTextInNode(text) }
                is ParagraphPart.Picture -> "image ${part.image.alt}|${part.image.path}"
            }
        }

    @Test
    fun anImageOnTheHostIsCutOutWhereItIsWritten() {
        assertEquals(listOf("See", "image A|./Output/a.png", "and", "image |b.png"), parts("See ![A](./Output/a.png) and\n![](b.png)"))
        assertEquals(listOf("image 比較|出力/a b.png"), parts("![比較](<出力/a b.png>)"))
        assertEquals(listOf("**bold ![A](a.png)**", "image A|a.png", "end"), parts("**bold ![A](a.png)** end"))
    }

    @Test
    fun anImageOnTheWebOrInALinkStaysInTheText() {
        for (text in listOf("a ![web](https://e.f/g.png) b", "![data](data:image/png;base64,AAAA)", "![app](muxa://x)", "[![in](k.png)](https://e.f)")) {
            assertEquals(listOf(text), parts(text))
        }
    }

    @Test
    fun aTableGivesItsImages() {
        val table = "| A | B |\n|---|---|\n| ![one](1.png) | ![two](https://e.f/2.png) |\n| ![three](file:///x/3.png) | |"
        assertEquals(listOf("1.png", "file:///x/3.png"), imagesIn(table, parse(table)).map { it.path })
    }
}
