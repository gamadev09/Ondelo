package com.music.ondelo.desktop.ui

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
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
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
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
import com.music.ondelo.desktop.rememberClipFrame
import com.music.ondelo.ui.components.contextClick
import com.music.ondelo.ui.graphics.toImageBitmap
import com.music.ondelo.ui.icons.BitChordIcons
import dev.chrisbanes.haze.HazeState
import dev.chrisbanes.haze.hazeSource
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.withContext
import java.util.concurrent.ConcurrentHashMap
import kotlin.math.PI
import kotlin.math.cos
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
    clip: ImageBitmap?,
    playerGlass: HazeState = remember { HazeState() },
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
        Box(Modifier.fillMaxSize()) {
            ArtworkBackdrop(song.thumbnailUrl, clip, Modifier.hazeSource(playerGlass))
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
        DragArea(Modifier.fillMaxWidth().height(buttonsTop)) {}
        // Clear of the window's own caption buttons on Windows.
        CompositionLocalProvider(LocalGlassSource provides playerGlass) {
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
    clip: ImageBitmap?,
    side: Dp,
    onMorePositioned: (IntRect) -> Unit,
    onMoreToggle: () -> Unit,
) {
    val shape = RoundedCornerShape(16.dp)
    Column(Modifier.width(maxOf(side, 320.dp)), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(18.dp)) {
        Box(Modifier.size(side).shadow(30.dp, shape, ambientColor = Color.Black, spotColor = Color.Black).clip(shape)) {
            Cover(song.thumbnailUrl, Modifier.fillMaxSize(), pixels = 1200, corner = 16.dp)
            // Fades in over the still cover once the first frame is there, rather than cutting to it.
            val shown by animateFloatAsState(if (clip != null) 1f else 0f, tween(500))
            if (clip != null) Image(clip, contentDescription = null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize().graphicsLayer { alpha = shown })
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
internal fun ArtworkBackdrop(url: String?, clip: ImageBitmap?, modifier: Modifier = Modifier) {
    val context = LocalPlatformContext.current
    val hasClip = clip != null
    val latestClip by rememberUpdatedState(clip)
    var targetColors by remember { mutableStateOf(DEFAULT_MESH_COLORS) }

    // Static cover palette (used immediately and whenever animated artwork isn't active).
    LaunchedEffect(url) {
        val resolvedUrl = artworkUrl(url, 128) ?: return@LaunchedEffect
        staticMeshCache[resolvedUrl]?.let {
            if (latestClip == null) targetColors = it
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
            if (latestClip == null) targetColors = extracted
        }
    }

    // Live animated-artwork color tracking (~1.2s cadence) so scene/color shifts always stay matched.
    LaunchedEffect(url, hasClip) {
        if (!hasClip) {
            artworkUrl(url, 128)?.let { staticMeshCache[it] }?.let { targetColors = it }
            return@LaunchedEffect
        }
        while (isActive) {
            val frame = latestClip
            if (frame != null) {
                val sampled = withContext(Dispatchers.Default) {
                    runCatching { extractMeshColors(frame) }.getOrNull()
                }
                if (sampled != null) targetColors = sampled
            }
            delay(1_200L)
        }
    }

    val spec = remember { tween<Color>(durationMillis = 1_100) }
    val c0 by animateColorAsState(targetColors[0], spec, label = "mesh0")
    val c1 by animateColorAsState(targetColors[1], spec, label = "mesh1")
    val c2 by animateColorAsState(targetColors[2], spec, label = "mesh2")
    val c3 by animateColorAsState(targetColors[3], spec, label = "mesh3")
    val cBase by animateColorAsState(targetColors[4], spec, label = "meshBase")

    val infinite = rememberInfiniteTransition(label = "appleMesh")
    val phase = infinite.animateFloat(
        initialValue = 0f,
        targetValue = (2.0 * PI).toFloat(),
        animationSpec = infiniteRepeatable(
            animation = tween(durationMillis = 28_000, easing = LinearEasing),
            repeatMode = RepeatMode.Restart,
        ),
        label = "meshPhase",
    )

    Canvas(modifier.fillMaxSize().clipToBounds()) {
        val w = size.width
        val h = size.height
        val maxDim = max(w, h)
        if (w <= 0f || h <= 0f) return@Canvas
        val t = phase.value

        drawRect(color = cBase)

        fun drawOrb(color: Color, cxFrac: Float, cyFrac: Float, radiusFrac: Float, alpha: Float) {
            val center = Offset(w * cxFrac, h * cyFrac)
            val radius = (maxDim * radiusFrac).coerceAtLeast(1f)
            drawRect(
                brush = Brush.radialGradient(
                    0.0f to color.copy(alpha = alpha),
                    0.55f to color.copy(alpha = alpha * 0.36f),
                    1.0f to Color.Transparent,
                    center = center,
                    radius = radius,
                ),
            )
        }

        drawOrb(c0, 0.24f + 0.14f * sin(t), 0.30f + 0.12f * cos(t * 0.85f), 0.72f, 0.85f)
        drawOrb(c1, 0.72f + 0.12f * cos(t * 0.75f), 0.26f + 0.14f * sin(t * 0.9f), 0.66f, 0.62f)
        drawOrb(c2, 0.52f + 0.15f * sin(t * 0.65f + 2.0f), 0.78f + 0.10f * cos(t * 0.95f), 0.74f, 0.78f)
        drawOrb(c3, 0.84f + 0.10f * sin(t * 1.15f + 1.1f), 0.66f + 0.13f * cos(t * 0.8f), 0.62f, 0.64f)
        drawOrb(c0, 0.14f + 0.10f * cos(t * 0.9f + 3.0f), 0.80f + 0.10f * sin(t * 0.7f), 0.58f, 0.50f)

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

/** Samples a 12×12 grid from [bmp] (<0.2 ms) into 4 vivid quadrant colors + 1 deepened base color. */
private fun extractMeshColors(bmp: ImageBitmap): List<Color> {
    val w = bmp.width
    val h = bmp.height
    if (w <= 0 || h <= 0) return DEFAULT_MESH_COLORS
    val grid = 12
    val pixel = IntArray(1)
    val qR = DoubleArray(4)
    val qG = DoubleArray(4)
    val qB = DoubleArray(4)
    val qW = DoubleArray(4)

    for (gy in 0 until grid) {
        val y = ((gy + 0.5) * h / grid).toInt().coerceIn(0, h - 1)
        val rowHalf = if (gy < grid / 2) 0 else 2
        for (gx in 0 until grid) {
            val x = ((gx + 0.5) * w / grid).toInt().coerceIn(0, w - 1)
            bmp.readPixels(pixel, startX = x, startY = y, width = 1, height = 1)
            val argb = pixel[0]
            val r = ((argb ushr 16) and 0xFF) / 255.0
            val g = ((argb ushr 8) and 0xFF) / 255.0
            val b = (argb and 0xFF) / 255.0
            val hi = max(r, max(g, b))
            val lo = min(r, min(g, b))
            val sat = if (hi > 0.001) (hi - lo) / hi else 0.0
            // Favor vivid colors over neutral dark/white margins.
            val weight = 0.25 + sat * sat * 2.5
            val q = rowHalf + if (gx < grid / 2) 0 else 1
            qR[q] += r * weight
            qG[q] += g * weight
            qB[q] += b * weight
            qW[q] += weight
        }
    }

    val orbs = List(4) { q ->
        val wt = qW[q].coerceAtLeast(1e-6)
        tuneOrbColor((qR[q] / wt).toFloat(), (qG[q] / wt).toFloat(), (qB[q] / wt).toFloat())
    }
    val avgR = orbs.map { it.red }.average().toFloat()
    val avgG = orbs.map { it.green }.average().toFloat()
    val avgB = orbs.map { it.blue }.average().toFloat()
    val base = Color(
        red = (avgR * 0.26f).coerceIn(0.05f, 0.16f),
        green = (avgG * 0.26f).coerceIn(0.05f, 0.16f),
        blue = (avgB * 0.26f).coerceIn(0.06f, 0.18f),
        alpha = 1f,
    )
    return orbs + base
}

/** Gently boosts saturation and clamps luminance so orbs stay rich without washing out white lyrics. */
private fun tuneOrbColor(r: Float, g: Float, b: Float): Color {
    val lum = 0.2126f * r + 0.7152f * g + 0.0722f * b
    val satBoost = 1.22f
    var nr = lum + (r - lum) * satBoost
    var ng = lum + (g - lum) * satBoost
    var nb = lum + (b - lum) * satBoost
    val targetLum = lum.coerceIn(0.18f, 0.56f)
    val scale = if (lum > 0.001f) targetLum / lum else 1f
    nr = (nr * scale).coerceIn(0.04f, 0.90f)
    ng = (ng * scale).coerceIn(0.04f, 0.90f)
    nb = (nb * scale).coerceIn(0.04f, 0.90f)
    return Color(nr, ng, nb, 1f)
}

/** The moving cover of the playing song, decoded once for everything that shows it. */
@Composable
internal fun rememberCoverClip(app: AppState): ImageBitmap? {
    val song = app.player.currentSong.collectAsState().value
    val playing by app.player.isPlaying.collectAsState()
    var url by remember(song?.videoId) { mutableStateOf<String?>(null) }
    val wanted = app.fullPlayer || app.drawer != null
    LaunchedEffect(song?.videoId, wanted) {
        if (wanted && song != null && url == null) url = DesktopAnimatedArtworkResolver.resolve(song.videoId, song.title, song.leadArtist, song.albumName)
    }
    return rememberClipFrame(url.takeIf { wanted }, 600, 600, playing)
}
