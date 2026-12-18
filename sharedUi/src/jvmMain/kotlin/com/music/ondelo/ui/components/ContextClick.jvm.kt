package com.music.ondelo.ui.components

import androidx.compose.ui.Modifier
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isShiftPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.isSecondaryPressed
import androidx.compose.ui.input.pointer.pointerInput

/**
 * A right-click, or from the keyboard the Menu key or Shift+F10 on the focused
 * item — the same keys every desktop uses for a context menu, so the menu is
 * reachable without a mouse.
 */
actual fun Modifier.contextClick(onClick: (() -> Unit)?): Modifier =
    if (onClick == null) {
        this
    } else {
        onPreviewKeyEvent { event ->
            val menuKey = event.key == Key.Menu || (event.key == Key.F10 && event.isShiftPressed)
            if (menuKey && event.type == KeyEventType.KeyDown) {
                onClick()
                true
            } else {
                false
            }
        }.pointerInput(onClick) {
            awaitPointerEventScope {
                while (true) {
                    val event = awaitPointerEvent(androidx.compose.ui.input.pointer.PointerEventPass.Initial)
                    if (event.type == PointerEventType.Press && event.buttons.isSecondaryPressed) {
                        event.changes.forEach { it.consume() }
                        onClick()
                    }
                }
            }
        }
    }
