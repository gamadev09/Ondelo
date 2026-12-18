package com.music.ondelo.ui.player

import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.BlurEffect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.TileMode
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.unit.dp
import com.music.ondelo.data.canvas.CanvasArtwork

/**
 * The song's animated artwork behind the open lyrics or queue, blurred and moving,
 * as the desktop player shows it. Under the main controls the clip itself fills the
 * screen instead, blurred live by the deck's glass: this plays only once a panel has
 * hidden that clip, so there is one video at a time.
 *
 * The clip is drawn at the screen's own resolution: drawn smaller and scaled up,
 * it showed as blocks wherever the blur didn't fully hide them. Scaled a little
 * past the edges, so the blur's soft border stays off screen.
 *
 * Only where a layer can be blurred (Android 12 and up, the desktop): elsewhere
 * the caller leaves the mesh as it was.
 */
@Composable
internal fun PlayerCanvasBackdrop(
    clip: CanvasArtwork,
    isPlaying: Boolean,
    shown: Boolean,
    modifier: Modifier = Modifier,
) {
    val alpha by animateFloatAsState(
        targetValue = if (shown) 1f else 0f,
        animationSpec = tween(PLAYER_CANVAS_FADE_MS, easing = FastOutSlowInEasing),
        label = "playerCanvasBackdrop",
    )
    if (!shown && alpha == 0f) return
    BoxWithConstraints(modifier.fillMaxSize().graphicsLayer { this.alpha = alpha }) {
        val reduced = 1f / PLAYER_CANVAS_DOWNSCALE
        Box(
            Modifier
                .align(Alignment.Center)
                .size(maxWidth * reduced, maxHeight * reduced)
                .graphicsLayer {
                    val scale = PLAYER_CANVAS_DOWNSCALE * PLAYER_CANVAS_OVERSCAN
                    scaleX = scale
                    scaleY = scale
                    val radius = (PLAYER_CANVAS_BLUR * reduced).toPx()
                    renderEffect = BlurEffect(radius, radius, TileMode.Clamp)
                },
        ) {
            // A new song's clip gets a player of its own, fading in over nothing, rather
            // than the last one's decoder switching sources under the blur.
            key(clip.url) {
                CanvasArtworkPlayer(
                    canvas = clip,
                    isPlaying = isPlaying,
                    contentMode = CanvasContentMode.CROP,
                    modifier = Modifier.fillMaxSize(),
                )
            }
        }
        // White lyrics stay readable over the brightest of clips.
        Box(Modifier.fillMaxSize().background(Color.Black.copy(alpha = PLAYER_CANVAS_SCRIM)))
    }
}

/** 1: full resolution. Above 1 draws the clip that much smaller and scales it up, which pixelates. */
private const val PLAYER_CANVAS_DOWNSCALE = 1f

/** Past the screen's edges, so the blur's soft border stays out of sight; the desktop's 1.35. */
private const val PLAYER_CANVAS_OVERSCAN = 1.35f

/** The blur at full size; the desktop's backdrop uses the same. */
private val PLAYER_CANVAS_BLUR = 75.dp

/** The desktop player's scrim over its blurred artwork. */
private const val PLAYER_CANVAS_SCRIM = 0.4f

private const val PLAYER_CANVAS_FADE_MS = 600
