package com.music.ondelo.ui.player

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.BlurEffect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.TileMode
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.graphics.drawscope.withTransform
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.layer.GraphicsLayer
import androidx.compose.ui.graphics.layer.drawLayer
import androidx.compose.ui.unit.dp
import kotlin.math.max

/*
 * The playing clip, drawn a second time behind the whole player: blurred, scaled to
 * cover the screen, moving with it. Apple Music's way with motion artwork: the clip
 * stays uncropped at its own shape at the top, and its own frames carry on, blurred,
 * behind the controls.
 *
 * Without a second video. The clip's view is recorded into a [GraphicsLayer] where it
 * is drawn ([mirroredInto]), and that same recording is drawn again here. A layer is
 * a reference to what was drawn, not a copy of it, so each new video frame reaches the
 * backdrop with the clip, at the cost of a blur and no second decoder.
 */

/** Draws as normal, and records what was drawn into [layer] for a [CanvasMirrorBackdrop]. */
internal fun Modifier.mirroredInto(layer: GraphicsLayer?): Modifier =
    if (layer == null) this else drawWithContent {
        layer.record { this@drawWithContent.drawContent() }
        drawLayer(layer)
    }

/**
 * [layer] blurred over the whole of this box.
 *
 * @param contentHeightPx how much of the recording, from its top, is picture: a tall
 *   clip's view fills the screen but its picture ends partway down. 0 for all of it.
 * @param alpha read in the draw phase, so a fade costs no recomposition.
 */
@Composable
internal fun CanvasMirrorBackdrop(
    layer: GraphicsLayer,
    contentHeightPx: () -> Float,
    alpha: () -> Float,
    modifier: Modifier = Modifier,
) {
    BoxWithConstraints(modifier.fillMaxSize().graphicsLayer { this.alpha = alpha() }) {
        // At the screen's own resolution: drawn smaller and scaled up, the clip turned
        // to visible blocks wherever the blur didn't fully hide them. The blur itself
        // works on a reduced copy internally, without that.
        val reduced = 1f / MIRROR_DOWNSCALE
        Box(
            Modifier
                .align(Alignment.Center)
                .size(maxWidth * reduced, maxHeight * reduced)
                .graphicsLayer {
                    val scale = MIRROR_DOWNSCALE * MIRROR_OVERSCAN
                    scaleX = scale
                    scaleY = scale
                    val radius = (MIRROR_BLUR * reduced).toPx()
                    renderEffect = BlurEffect(radius, radius, TileMode.Clamp)
                    clip = true
                }
                .drawBehind {
                    val source = layer.size
                    if (source.width <= 0 || source.height <= 0) return@drawBehind
                    val pictureHeight = contentHeightPx().takeIf { it > 0f && it < source.height }
                        ?: source.height.toFloat()
                    // The picture scaled to cover this box, centred: what's past its
                    // bottom (the empty rest of a tall clip's view) lands outside.
                    val scale = max(size.width / source.width, size.height / pictureHeight)
                    val left = (size.width - source.width * scale) / 2f
                    val top = (size.height - pictureHeight * scale) / 2f
                    clipRect {
                        withTransform({
                            translate(left, top)
                            scale(scale, scale, pivot = Offset.Zero)
                        }) {
                            drawLayer(layer)
                        }
                    }
                },
        )
        // White text stays readable over the brightest of clips.
        Box(Modifier.fillMaxSize().background(Color.Black.copy(alpha = MIRROR_SCRIM)))
    }
}

/** 1: full resolution. Above 1 draws the clip that much smaller and scales it up, which pixelates. */
private const val MIRROR_DOWNSCALE = 1f

/** Past the screen's edges, so the blur's soft border stays out of sight; the desktop's 1.35. */
private const val MIRROR_OVERSCAN = 1.35f

/** The blur at full size; the desktop's backdrop uses the same. */
private val MIRROR_BLUR = 75.dp

private const val MIRROR_SCRIM = 0.4f
