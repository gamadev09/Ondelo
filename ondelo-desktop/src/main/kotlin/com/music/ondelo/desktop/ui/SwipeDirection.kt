package com.music.ondelo.desktop.ui

import androidx.compose.ui.input.pointer.PointerEvent
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.isShiftPressed
import kotlin.math.abs

/**
 * Keeps a swipe to one direction: down the page without nudging the shelves, or along a shelf without moving the page.
 *
 * A trackpad swipe is never quite straight, and its sideways and vertical parts arrive as separate events, each of
 * which something would take for a scroll meant for it. So the last few events are weighed together, and only the
 * ones that go the way of the swipe as a whole get through.
 */
internal class SwipeDirection {
    private var across = 0f
    private var along = 0f
    private var sideways = false
    private var last = 0L

    /** To be called with each event before anything else sees it. */
    fun filter(event: PointerEvent) {
        if (event.type != PointerEventType.Scroll) return
        val change = event.changes.firstOrNull() ?: return
        val shift = event.keyboardModifiers.isShiftPressed
        val x = abs(change.scrollDelta.x) + if (shift) abs(change.scrollDelta.y) else 0f
        val y = if (shift) 0f else abs(change.scrollDelta.y)
        if (change.uptimeMillis - last > PAUSE_MS) {
            across = 0f
            along = 0f
            sideways = false
        }
        last = change.uptimeMillis
        // Older events count for less, so a swipe can turn a corner without stopping first.
        across = across * MEMORY + x
        along = along * MEMORY + y
        // Changing direction takes a clear lead, or a diagonal swipe would flicker between the two.
        if (sideways) {
            if (along > across * LEAD) sideways = false
        } else if (across > along * LEAD) {
            sideways = true
        }
        val stray = if (sideways) x == 0f else y == 0f
        if (stray) event.changes.forEach { it.consume() }
    }

    private companion object {
        const val PAUSE_MS = 200L
        const val MEMORY = 0.85f
        const val LEAD = 1.5f
    }
}
