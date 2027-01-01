package com.music.ondelo.desktop.ui

import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.platform.Font
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.music.ondelo.ui.components.LocalShelfRowChrome

/** White at [alpha]: everything drawn on the dark page is one of these greys. */
internal fun ink(alpha: Float = 1f) = Color.White.copy(alpha = alpha)

internal val PageBackground = Color(0xFF000000)
internal val PanelBackground = Color(0xFF1C1C1E)
internal val Danger = Color(0xFFFF8A80)

/** The page's left and right margin. The shared Home and Explore screens use the same one. */
internal val Gutter = 16.dp
internal val ToolbarHeight = 64.dp

/** The player bar with its margins; pages scroll clear of it. */
internal val PlayerBarSpace = 86.dp

private val Inter = FontFamily(
    Font("font/inter_regular.ttf", FontWeight.W400),
    Font("font/inter_medium.ttf", FontWeight.W500),
    Font("font/inter_semibold.ttf", FontWeight.W600),
    Font("font/inter_bold.ttf", FontWeight.W700),
    Font("font/inter_bold.ttf", FontWeight.W800),
)

private fun inter(size: Int, line: Int, weight: FontWeight, tracking: Double = 0.0) =
    TextStyle(fontFamily = Inter, fontWeight = weight, fontSize = size.sp, lineHeight = line.sp, letterSpacing = tracking.sp)

private val SonoraTypography = Typography(
    displayLarge = inter(34, 40, FontWeight.W700, -0.5),
    displayMedium = inter(28, 34, FontWeight.W700, -0.4),
    displaySmall = inter(24, 30, FontWeight.W700, -0.3),
    headlineLarge = inter(30, 36, FontWeight.W700, -0.4),
    headlineMedium = inter(22, 28, FontWeight.W700, -0.25),
    headlineSmall = inter(18, 24, FontWeight.W700, -0.2),
    titleLarge = inter(20, 26, FontWeight.W700, -0.2),
    titleMedium = inter(16, 22, FontWeight.W600, -0.1),
    titleSmall = inter(14, 20, FontWeight.W600),
    bodyLarge = inter(15, 22, FontWeight.W400, 0.1),
    bodyMedium = inter(14, 20, FontWeight.W400, 0.1),
    bodySmall = inter(12, 16, FontWeight.W500, 0.2),
    labelLarge = inter(13, 18, FontWeight.W600, 0.15),
    labelMedium = inter(12, 16, FontWeight.W600, 0.15),
    labelSmall = inter(11, 14, FontWeight.W600, 0.2),
)

/** Greyscale, like the logo: the accent is white, with black on it. */
private val SonoraColors = darkColorScheme(
    primary = Color.White,
    onPrimary = Color.Black,
    primaryContainer = Color(0xFF3A3A3C),
    onPrimaryContainer = Color.White,
    secondary = Color(0xFFD1D1D6),
    onSecondary = Color.Black,
    tertiary = Color(0xFFD1D1D6),
    background = PageBackground,
    surface = Color(0xFF141416),
    surfaceVariant = PanelBackground,
    onBackground = Color.White,
    onSurface = Color.White,
    onSurfaceVariant = Color(0xFFAEAEB2),
    outline = Color(0xFF48484A),
    error = Danger,
)

@Composable
internal fun SonoraTheme(content: @Composable () -> Unit) {
    MaterialTheme(colorScheme = SonoraColors, typography = SonoraTypography) {
        CompositionLocalProvider(LocalShelfRowChrome provides ShelfArrows, content = content)
    }
}
