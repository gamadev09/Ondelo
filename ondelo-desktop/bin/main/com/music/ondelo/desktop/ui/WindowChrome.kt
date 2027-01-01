package com.music.ondelo.desktop.ui

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.runtime.Composable
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp

/** What the app has to leave room for or do itself around the window's frame, which differs by system. */
internal class Chrome(
    /** The close, minimize and zoom buttons sit over the top left corner. */
    val macOs: Boolean = false,
    /**
     * The width the system's own window buttons take at the top right corner, over the toolbar.
     * Zero where the window keeps an ordinary title bar above the page.
     */
    val captionInset: Dp = 0.dp,
    /** Height of the main toolbar row, matched to the OS window buttons. */
    val toolbarHeight: Dp = ToolbarHeight,
    /** Wraps content that the window can be dragged by. */
    val dragArea: @Composable (Modifier, @Composable BoxScope.() -> Unit) -> Unit = { modifier, content -> Box(modifier, content = content) },
)

internal val LocalChrome = staticCompositionLocalOf { Chrome() }

@Composable
internal fun DragArea(modifier: Modifier = Modifier, content: @Composable BoxScope.() -> Unit) = LocalChrome.current.dragArea(modifier, content)
