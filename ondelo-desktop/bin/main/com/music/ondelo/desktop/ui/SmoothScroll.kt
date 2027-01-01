package com.music.ondelo.desktop.ui

import androidx.compose.foundation.gestures.ScrollableState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.isShiftPressed
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.channels.Channel
import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.sign

private val isMacOs = System.getProperty("os.name").orEmpty().lowercase().contains("mac")

private class SmoothScrollDriver {
    var pendingPx: Float = 0f
    val wake = Channel<Unit>(Channel.CONFLATED)

    fun push(deltaPx: Float) {
        if (deltaPx == 0f) return
        // Instant direction reversal so scrolling never feels mushy.
        if (pendingPx != 0f && sign(deltaPx) != sign(pendingPx)) {
            pendingPx = 0f
        }
        pendingPx = (pendingPx + deltaPx).coerceIn(-3600f, 3600f)
        wake.trySend(Unit)
    }
}

/**
 * Smooth 60/120+ FPS inertial mouse-wheel scrolling for Windows & Linux.
 *
 * Intercepts discrete wheel notches and eases them via exponential decay in a single
 * `withFrameNanos` loop (zero recompositions), while leaving macOS's native Cocoa inertia intact.
 */
@OptIn(ExperimentalComposeUiApi::class)
@Composable
internal fun Modifier.smoothWheelScroll(
    state: ScrollableState,
    horizontal: Boolean = false,
): Modifier {
    if (isMacOs) return this
    val density = LocalDensity.current
    val stepPx = remember(density) { with(density) { 92.dp.toPx() } }
    val driver = remember(state) { SmoothScrollDriver() }

    LaunchedEffect(state, driver) {
        while (true) {
            driver.wake.receive()
            var lastNanos = 0L
            while (abs(driver.pendingPx) > 0.25f) {
                withFrameNanos { frameNanos ->
                    if (lastNanos == 0L) {
                        lastNanos = frameNanos
                        return@withFrameNanos
                    }
                    val dt = ((frameNanos - lastNanos) / 1_000_000_000.0).coerceIn(0.001, 0.05)
                    lastNanos = frameNanos
                    val factor = (1.0 - exp(-dt / 0.072)).toFloat()
                    val step = if (abs(driver.pendingPx) < 0.6f) driver.pendingPx else driver.pendingPx * factor
                    val consumed = state.dispatchRawDelta(step)
                    driver.pendingPx -= step
                    if (abs(consumed) < 0.05f && abs(step) > 0.6f) {
                        driver.pendingPx = 0f
                    }
                }
            }
            driver.pendingPx = 0f
        }
    }

    return this.pointerInput(state, horizontal, stepPx) {
        awaitPointerEventScope {
            while (true) {
                val event = awaitPointerEvent(PointerEventPass.Initial)
                if (event.type != PointerEventType.Scroll || event.changes.any { it.isConsumed }) continue
                val x = event.changes.sumOf { it.scrollDelta.x.toDouble() }.toFloat()
                val y = event.changes.sumOf { it.scrollDelta.y.toDouble() }.toFloat()
                val delta = if (horizontal) {
                    if (abs(x) > abs(y)) x else if (event.keyboardModifiers.isShiftPressed) y else 0f
                } else {
                    if (!event.keyboardModifiers.isShiftPressed && abs(y) >= abs(x)) y else 0f
                }
                if (delta != 0f) {
                    driver.push(delta * stepPx)
                    event.changes.forEach { it.consume() }
                }
            }
        }
    }
}
