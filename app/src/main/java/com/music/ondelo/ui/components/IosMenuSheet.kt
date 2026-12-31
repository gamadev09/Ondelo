package com.music.ondelo.ui.components

import android.provider.Settings
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.music.ondelo.data.settings.AppSettings
import com.music.ondelo.ui.components.backdrop.Backdrop
import com.music.ondelo.ui.components.backdrop.backdrops.SnapshotBackdrop
import com.music.ondelo.ui.player.PlayerBackHandler
import com.music.ondelo.ui.player.additiveChrome
import com.music.ondelo.ui.utils.containSheetGestures
import dev.chrisbanes.haze.HazeState
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull

/** The song menu sheet's outline: rounded along the top, square where it meets the screen's bottom edge. */
private val SheetShape: Shape = RoundedCornerShape(topStart = 34.dp, topEnd = 34.dp)

/** Drag the sheet down this far and let go, and it closes. */
private val DISMISS_DRAG = 110.dp

/**
 * The song menu's frame: a frosted sheet that rises from the bottom of the
 * screen, with a grabber at its top. It is the same glass as [IosMenuPopover]'s
 * panel — [backdrop] or [hazeState] blurred under it, opaque under "Reduce
 * dynamic blur" — only laid along the bottom edge instead of hung off a button.
 *
 * Tapping the dimmed page above it, pressing back, or pulling it down closes it.
 *
 * [item] is non-null while the sheet is wanted; the last one is kept so the
 * sheet can slide out after the caller has let go of it.
 */
@Composable
fun <T : Any> IosMenuSheet(
    item: T?,
    onDismiss: () -> Unit,
    backdrop: Backdrop? = null,
    hazeState: HazeState? = null,
    content: @Composable (T) -> Unit,
) {
    var last by remember { mutableStateOf<T?>(null) }
    if (item != null && item != last) SideEffect { last = item }
    val shown = item ?: last ?: return
    val open = item != null

    val context = LocalContext.current
    val appReduceAnimation by AppSettings.reduceAnimation.collectAsStateWithLifecycle()
    val systemAnimationsOff = remember(context) {
        runCatching {
            Settings.Global.getFloat(context.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f
        }.getOrDefault(false)
    }
    val reduceMotion = appReduceAnimation || systemAnimationsOff

    // 0 = hidden below the screen, 1 = fully up.
    val progress = remember { Animatable(0f) }
    var sheetHeight by remember { mutableFloatStateOf(0f) }
    var drag by remember { mutableFloatStateOf(0f) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(open) {
        if (open) {
            drag = 0f
            if (progress.value == 0f) {
                // Wait for the first frame and the still the frost blurs, as
                // the floating menu does, so the slide doesn't jump.
                withFrameNanos { }
                withFrameNanos { }
                (backdrop as? SnapshotBackdrop)?.takeIf {
                    isGlassSupported() && !AppSettings.reduceDynamicBlur.value
                }?.let { still ->
                    withTimeoutOrNull(STILL_WAIT_MS) { snapshotFlow { still.hasStill }.first { it } }
                }
            }
            progress.animateTo(
                1f,
                if (reduceMotion) {
                    tween(durationMillis = 120, easing = LinearEasing)
                } else {
                    spring(dampingRatio = Spring.DampingRatioNoBouncy, stiffness = 500f)
                },
            )
        } else {
            progress.animateTo(0f, tween(durationMillis = if (reduceMotion) 100 else 220, easing = FastOutSlowInEasing))
            last = null
            drag = 0f
        }
    }

    PlayerBackHandler(enabled = open, onBack = onDismiss)

    val dark = MaterialTheme.colorScheme.background.luminance() < 0.5f
    val plain by AppSettings.disableBlendEffects.collectAsStateWithLifecycle()
    val scrim = Color.Black.copy(alpha = if (dark) 0.38f else 0.18f)
    val density = LocalDensity.current
    val dismissPx = with(density) { DISMISS_DRAG.toPx() }
    val topInset = WindowInsets.statusBars.asPaddingValues().calculateTopPadding()

    BoxWithConstraints(
        Modifier
            .fillMaxSize()
            .containSheetGestures(),
        contentAlignment = Alignment.BottomCenter,
    ) {
        val maxSheet = (maxHeight - topInset - 24.dp).coerceAtLeast(160.dp)
        Box(
            Modifier
                .fillMaxSize()
                .graphicsLayer { alpha = progress.value.coerceIn(0f, 1f) }
                .background(scrim)
                .clickable(
                    interactionSource = remember { MutableInteractionSource() },
                    indication = null,
                    enabled = open,
                    onClick = onDismiss,
                ),
        )
        Box(
            Modifier
                .widthIn(max = 560.dp)
                .fillMaxWidth()
                .heightIn(max = maxSheet)
                .onSizeChanged { sheetHeight = it.height.toFloat() }
                .graphicsLayer {
                    val hidden = if (sheetHeight > 0f) sheetHeight else size.height
                    translationY = (1f - progress.value) * hidden + drag
                    if (reduceMotion) alpha = progress.value.coerceIn(0f, 1f)
                }
                // Taps between rows land on the sheet, not the scrim under it.
                .pointerInput(Unit) {}
                .pointerInput(open) {
                    if (!open) return@pointerInput
                    detectVerticalDragGestures(
                        onVerticalDrag = { change, amount ->
                            change.consume()
                            drag = (drag + amount).coerceAtLeast(0f)
                        },
                        onDragEnd = {
                            if (drag > dismissPx) onDismiss() else scope.launch {
                                Animatable(drag).animateTo(0f, spring(stiffness = 700f)) { drag = value }
                            }
                        },
                        onDragCancel = { drag = 0f },
                    )
                }
                .iosMenuPanel(
                    translucent = true,
                    backdrop = backdrop,
                    hazeState = hazeState,
                    rimOverride = Color.Transparent,
                    shape = SheetShape,
                ),
        ) {
            Column(
                Modifier
                    .then(
                        if (dark && !plain) {
                            Modifier.additiveChrome(true)
                        } else {
                            Modifier.graphicsLayer { compositingStrategy = CompositingStrategy.Offscreen }
                        },
                    )
                    .windowInsetsPadding(WindowInsets.navigationBars)
                    .padding(bottom = 8.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                // The grabber: says the sheet can be pulled down.
                Box(
                    Modifier
                        .padding(top = 8.dp, bottom = 4.dp)
                        .size(width = 38.dp, height = 5.dp)
                        .background(iosMenuColors().secondaryLabel.copy(alpha = 0.45f), RoundedCornerShape(50)),
                )
                Box(Modifier.fillMaxWidth().height(2.dp))
                content(shown)
            }
        }
    }
}
