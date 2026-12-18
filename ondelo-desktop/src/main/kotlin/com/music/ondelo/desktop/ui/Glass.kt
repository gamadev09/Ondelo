package com.music.ondelo.desktop.ui

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.hoverable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsHoveredAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.DpOffset
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.PopupProperties
import dev.chrisbanes.haze.HazeState
import dev.chrisbanes.haze.HazeStyle
import dev.chrisbanes.haze.HazeTint
import dev.chrisbanes.haze.hazeEffect

/** The page that glass laid over it blurs, or null where there's nothing behind to see. */
internal val LocalGlassSource = staticCompositionLocalOf<HazeState?> { null }

/** Frosted glass with a hairline rim: what's behind shows through as colour. */
@Composable
internal fun Modifier.glass(shape: Shape, tint: Color = ink(0.06f), blur: Dp = 28.dp): Modifier {
    val source = LocalGlassSource.current
    val base = clip(shape)
    val frosted = if (source != null) {
        base.hazeEffect(
            source,
            HazeStyle(backgroundColor = PageBackground, tints = listOf(HazeTint(tint)), blurRadius = blur, noiseFactor = 0f),
        )
    } else {
        base.background(ink(0.08f)).background(tint)
    }
    return frosted.border(1.dp, ink(0.14f), shape)
}

private val MenuShape = RoundedCornerShape(12.dp)
private val GlassOverlayMenuShape = RoundedCornerShape(14.dp)

/**
 * In-window blurred glassmorphic menu overlay rendered directly inside the screen root,
 * so Haze can sample and blur the player or page canvas behind it.
 */
@Composable
internal fun GlassMenuOverlay(
    anchor: IntOffset,
    onDismiss: () -> Unit,
    hazeState: HazeState? = LocalGlassSource.current,
    width: Dp = 240.dp,
    content: @Composable ColumnScope.() -> Unit,
) {
    val density = LocalDensity.current
    var menuSize by remember { mutableStateOf(IntSize.Zero) }
    var containerSize by remember { mutableStateOf(IntSize.Zero) }
    val marginPx = with(density) { 12.dp.roundToPx() }
    val gapPx = with(density) { 8.dp.roundToPx() }

    Box(
        Modifier
            .fillMaxSize()
            .onSizeChanged { containerSize = it }
            .clickable(interactionSource = null, indication = null, onClick = onDismiss),
    ) {
        val placedOffset = remember(anchor, menuSize, containerSize, marginPx, gapPx) {
            if (containerSize == IntSize.Zero || menuSize == IntSize.Zero) {
                anchor
            } else {
                val maxX = (containerSize.width - menuSize.width - marginPx).coerceAtLeast(marginPx)
                val x = anchor.x.coerceIn(marginPx, maxX)

                val belowY = anchor.y + gapPx
                val aboveY = anchor.y - menuSize.height - gapPx
                val maxY = (containerSize.height - menuSize.height - marginPx).coerceAtLeast(marginPx)
                val y = if (belowY + menuSize.height + marginPx <= containerSize.height) {
                    belowY.coerceAtLeast(marginPx)
                } else {
                    aboveY.coerceIn(marginPx, maxY)
                }
                IntOffset(x, y)
            }
        }

        val cardModifier = Modifier
            .offset { placedOffset }
            .onSizeChanged { menuSize = it }
            .width(width)
            .clip(GlassOverlayMenuShape)
            .let { base ->
                if (hazeState != null) {
                    base.hazeEffect(
                        hazeState,
                        HazeStyle(
                            backgroundColor = Color.Black.copy(alpha = 0.45f),
                            tints = listOf(HazeTint(Color.White.copy(alpha = 0.06f))),
                            blurRadius = 24.dp,
                            noiseFactor = 0f,
                        ),
                    )
                } else {
                    base.background(Color.Black.copy(alpha = 0.72f))
                }
            }
            .border(1.dp, Color.White.copy(alpha = 0.14f), GlassOverlayMenuShape)
            .clickable(interactionSource = null, indication = null) {}
            .padding(vertical = 6.dp)

        Column(modifier = cardModifier, content = content)
    }
}

@Composable
internal fun GlassMenu(
    expanded: Boolean,
    onDismiss: () -> Unit,
    width: Dp = 240.dp,
    modifier: Modifier = Modifier,
    offset: DpOffset = DpOffset.Zero,
    focusable: Boolean = true,
    content: @Composable ColumnScope.() -> Unit,
) {
    DropdownMenu(
        expanded = expanded,
        onDismissRequest = onDismiss,
        offset = offset,
        properties = PopupProperties(focusable = focusable),
        containerColor = Color(0xFF222225),
        tonalElevation = 0.dp,
        shadowElevation = 12.dp,
        shape = MenuShape,
        border = BorderStroke(1.dp, ink(0.14f)),
        modifier = modifier.width(width),
        content = content,
    )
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
    val alpha = if (enabled) 1f else 0.4f
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 6.dp)
            .clip(RoundedCornerShape(7.dp))
            .background(if (hovered && enabled) ink(0.12f) else Color.Transparent)
            .hoverable(interaction)
            .clickable(interactionSource = interaction, indication = null, enabled = enabled, onClick = onClick)
            .padding(horizontal = 10.dp, vertical = 7.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        if (checked != null) {
            Box(Modifier.size(16.dp)) {
                if (checked) Icon(Icons.Rounded.Check, contentDescription = "On", tint = tint, modifier = Modifier.size(16.dp))
            }
        }
        if (icon != null) Icon(icon, contentDescription = null, tint = tint.copy(alpha = 0.85f * alpha), modifier = Modifier.size(18.dp))
        Column(Modifier.weight(1f)) {
            Text(label, style = MaterialTheme.typography.bodyMedium, color = tint.copy(alpha = alpha), maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (detail != null) {
                Text(detail, style = MaterialTheme.typography.bodySmall, color = ink(0.55f), maxLines = 2, overflow = TextOverflow.Ellipsis)
            }
        }
    }
}

@Composable
internal fun MenuDivider() {
    Spacer(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 5.dp).height(1.dp).background(ink(0.1f)))
}

@Composable
internal fun MenuCaption(text: String, color: Color = ink(0.55f)) {
    Text(
        text,
        style = MaterialTheme.typography.labelSmall,
        color = color,
        modifier = Modifier.padding(horizontal = 16.dp, vertical = 5.dp),
    )
}
