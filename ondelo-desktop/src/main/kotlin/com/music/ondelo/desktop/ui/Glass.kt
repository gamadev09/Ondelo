package com.music.ondelo.desktop.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.hoverable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsHoveredAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntRect
import androidx.compose.ui.unit.dp
import dev.chrisbanes.haze.HazeState
import dev.chrisbanes.haze.HazeStyle
import dev.chrisbanes.haze.HazeTint
import dev.chrisbanes.haze.hazeEffect

/** The page that glass laid over it blurs, or null where there's nothing behind to see. */
internal val LocalGlassSource = staticCompositionLocalOf<HazeState?> { null }

/** Root-level host for in-window blurred glass menus so popups share the exact same Haze surface. */
internal class GlassMenuHostState {
    var active by mutableStateOf<GlassMenuEntry?>(null)
        private set

    fun show(entry: GlassMenuEntry) {
        active = entry
    }

    fun dismissIf(id: Any) {
        if (active?.id === id) active = null
    }

    fun dismiss(): Boolean {
        val current = active ?: return false
        active = null
        current.onDismiss()
        return true
    }
}

internal class GlassMenuEntry(
    val id: Any,
    val anchorBounds: IntRect,
    val width: Dp,
    val onDismiss: () -> Unit,
    val content: @Composable ColumnScope.() -> Unit,
)

internal val LocalGlassMenuHost = staticCompositionLocalOf<GlassMenuHostState?> { null }

/** Root-level host for in-window frosted glass dialogs so panels blur whatever is behind them. */
internal class PanelHostState {
    var active by mutableStateOf<PanelEntry?>(null)
        private set

    fun show(entry: PanelEntry) {
        active = entry
    }

    fun dismissIf(id: Any) {
        if (active?.id === id) active = null
    }

    fun dismiss(): Boolean {
        val current = active ?: return false
        active = null
        current.onDismiss()
        return true
    }
}

internal class PanelEntry(
    val id: Any,
    val title: String,
    val width: Dp,
    val onBack: (() -> Unit)?,
    val onDismiss: () -> Unit,
    val content: @Composable ColumnScope.() -> Unit,
)

internal val LocalPanelHost = staticCompositionLocalOf<PanelHostState?> { null }

/** Frosted glass with a hairline rim and dark backing so white icons/text stay legible over bright art. */
@Composable
internal fun Modifier.glass(
    shape: Shape,
    tint: Color = Color(0x8C161618),
    blur: Dp = 28.dp,
    borderColor: Color = ink(0.16f),
    source: HazeState? = LocalGlassSource.current,
): Modifier {
    val base = clip(shape)
    val isLightTint = (tint.red + tint.green + tint.blue) > 1.5f
    val frosted = if (source != null) {
        base.hazeEffect(
            source,
            HazeStyle(
                backgroundColor = if (isLightTint) Color.Transparent else Color(0xC8161618),
                tints = listOf(HazeTint(tint)),
                blurRadius = blur,
                noiseFactor = 0f,
            ),
        )
    } else {
        base.background(tint)
    }
    return frosted.border(1.dp, borderColor, shape)
}

internal val GlassOverlayMenuShape = RoundedCornerShape(14.dp)

@Composable
internal fun GlassMenuHost(host: GlassMenuHostState, hazeState: HazeState? = LocalGlassSource.current) {
    val entry = host.active ?: return
    GlassMenuOverlay(
        anchor = IntOffset(entry.anchorBounds.left, entry.anchorBounds.bottom),
        anchorTop = entry.anchorBounds.top,
        anchorBottom = entry.anchorBounds.bottom,
        onDismiss = {
            host.dismissIf(entry.id)
            entry.onDismiss()
        },
        hazeState = hazeState,
        width = entry.width,
        content = entry.content,
    )
}

/**
 * In-window blurred glassmorphic menu overlay rendered directly inside the screen root,
 * so Haze can sample and blur the player or page canvas behind it with high-contrast backing.
 */
@Composable
internal fun GlassMenuOverlay(
    anchor: IntOffset,
    onDismiss: () -> Unit,
    hazeState: HazeState? = LocalGlassSource.current,
    width: Dp = 240.dp,
    anchorTop: Int = anchor.y,
    anchorBottom: Int = anchor.y,
    content: @Composable ColumnScope.() -> Unit,
) {
    val density = LocalDensity.current
    val marginPx = with(density) { 12.dp.roundToPx() }
    val gapPx = with(density) { 8.dp.roundToPx() }

    BoxWithConstraints(
        Modifier
            .fillMaxSize()
            .clickable(interactionSource = null, indication = null, onClick = onDismiss),
    ) {
        val containerW = constraints.maxWidth
        val containerH = constraints.maxHeight
        val maxMenuHeight = with(density) {
            (containerH - marginPx * 2).coerceAtLeast(160).toDp()
        }

        val cardModifier = Modifier
            .width(width)
            .heightIn(max = maxMenuHeight)
            .clip(GlassOverlayMenuShape)
            .let { base ->
                if (hazeState != null) {
                    base.hazeEffect(
                        hazeState,
                        HazeStyle(
                            backgroundColor = Color(0xC8161618),
                            tints = listOf(HazeTint(Color(0x9E161618))),
                            blurRadius = 28.dp,
                            noiseFactor = 0f,
                        ),
                    )
                } else {
                    base.background(Color(0xEB161618))
                }
            }
            .border(1.dp, Color.White.copy(alpha = 0.16f), GlassOverlayMenuShape)
            .clickable(interactionSource = null, indication = null) {}
            .verticalScroll(rememberScrollState())
            .padding(vertical = 6.dp)

        // Separate child LayoutNode placed at exact (x, y) on frame 1 so both:
        // 1) zero down-then-up jump, and 2) HazeEffectNode reads the exact (x, y) screen bounds.
        Layout(
            modifier = Modifier.fillMaxSize(),
            content = { Column(modifier = cardModifier, content = content) },
        ) { measurables, c ->
            val childConstraints = Constraints(
                minWidth = 0,
                maxWidth = (containerW - marginPx * 2).coerceAtLeast(0),
                minHeight = 0,
                maxHeight = (containerH - marginPx * 2).coerceAtLeast(160),
            )
            val placeable = measurables.first().measure(childConstraints)
            val maxX = (containerW - placeable.width - marginPx).coerceAtLeast(marginPx)
            val x = anchor.x.coerceIn(marginPx, maxX)

            val belowY = anchorBottom + gapPx
            val aboveY = anchorTop - placeable.height - gapPx
            val maxY = (containerH - placeable.height - marginPx).coerceAtLeast(marginPx)
            val y = if (belowY + placeable.height + marginPx <= containerH) {
                belowY.coerceAtLeast(marginPx)
            } else {
                aboveY.coerceIn(marginPx, maxY)
            }
            layout(c.maxWidth, c.maxHeight) {
                placeable.placeRelative(x, y)
            }
        }
    }
}

/**
 * Registers a blurred in-window menu with the nearest [GlassMenuHost].
 * When [expanded] is true, the menu renders as a frosted overlay anchored to [anchorBounds].
 */
@Composable
internal fun GlassMenu(
    expanded: Boolean,
    onDismiss: () -> Unit,
    anchorBounds: IntRect = IntRect.Zero,
    width: Dp = 240.dp,
    content: @Composable ColumnScope.() -> Unit,
) {
    val host = LocalGlassMenuHost.current
    val id = remember { Any() }
    val latestOnDismiss by rememberUpdatedState(onDismiss)
    val latestContent by rememberUpdatedState(content)
    if (host != null) {
        SideEffect {
            if (expanded) {
                val current = host.active
                if (current == null || current.id !== id || current.anchorBounds != anchorBounds || current.width != width) {
                    host.show(
                        GlassMenuEntry(
                            id = id,
                            anchorBounds = anchorBounds,
                            width = width,
                            onDismiss = { latestOnDismiss() },
                            content = { latestContent() },
                        ),
                    )
                }
            } else {
                host.dismissIf(id)
            }
        }
        DisposableEffect(host, id) {
            onDispose { host.dismissIf(id) }
        }
    }
}

@Composable
internal fun MenuRow(
    label: String,
    icon: ImageVector? = null,
    detail: String? = null,
    /** Non-null gives the row a tick column. */
    checked: Boolean? = null,
    enabled: Boolean = true,
    tint: Color = Color.White,
    onClick: () -> Unit,
) {
    val interaction = remember { MutableInteractionSource() }
    val hovered by interaction.collectIsHoveredAsState()
    val alpha = if (enabled) 1f else 0.45f
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 6.dp)
            .clip(RoundedCornerShape(7.dp))
            .background(if (hovered && enabled) ink(0.14f) else Color.Transparent)
            .hoverable(interaction)
            .clickable(interactionSource = interaction, indication = null, enabled = enabled, onClick = onClick)
            .padding(horizontal = 10.dp, vertical = 7.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        if (checked != null) {
            Box(Modifier.size(16.dp)) {
                if (checked) Icon(Icons.Rounded.Check, contentDescription = "On", tint = tint.copy(alpha = alpha), modifier = Modifier.size(16.dp))
            }
        }
        if (icon != null) Icon(icon, contentDescription = null, tint = tint.copy(alpha = 0.88f * alpha), modifier = Modifier.size(18.dp))
        Column(Modifier.weight(1f)) {
            Text(label, style = MaterialTheme.typography.bodyMedium, color = tint.copy(alpha = alpha), maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (detail != null) {
                Text(detail, style = MaterialTheme.typography.bodySmall, color = ink(0.68f * alpha), maxLines = 2, overflow = TextOverflow.Ellipsis)
            }
        }
    }
}

@Composable
internal fun MenuDivider() {
    Spacer(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 5.dp).height(1.dp).background(ink(0.12f)))
}

@Composable
internal fun MenuCaption(text: String, color: Color = ink(0.68f)) {
    Text(
        text,
        style = MaterialTheme.typography.labelSmall,
        color = color,
        modifier = Modifier.padding(horizontal = 16.dp, vertical = 5.dp),
    )
}
