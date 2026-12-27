package tech.xdge.muxa.app.ui

import android.content.res.AssetManager
import android.graphics.Typeface
import android.graphics.fonts.Font
import android.graphics.fonts.FontStyle
import android.graphics.fonts.FontFamily as PlatformFamily
import android.os.Build
import androidx.annotation.RequiresApi
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.font.Font as ComposeFont
import androidx.compose.ui.text.font.FontStyle as ComposeStyle

/**
 * The bundled monospace font (ADR 0080, 0139): JetBrains Mono, then the Nerd Font symbols, then the
 * system's fonts. A device's font theme can replace `Typeface.MONOSPACE` with a proportional font.
 */
object MonoFont {
    /** The bundled file of a style, in the app's assets. */
    fun file(bold: Boolean, italic: Boolean): String = when {
        bold && italic -> "JetBrainsMono-BoldItalic.ttf"
        bold -> "JetBrainsMono-Bold.ttf"
        italic -> "JetBrainsMono-Italic.ttf"
        else -> "JetBrainsMono-Regular.ttf"
    }

    /** The font of code, paths and commands in Compose. */
    val family: FontFamily
        @Composable get() {
            val assets = LocalContext.current.applicationContext.assets
            return remember(assets) {
                FontFamily(
                    ComposeFont(file(bold = false, italic = false), assets),
                    ComposeFont(file(bold = true, italic = false), assets, FontWeight.Bold),
                    ComposeFont(file(bold = false, italic = true), assets, style = ComposeStyle.Italic),
                    ComposeFont(file(bold = true, italic = true), assets, FontWeight.Bold, ComposeStyle.Italic),
                )
            }
        }

    /** The font of a terminal's cells in one style. */
    fun typeface(assets: AssetManager, bold: Boolean, italic: Boolean): Typeface =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            withSymbols(assets, bold, italic)
        } else {
            // Android 9 cannot chain bundled fonts, so it has no Nerd Font icons.
            Typeface.Builder(assets, file(bold, italic)).setWeight(weight(bold)).setItalic(italic).build()
        }

    @RequiresApi(Build.VERSION_CODES.Q)
    private fun withSymbols(assets: AssetManager, bold: Boolean, italic: Boolean): Typeface {
        fun family(file: String) = PlatformFamily.Builder(Font.Builder(assets, file).build()).build()
        val slant = if (italic) FontStyle.FONT_SLANT_ITALIC else FontStyle.FONT_SLANT_UPRIGHT
        return Typeface.CustomFallbackBuilder(family(file(bold, italic)))
            .addCustomFallback(family(SYMBOLS))
            .setStyle(FontStyle(weight(bold), slant))
            .build()
    }

    private fun weight(bold: Boolean) = if (bold) FontStyle.FONT_WEIGHT_BOLD else FontStyle.FONT_WEIGHT_NORMAL

    private const val SYMBOLS = "SymbolsNerdFontMono-Regular.ttf"
}

/** A terminal's four typefaces, loaded once per view. */
class TerminalFonts(assets: AssetManager) {
    private val faces = List(4) { MonoFont.typeface(assets, bold = it and 1 != 0, italic = it and 2 != 0) }

    fun of(bold: Boolean, italic: Boolean): Typeface = faces[(if (bold) 1 else 0) + (if (italic) 2 else 0)]
}
