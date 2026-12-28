package com.music.ondelo.ui.components

import android.os.Build
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.shape.CornerBasedShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.unit.dp
import com.music.ondelo.ui.components.backdrop.Backdrop
import com.music.ondelo.ui.components.backdrop.backdrops.LayerBackdrop
import dev.chrisbanes.haze.HazeState
import dev.chrisbanes.haze.materials.ExperimentalHazeMaterialsApi
import dev.chrisbanes.haze.materials.HazeMaterials

internal val GLASS_EDGE_WIDTH = 0.75.dp
internal val GLASS_EDGE_COLOR = Color.White.copy(alpha = 0.14f)

/** Theme-aware hairline rim: bright subtle edge on dark glass, crisp dark edge on light glass. */
@Composable
internal fun glassEdgeColor(): Color {
    val isDark = MaterialTheme.colorScheme.surface.luminance() < 0.5f
    return if (isDark) Color.White.copy(alpha = 0.14f) else Color.Black.copy(alpha = 0.12f)
}

/** High-contrast backing tint used over blur so foreground ink stays legible over bright art. */
@Composable
internal fun glassSurfaceFallback(): Color {
    val isDark = MaterialTheme.colorScheme.surface.luminance() < 0.5f
    return if (isDark) {
        MaterialTheme.colorScheme.surface.copy(alpha = 0.94f)
    } else {
        MaterialTheme.colorScheme.surface.copy(alpha = 0.96f)
    }
}

/** Unified dual-theme floating chrome surface shared by TopBar, MiniPlayer, BottomBar, and pills. */
@OptIn(ExperimentalHazeMaterialsApi::class)
@Composable
internal fun Modifier.chromeGlassSurface(
    shape: Shape,
    hazeState: HazeState?,
    reduceDynamicBlur: Boolean,
): Modifier {
    val container = MaterialTheme.colorScheme.surface
    val isDark = container.luminance() < 0.5f
    val readabilityTint = if (isDark) {
        Color(0xFF141416).copy(alpha = 0.36f)
    } else {
        Color.White.copy(alpha = 0.30f)
    }
    val edge = glassEdgeColor()
    return clip(shape)
        .then(
            if (reduceDynamicBlur || hazeState == null) {
                Modifier.background(glassSurfaceFallback())
            } else {
                Modifier
                    .optimizedHazeEffect(
                        state = hazeState,
                        style = HazeMaterials.regular(container),
                    )
                    .background(readabilityTint)
            },
        )
        .border(GLASS_EDGE_WIDTH, edge, shape)
}

val LocalLiquidGlassEnabled = staticCompositionLocalOf { false }

val LocalAppBackdrop = staticCompositionLocalOf<Backdrop> { error("No AppBackdrop provided") }

internal val LocalGlassExport = compositionLocalOf<LayerBackdrop?> { null }

fun isGlassSupported(sdkInt: Int = Build.VERSION.SDK_INT): Boolean = false

@Composable
fun glassContentColor(): Color =
    if (MaterialTheme.colorScheme.surface.luminance() > 0.5f) Color.Black else Color.White

@Composable
fun glassIndicatorColor(): Color =
    if (MaterialTheme.colorScheme.surface.luminance() > 0.5f) {
        Color.White.copy(alpha = 0.5f)
    } else {
        Color.White.copy(alpha = 0.14f)
    }

@Composable
fun Modifier.lightweightLiquidGlass(
    shape: CornerBasedShape,
    fallbackColor: Color,
): Modifier = clip(shape)
    .background(color = fallbackColor, shape = shape)
    .border(GLASS_EDGE_WIDTH, glassEdgeColor(), shape)

@Composable
fun Modifier.liquidGlassRim(shape: CornerBasedShape): Modifier = this

@Composable
fun Modifier.liquidGlass(
    shape: CornerBasedShape,
    surfaceTint: Color? = null,
): Modifier = this
