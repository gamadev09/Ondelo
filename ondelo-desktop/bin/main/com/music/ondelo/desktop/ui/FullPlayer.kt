package com.music.ondelo.desktop.ui

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.expandHorizontally
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkHorizontally
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.KeyboardArrowDown
import androidx.compose.material.icons.rounded.MoreHoriz
import androidx.compose.material.icons.rounded.Settings
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.State
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntRect
import androidx.compose.ui.unit.coerceIn
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.min
import coil3.SingletonImageLoader
import coil3.compose.LocalPlatformContext
import coil3.request.ImageRequest
import coil3.request.SuccessResult
import com.music.ondelo.data.model.Song
import com.music.ondelo.desktop.AppState
import com.music.ondelo.desktop.DesktopAnimatedArtworkResolver
import com.music.ondelo.desktop.Drawer
import com.music.ondelo.desktop.leadArtist
import com.music.ondelo.desktop.rememberClipFrameState
import com.music.ondelo.ui.components.contextClick
import com.music.ondelo.ui.graphics.paletteSwatches
import com.music.ondelo.ui.graphics.toImageBitmap
import com.music.ondelo.ui.icons.BitChordIcons
import dev.chrisbanes.haze.HazeState
import dev.chrisbanes.haze.hazeSource
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.withContext
import java.util.concurrent.ConcurrentHashMap
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sin

/** Clear of the title bar, as on the Mac. */
private val ButtonsTop = 44.dp

/** The full-window player: cover and controls on the left, lyrics or the queue on the right. */
@Composable
internal fun FullPlayer(
    app: AppState,
    clip: State<ImageBitmap?>,
    playerGlass: HazeState = remember { HazeState() },
    glassActive: Boolean = false,
    onMorePositioned: (IntRect) -> Unit = {},
    onMoreToggle: (Song) -> Unit = { app.songMenu = if (app.songMenu != null) null else it },
) {
    val song = app.player.currentSong.collectAsState().value ?: return
    val buttonsTop = if (LocalChrome.current.captionInset > 0.dp) ToolbarHeight + 8.dp else ButtonsTop
    var pane by rememberSaveable { mutableStateOf<Drawer?>(Drawer.Lyrics) }
    val shownPane = remember { mutableStateOf(Drawer.Lyrics) }
    pane?.let { shownPane.value = it }
    // Takes every click, so nothing behind it answers.
    Box(Modifier.fillMaxSize().clickable(interactionSource = null, indication = null) {}) {
        // Only attach hazeSource when a menu/dialog/overlay is open so normal 60-FPS playback & lyrics
        // pay zero offscreen copy cost, while right-click menus still get full live frosted glass blur.
        Box(Modifier.fillMaxSize().then(if (glassActive) Modifier.hazeSource(playerGlass) else Modifier)) {
            ArtworkBackdrop(song.thumbnailUrl, clip)
            CompositionLocalProvider(LocalGlassSource provides null) {
                BoxWithConstraints(Modifier.fillMaxSize()) {
                    val windowWidth = maxWidth
                    val cover = min(maxWidth * (if (pane == null) 0.5f else 0.34f), maxHeight - 340.dp).coerceIn(180.dp, 620.dp)
                    Row {
                        Box(Modifier.weight(1f).fillMaxHeight(), contentAlignment = Alignment.Center) {
                            Deck(
                                app = app,
                                song = song,
                                clip = clip,
                                side = cover,
                                onMorePositioned = onMorePositioned,
                                onMoreToggle = { onMoreToggle(song) },
                            )
                        }
                        AnimatedVisibility(pane != null, enter = fadeIn() + expandHorizontally(), exit = fadeOut() + shrinkHorizontally()) {
                            Box(Modifier.width(windowWidth * 0.52f).fillMaxHeight().padding(end = 48.dp, top = buttonsTop, bottom = 24.dp)) {
                                if (shownPane.value == Drawer.Queue) {
                                    QueuePanel(app, showHeader = true, modifier = Modifier.fillMaxSize().padding(top = 8.dp))
                                } else {
                                    LyricsPanel(app, textScale = (windowWidth / 1050.dp).coerceIn(1f, 1.5f))
                                }
                            }
                        }
                    }
                }
            }
        }
        DragArea(Modifier.fillMaxWidth().height(buttonsTop)) {}
        // Clear of the window's own caption buttons on Windows.
        CompositionLocalProvider(LocalGlassSource provides null) {
            Row(Modifier.align(Alignment.TopEnd).padding(top = buttonsTop, end = 48.dp), horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                fun toggle(which: Drawer) { pane = if (pane == which) null else which }
                GlassDisc("Lyrics", BitChordIcons.LyricsQuote, active = pane == Drawer.Lyrics) { toggle(Drawer.Lyrics) }
                GlassDisc("Queue", BitChordIcons.Queue, active = pane == Drawer.Queue) { toggle(Drawer.Queue) }
                GlassDisc("Settings", Icons.Rounded.Settings, active = app.settingsOpen) { app.settingsOpen = true }
                GlassDisc("Close Now Playing", Icons.Rounded.KeyboardArrowDown) { app.fullPlayer = false }
            }
        }
    }
}

@Composable
private fun Deck(
    app: AppState,
    song: Song,
    clip: State<ImageBitmap?>,
    side: Dp,
    onMorePositioned: (IntRect) -> Unit,
    onMoreToggle: () -> Unit,
) {
    val shape = RoundedCornerShape(16.dp)
    Column(Modifier.width(maxOf(side, 320.dp)), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(18.dp)) {
        Box(Modifier.size(side).shadow(30.dp, shape, ambientColor = Color.Black, spotColor = Color.Black).clip(shape)) {
            Cover(song.thumbnailUrl, Modifier.fillMaxSize(), pixels = 1200, corner = 16.dp)
            AnimatedCoverOverlay(clip)
        }
        Row(Modifier.contextClick { app.songMenu = song }, verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Column(Modifier.weight(1f)) {
                Text(song.title, style = MaterialTheme.typography.headlineMedium, color = Color.White, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(song.leadArtist, style = MaterialTheme.typography.titleMedium, color = ink(0.65f), maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            val liked = app.isLiked(song)
            GlassDisc(if (liked) "Remove From Liked" else "Like", if (liked) BitChordIcons.Check else BitChordIcons.Plus, active = liked) { app.toggleLike(song) }
            Box(
                Modifier.onGloballyPositioned { coords ->
                    val bounds = coords.boundsInRoot()
                    onMorePositioned(IntRect(bounds.left.roundToInt(), bounds.top.roundToInt(), bounds.right.roundToInt(), bounds.bottom.roundToInt()))
                },
            ) {
                GlassDisc("More", Icons.Rounded.MoreHoriz, active = app.songMenu != null, onClick = onMoreToggle)
            }
        }
        Column {
            val quality by app.player.audioQualityLabel.collectAsState()
            val mix by app.player.activeMixPlan.collectAsState()
            Scrubber(app) { shown, length, track ->
                track(Modifier.fillMaxWidth(), 7.dp, 11.dp)
                Box(Modifier.fillMaxWidth()) {
                    val style = MaterialTheme.typography.labelMedium
                    Text(formatTime(shown), style = style, color = ink(0.6f))
                    (if (mix != null) "Mixing" else quality)?.let { Text(it, style = style, color = ink(0.6f), modifier = Modifier.align(Alignment.Center)) }
                    Text("-${formatTime(length - shown)}", style = style, color = ink(0.6f), modifier = Modifier.align(Alignment.CenterEnd))
                }
            }
        }
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.SpaceBetween) {
            OutputButton(app, size = 23.dp, showsVolume = true)
            Transport(app, scale = 1.5f)
            RepeatButton(app, size = 23.dp)
        }
    }
}

private val DEFAULT_MESH_COLORS = listOf(
    Color(0xFF2B2B32),
    Color(0xFF3A3A44),
    Color(0xFF23232A),
    Color(0xFF32323C),
    Color(0xFF141418),
)

private val staticMeshCache = ConcurrentHashMap<String, List<Color>>()

/**
 * Apple Music-style living ambient mesh gradient.
 *
 * Extracts 4 quadrant colors + a dark base color with zero live blur passes:
 * - When animated artwork ([clip]) is active, periodically samples its live frames (~1.2s) so the
 *   mesh always tracks the animated cover's colors even when they differ from the static thumbnail.
 * - Otherwise extracts and caches the palette once from the static cover [url].
 */
@Composable
private fun AnimatedCoverOverlay(clip: State<ImageBitmap?>) {
    val frame = clip.value
    val shown by animateFloatAsState(if (frame != null) 1f else 0f, tween(500))
    if (frame != null) {
        Image(
            frame,
            contentDescription = null,
            contentScale = ContentScale.Crop,
            modifier = Modifier.fillMaxSize().graphicsLayer { alpha = shown },
        )
    }
}

@Composable
internal fun ArtworkBackdrop(url: String?, clip: State<ImageBitmap?>, modifier: Modifier = Modifier) {
    val context = LocalPlatformContext.current
    val hasClip by remember(clip) { derivedStateOf { clip.value != null } }
    val targetColors = remember { Array(5) { DEFAULT_MESH_COLORS[it] } }
    val currentColors = remember { Array(5) { DEFAULT_MESH_COLORS[it] } }

    fun applyTargetPalette(next: List<Color>, blend: Float = 1f) {
        val aligned = alignPaletteToPrevious(targetColors, next)
        for (i in 0..4) {
            targetColors[i] = if (blend >= 0.999f) aligned[i] else lerp(targetColors[i], aligned[i], blend)
        }
    }

    // Static cover palette (used immediately and whenever animated artwork isn't active).
    LaunchedEffect(url) {
        val resolvedUrl = artworkUrl(url, 128) ?: return@LaunchedEffect
        staticMeshCache[resolvedUrl]?.let {
            if (clip.value == null) applyTargetPalette(it)
            return@LaunchedEffect
        }
        val extracted = withContext(Dispatchers.IO) {
            runCatching {
                val request = ImageRequest.Builder(context)
                    .data(resolvedUrl)
                    .size(96, 96)
                    .build()
                val result = SingletonImageLoader.get(context).execute(request) as? SuccessResult
                val bmp = result?.image?.toImageBitmap() ?: return@runCatching null
                extractMeshColors(bmp)
            }.getOrNull()
        }
        if (extracted != null) {
            if (staticMeshCache.size > 64) staticMeshCache.clear()
            staticMeshCache[resolvedUrl] = extracted
            if (clip.value == null) applyTargetPalette(extracted)
        }
    }

    // Live animated-artwork color tracking (~1.5s cadence) with slot matching so clouds glide seamlessly.
    LaunchedEffect(url, hasClip) {
        if (!hasClip) {
            artworkUrl(url, 128)?.let { staticMeshCache[it] }?.let { applyTargetPalette(it) }
            return@LaunchedEffect
        }
        var firstSample = true
        while (isActive) {
            val frame = clip.value
            if (frame != null) {
                // Snapshot a tiny 16x16 grid on Main so we never race with ffmpeg's installPixels().
                val sample = runCatching { sampleGridArgb(frame, 16) }.getOrNull()
                if (sample != null) {
                    val sampled = withContext(Dispatchers.Default) {
                        runCatching { extractMeshColorsFromSamples(sample) }.getOrNull()
                    }
                    if (sampled != null) {
                        // First animated frame snaps target directly; subsequent frames gently glide (0.65 EMA).
                        applyTargetPalette(sampled, blend = if (firstSample) 1f else 0.65f)
                        firstSample = false
                    }
                }
            }
            delay(1_500L)
        }
    }

    // Continuous clock + exponential color damping inside one frame loop -> zero recompositions, zero velocity resets.
    val timeSec = remember { mutableFloatStateOf(0f) }
    LaunchedEffect(Unit) {
        var startNanos = 0L
        var lastNanos = 0L
        while (isActive) {
            withFrameNanos { frameNanos ->
                if (startNanos == 0L) {
                    startNanos = frameNanos
                    lastNanos = frameNanos
                }
                val dt = ((frameNanos - lastNanos) / 1_000_000_000.0).coerceIn(0.0, 0.05)
                lastNanos = frameNanos
                // Tau = 0.95s: ~95% converged in ~2.8s with completely continuous liquid motion.
                val factor = (1.0 - exp(-dt / 0.95)).toFloat()
                for (i in 0..4) {
                    currentColors[i] = lerp(currentColors[i], targetColors[i], factor)
                }
                timeSec.floatValue = ((frameNanos - startNanos) / 1_000_000_000.0).toFloat()
            }
        }
    }

    Canvas(modifier.fillMaxSize().clipToBounds()) {
        val w = size.width
        val h = size.height
        val maxDim = max(w, h)
        if (w <= 0f || h <= 0f) return@Canvas
        val t = timeSec.floatValue
        val c0 = currentColors[0]
        val c1 = currentColors[1]
        val c2 = currentColors[2]
        val c3 = currentColors[3]
        val cBase = currentColors[4]

        drawRect(color = cBase)

        fun drawOrb(color: Color, cxFrac: Float, cyFrac: Float, radiusFrac: Float, alpha: Float) {
            val center = Offset(w * cxFrac, h * cyFrac)
            val radius = (maxDim * radiusFrac).coerceAtLeast(1f)
            drawRect(
                brush = Brush.radialGradient(
                    0.0f to color.copy(alpha = alpha),
                    0.55f to color.copy(alpha = alpha * 0.35f),
                    1.0f to Color.Transparent,
                    center = center,
                    radius = radius,
                ),
            )
        }

        drawOrb(c0, 0.24f + 0.14f * sin(t * 0.23f), 0.30f + 0.12f * cos(t * 0.19f), 0.68f, 0.85f)
        drawOrb(c1, 0.72f + 0.12f * cos(t * 0.17f), 0.26f + 0.14f * sin(t * 0.21f), 0.62f, 0.58f)
        drawOrb(c2, 0.52f + 0.16f * sin(t * 0.15f + 2.0f), 0.78f + 0.10f * cos(t * 0.22f), 0.70f, 0.75f)
        drawOrb(c3, 0.84f + 0.10f * sin(t * 0.27f + 1.1f), 0.66f + 0.14f * cos(t * 0.18f), 0.58f, 0.62f)
        drawOrb(c0, 0.14f + 0.10f * cos(t * 0.20f + 3.0f), 0.80f + 0.10f * sin(t * 0.16f), 0.55f, 0.50f)

        // Subtle vignette scrim so white lyrics and glass controls always pop cleanly.
        drawRect(
            brush = Brush.radialGradient(
                0.0f to Color.Black.copy(alpha = 0.14f),
                0.85f to Color.Black.copy(alpha = 0.44f),
                center = Offset(w * 0.28f, h * 0.50f),
                radius = maxDim * 0.95f,
            ),
        )
    }
}

/** Extracts 4 distinct palette colors + 1 deepened base color from a static cover bitmap. */
private fun extractMeshColors(bmp: ImageBitmap): List<Color> {
    if (bmp.width <= 0 || bmp.height <= 0) return DEFAULT_MESH_COLORS
    val swatches = runCatching { paletteSwatches(bmp, maxColors = 16, clearFilters = true) }.getOrNull().orEmpty()
    if (swatches.isNotEmpty()) {
        val candidates = swatches.map { sw ->
            val r = ((sw.rgb ushr 16) and 0xFF) / 255f
            val g = ((sw.rgb ushr 8) and 0xFF) / 255f
            val b = (sw.rgb and 0xFF) / 255f
            val hi = max(r, max(g, b))
            val lo = min(r, min(g, b))
            // Use chroma (hi - lo), NOT relative HSV saturation, so near-black shadows never score as neon.
            val chroma = (hi - lo).toDouble()
            val score = sw.population.toDouble() * (0.55 + chroma * chroma * 2.4)
            tuneOrbColor(r, g, b) to score
        }.sortedByDescending { it.second }

        val picked = pickDistinctOrbs(candidates.map { it.first })
        if (picked.size == 4) return picked + deepBaseFrom(picked)
    }
    return extractMeshColorsFromSamples(sampleGridArgb(bmp, 16))
}

/** Reads [grid]x[grid] ARGB samples using only [grid] single-row readPixels calls (<0.15 ms). */
private fun sampleGridArgb(bmp: ImageBitmap, grid: Int): IntArray {
    val w = bmp.width
    val h = bmp.height
    if (w <= 0 || h <= 0) return IntArray(0)
    val row = IntArray(w)
    val out = IntArray(grid * grid)
    for (gy in 0 until grid) {
        val y = ((gy + 0.5) * h / grid).toInt().coerceIn(0, h - 1)
        bmp.readPixels(row, startX = 0, startY = y, width = w, height = 1)
        for (gx in 0 until grid) {
            val x = ((gx + 0.5) * w / grid).toInt().coerceIn(0, w - 1)
            out[gy * grid + gx] = row[x]
        }
    }
    return out
}

/** Clusters sampled ARGB pixels into 4 distinct vivid orb colors + 1 deepened base color. */
private fun extractMeshColorsFromSamples(samples: IntArray): List<Color> {
    if (samples.isEmpty()) return DEFAULT_MESH_COLORS
    // Quantize into 5-bit RGB buckets so vivid accents don't get muddied by averaging.
    val counts = HashMap<Int, Int>(64)
    val sumR = HashMap<Int, Float>(64)
    val sumG = HashMap<Int, Float>(64)
    val sumB = HashMap<Int, Float>(64)
    for (argb in samples) {
        val r8 = (argb ushr 16) and 0xFF
        val g8 = (argb ushr 8) and 0xFF
        val b8 = argb and 0xFF
        val key = ((r8 ushr 3) shl 10) or ((g8 ushr 3) shl 5) or (b8 ushr 3)
        counts[key] = (counts[key] ?: 0) + 1
        sumR[key] = (sumR[key] ?: 0f) + r8 / 255f
        sumG[key] = (sumG[key] ?: 0f) + g8 / 255f
        sumB[key] = (sumB[key] ?: 0f) + b8 / 255f
    }
    val ranked = counts.entries.map { (key, count) ->
        val r = sumR[key]!! / count
        val g = sumG[key]!! / count
        val b = sumB[key]!! / count
        val hi = max(r, max(g, b))
        val lo = min(r, min(g, b))
        // Chroma (hi - lo) keeps dark shadows from being mistaken for vivid colors.
        val chroma = (hi - lo).toDouble()
        val score = count.toDouble() * (0.55 + chroma * chroma * 2.4)
        tuneOrbColor(r, g, b) to score
    }.sortedByDescending { it.second }.map { it.first }

    val picked = pickDistinctOrbs(ranked)
    return if (picked.size == 4) picked + deepBaseFrom(picked) else DEFAULT_MESH_COLORS
}

private fun pickDistinctOrbs(ranked: List<Color>): List<Color> {
    if (ranked.isEmpty()) return emptyList()
    val picked = ArrayList<Color>(4)
    // First pass: prefer visually distinct colors so all 4 clouds contrast nicely.
    for (c in ranked) {
        if (picked.size >= 4) break
        if (picked.all { colorDistSq(it, c) > 0.045f }) picked.add(c)
    }
    // Second pass: relax distance threshold if the cover has a tight palette.
    for (c in ranked) {
        if (picked.size >= 4) break
        if (picked.all { colorDistSq(it, c) > 0.012f }) picked.add(c)
    }
    while (picked.size < 4) {
        picked.add(ranked[picked.size % ranked.size])
    }
    return picked
}

private val ORB_PERMUTATIONS = arrayOf(
    intArrayOf(0, 1, 2, 3), intArrayOf(0, 1, 3, 2), intArrayOf(0, 2, 1, 3), intArrayOf(0, 2, 3, 1),
    intArrayOf(0, 3, 1, 2), intArrayOf(0, 3, 2, 1), intArrayOf(1, 0, 2, 3), intArrayOf(1, 0, 3, 2),
    intArrayOf(1, 2, 0, 3), intArrayOf(1, 2, 3, 0), intArrayOf(1, 3, 0, 2), intArrayOf(1, 3, 2, 0),
    intArrayOf(2, 0, 1, 3), intArrayOf(2, 0, 3, 1), intArrayOf(2, 1, 0, 3), intArrayOf(2, 1, 3, 0),
    intArrayOf(2, 3, 0, 1), intArrayOf(2, 3, 1, 0), intArrayOf(3, 0, 1, 2), intArrayOf(3, 0, 2, 1),
    intArrayOf(3, 1, 0, 2), intArrayOf(3, 1, 2, 0), intArrayOf(3, 2, 0, 1), intArrayOf(3, 2, 1, 0),
)

/** Matches the 4 new orb colors to the closest existing orb slots so clouds never flash/cross-swap. */
private fun alignPaletteToPrevious(previous: Array<Color>, next: List<Color>): List<Color> {
    if (next.size < 5) return next
    var bestPerm = ORB_PERMUTATIONS[0]
    var bestCost = Float.MAX_VALUE
    for (perm in ORB_PERMUTATIONS) {
        val cost = colorDistSq(previous[0], next[perm[0]]) +
            colorDistSq(previous[1], next[perm[1]]) +
            colorDistSq(previous[2], next[perm[2]]) +
            colorDistSq(previous[3], next[perm[3]])
        if (cost < bestCost) {
            bestCost = cost
            bestPerm = perm
        }
    }
    return listOf(next[bestPerm[0]], next[bestPerm[1]], next[bestPerm[2]], next[bestPerm[3]], next[4])
}

private fun colorDistSq(a: Color, b: Color): Float {
    val dr = a.red - b.red
    val dg = a.green - b.green
    val db = a.blue - b.blue
    return dr * dr + dg * dg + db * db
}

private fun deepBaseFrom(orbs: List<Color>): Color {
    val avgR = orbs.map { it.red }.average().toFloat()
    val avgG = orbs.map { it.green }.average().toFloat()
    val avgB = orbs.map { it.blue }.average().toFloat()
    return Color(
        red = (avgR * 0.22f).coerceIn(0.03f, 0.12f),
        green = (avgG * 0.22f).coerceIn(0.03f, 0.12f),
        blue = (avgB * 0.22f).coerceIn(0.035f, 0.13f),
        alpha = 1f,
    )
}

/**
 * Preserves dark covers as genuinely dark (no neon inflation of near-black pixels) while capping
 * bright whites so white lyrics always stay crisp and readable.
 */
private fun tuneOrbColor(r: Float, g: Float, b: Float): Color {
    val hi = max(r, max(g, b))
    val lo = min(r, min(g, b))
    val chroma = hi - lo
    val lum = 0.2126f * r + 0.7152f * g + 0.0722f * b

    // Only apply a subtle saturation nudge to genuinely colored pixels; keep dark/neutral tones true.
    val satBoost = if (chroma > 0.08f && lum > 0.08f) 1.08f else 1.0f
    var nr = (lum + (r - lum) * satBoost).coerceIn(0f, 1f)
    var ng = (lum + (g - lum) * satBoost).coerceIn(0f, 1f)
    var nb = (lum + (b - lum) * satBoost).coerceIn(0f, 1f)

    // Never multiply dark pixels upward (which turns dark navy/charcoal into electric blue).
    // Only compress bright colors above 0.48 luminance and gently lift pure pitch-black via additive floor.
    if (lum > 0.48f) {
        val scale = 0.48f / lum
        nr *= scale
        ng *= scale
        nb *= scale
    } else if (lum < 0.05f) {
        val lift = 0.05f - lum
        nr += lift
        ng += lift
        nb += lift
    }
    return Color(nr.coerceIn(0.03f, 0.85f), ng.coerceIn(0.03f, 0.85f), nb.coerceIn(0.03f, 0.85f), 1f)
}

/** The moving cover of the playing song, decoded once for everything that shows it. */
@Composable
internal fun rememberCoverClip(app: AppState): State<ImageBitmap?> {
    val song = app.player.currentSong.collectAsState().value
    val playing by app.player.isPlaying.collectAsState()
    var url by remember(song?.videoId) { mutableStateOf<String?>(null) }
    val wanted = app.fullPlayer || app.drawer != null
    LaunchedEffect(song?.videoId, wanted) {
        if (wanted && song != null && url == null) url = DesktopAnimatedArtworkResolver.resolve(song.videoId, song.title, song.leadArtist, song.albumName)
    }
    return rememberClipFrameState(url.takeIf { wanted }, 600, 600, playing)
}
