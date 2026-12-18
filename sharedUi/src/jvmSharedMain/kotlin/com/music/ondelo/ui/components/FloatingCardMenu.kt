package com.music.ondelo.ui.components

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.unit.DpOffset
import androidx.compose.ui.unit.dp

/** The floating card's outline: one large, soft corner all round. */
val FloatingCardShape = RoundedCornerShape(26.dp)

/** The card's slab on a dark page, and the text drawn on it. */
val FloatingCardDark = Color(0xFC1A1A1E)

/** The card's slab on a light page. */
val FloatingCardLight = Color(0xFCF6F6F7)

/**
 * The small menus that pop out to the side of a button — sort order, repeat
 * and shuffle, a language list — as one floating card: a large rounded corner,
 * a deep soft shadow, no outline, and a near-opaque slab so it reads over any
 * picture. The same card in every place, so these menus stop looking like
 * three different apps.
 *
 * [dark] forces the dark card, for menus over the player, which is always
 * dark; otherwise it follows the page.
 */
@Composable
fun FloatingCardMenu(
    expanded: Boolean,
    onDismissRequest: () -> Unit,
    modifier: Modifier = Modifier,
    dark: Boolean = MaterialTheme.colorScheme.background.luminance() < 0.5f,
    offset: DpOffset = DpOffset(0.dp, 6.dp),
    content: @Composable ColumnScope.() -> Unit,
) {
    DropdownMenu(
        expanded = expanded,
        onDismissRequest = onDismissRequest,
        modifier = modifier.widthIn(min = 220.dp).padding(vertical = 2.dp),
        offset = offset,
        shape = FloatingCardShape,
        containerColor = if (dark) FloatingCardDark else FloatingCardLight,
        tonalElevation = 0.dp,
        shadowElevation = 24.dp,
        border = BorderStroke(
            1.dp,
            if (dark) Color.White.copy(alpha = 0.12f) else Color.Black.copy(alpha = 0.08f),
        ),
    ) {
        CompositionLocalProvider(
            LocalContentColor provides if (dark) Color.White else Color(0xFF1A1A1A),
        ) {
            content()
        }
    }
}
