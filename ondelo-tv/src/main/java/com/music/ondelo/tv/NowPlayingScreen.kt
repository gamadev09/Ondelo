package com.music.ondelo.tv

import android.graphics.Bitmap
import android.os.Build
import android.view.TextureView
import android.view.ViewGroup
import androidx.compose.foundation.Image
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.blur
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.draw.scale
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.Shadow
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.media3.common.MediaItem
import androidx.media3.common.Player
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.ui.AspectRatioFrameLayout
import androidx.media3.ui.PlayerView
import coil3.compose.AsyncImage
import coil3.request.ImageRequest
import coil3.request.allowHardware
import coil3.request.crossfade
import coil3.request.transformations
import coil3.size.Size
import coil3.transform.Transformation
import com.music.ondelo.data.lyrics.LyricAlignment
import com.music.ondelo.data.lyrics.LyricLine
import com.music.ondelo.data.lyrics.LyricsRepository
import com.music.ondelo.ui.player.DesktopLyricsContent
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import kotlin.math.abs

private val FALLOFF_ALPHA = floatArrayOf(1.0f, 0.56f, 0.36f, 0.24f, 0.16f)
private val SUNG_ALPHA = floatArrayOf(1.0f, 0.32f, 0.22f, 0.16f)
private val SUNG_BLUR_DP = floatArrayOf(0f, 1.5f, 3.0f, 4.5f)

/**
 * Full-screen TV Now Playing stage matching Ondelo Tizen & webOS:
 * - Left: Square high-res cover (plus hardware-decoded animated cover in Full mode) + title/artist.
 * - Right: Smooth word-synced lyrics with scale, distance falloff, progressive blur (Full, API 31+),
 *   word glow, breathing instrumental dots, backing vocals, duet alignment, and mirrored sub-lines.
 */
@Composable
fun NowPlayingScreen(
    state: ReceiverUiState,
    controller: ReceiverController,
) {
    val song = state.song ?: return
    val full = state.fullGraphics
    val hiResArt = remember(song.artworkUrl) { hiResUrl(song.artworkUrl, 1200) }
    val backdropArt = remember(song.artworkUrl) { hiResUrl(song.artworkUrl, 320) }

    var lyrics by remember(song.videoId) { mutableStateOf<List<LyricLine>>(emptyList()) }
    var lyricsLoading by remember(song.videoId) { mutableStateOf(true) }
    var canvasUrl by remember(song.videoId) { mutableStateOf<String?>(null) }

    LaunchedEffect(song.videoId, song.title, song.artist) {
        lyrics = emptyList()
        lyricsLoading = true
        val res = withContext(Dispatchers.IO) {
            runCatching {
                LyricsRepository.lyrics(
                    videoId = song.videoId,
                    title = song.title,
                    artist = song.artist,
                    durationMs = song.durationMs.takeIf { it > 0L } ?: state.durationMs,
                    album = song.album,
                    prioritizeSyllableSync = true,
                    onPreliminaryResult = { prelim -> lyrics = prelim.lines },
                )
            }.getOrNull()
        }
        if (res != null) lyrics = res.lines
        lyricsLoading = false
    }

    var dynamicBackdrop by remember(song.videoId) { mutableStateOf<ImageBitmap?>(null) }

    LaunchedEffect(song.videoId, full) {
        canvasUrl = null
        dynamicBackdrop = null
        if (!full) return@LaunchedEffect
        val host = controller.activeHost ?: return@LaunchedEffect
        val pair = withContext(Dispatchers.IO) { controller.bridge.fetchCanvasUrl(host, song) }
        canvasUrl = pair?.first
    }

    var playheadMs by remember(song.videoId) { mutableLongStateOf(state.playheadNowMs()) }
    LaunchedEffect(song.videoId, state.isPlaying, state.positionMs, state.positionUpdatedAtMs) {
        playheadMs = state.playheadNowMs()
        if (!state.isPlaying) return@LaunchedEffect
        while (true) {
            delay(33L)
            playheadMs = state.playheadNowMs()
        }
    }

    Box(modifier = Modifier.fillMaxSize().background(Color.Black)) {
        if (full) {
            DesktopArtworkBackdrop(
                url = backdropArt,
                dynamicFrame = if (state.dynamicBlur) dynamicBackdrop else null,
            )
        }

        Row(
            modifier = Modifier
                .fillMaxSize()
                .padding(horizontal = 56.dp, vertical = 40.dp),
            horizontalArrangement = Arrangement.spacedBy(48.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            // Left deck: Cover + Title/Artist
            Column(
                modifier = Modifier.weight(0.38f),
                verticalArrangement = Arrangement.Center,
            ) {
                val coverShape = RoundedCornerShape(if (full) 16.dp else 20.dp)
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .aspectRatio(1f)
                        .let { if (full) it.shadow(30.dp, coverShape, ambientColor = Color.Black, spotColor = Color.Black) else it }
                        .clip(coverShape)
                        .background(Color.White.copy(alpha = 0.06f)),
                ) {
                    if (hiResArt != null) {
                        AsyncImage(
                            model = hiResArt,
                            contentDescription = song.title,
                            contentScale = ContentScale.Crop,
                            modifier = Modifier.fillMaxSize(),
                        )
                    }
                    if (full && canvasUrl != null) {
                        AnimatedCoverVideo(
                            url = canvasUrl!!,
                            playing = state.isPlaying,
                            sampleDynamicBlur = state.dynamicBlur,
                            onDynamicFrame = { dynamicBackdrop = it },
                        )
                    }
                }
                Spacer(Modifier.height(22.dp))
                Text(
                    text = song.title,
                    color = Color.White,
                    fontSize = 28.sp,
                    fontWeight = FontWeight.Bold,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
                Spacer(Modifier.height(6.dp))
                val loadingLabel = stringResource(R.string.tv_loading)
                Text(
                    text = buildString {
                        append(song.artist)
                        if (state.isLoading) append(" · $loadingLabel")
                    },
                    color = Color.White.copy(alpha = 0.68f),
                    fontSize = 20.sp,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }

            // Right pane: bottom-padded by the title/artist height (~84.dp) so its vertical midpoint
            // aligns directly with the center of the album art in both Full and Light modes.
            Box(
                modifier = Modifier
                    .weight(0.62f)
                    .fillMaxHeight()
                    .padding(bottom = 84.dp),
                contentAlignment = Alignment.CenterStart,
            ) {
                val subLines = if (state.subLyricsVideoId == song.videoId) state.subLyrics else emptyList()
                if (full) {
                    val density = LocalDensity.current
                    CompositionLocalProvider(
                        LocalDensity provides Density(density.density, density.fontScale * state.lyricsFontScale),
                    ) {
                        DesktopLyricsContent(
                            lines = lyrics,
                            subLines = subLines.takeIf { it.isNotEmpty() },
                            trackKey = song.videoId,
                            positionMs = playheadMs,
                            isPlaying = state.isPlaying,
                            looking = lyricsLoading,
                            onSeekToLine = {},
                            centerFocus = true,
                            modifier = Modifier.fillMaxSize(),
                        )
                    }
                } else {
                    LyricsPane(
                        lines = lyrics,
                        subLines = subLines,
                        playheadMs = playheadMs,
                        fontScale = state.lyricsFontScale,
                        full = false,
                        loading = lyricsLoading,
                    )
                }
            }
        }
    }
}

/**
 * Mirrors Ondelo Desktop's FullPlayer ArtworkBackdrop:
 * #1A1A1C base, 1.35x scaled blurred album art (75.dp GPU blur on Android 12+,
 * or a silky 3-pass Gaussian-equivalent CPU blur on a 72x72 bitmap on Android 8-11),
 * and a 40% black scrim.
 */
@Composable
private fun DesktopArtworkBackdrop(
    url: String?,
    dynamicFrame: ImageBitmap? = null,
    modifier: Modifier = Modifier,
) {
    val context = LocalContext.current
    val supportsGpuBlur = Build.VERSION.SDK_INT >= Build.VERSION_CODES.S
    Box(modifier.fillMaxSize().clipToBounds().background(Color(0xFF1A1A1C))) {
        if (!url.isNullOrBlank()) {
            val request = remember(url, supportsGpuBlur) {
                ImageRequest.Builder(context)
                    .data(url)
                    .size(if (supportsGpuBlur) 300 else 72, if (supportsGpuBlur) 300 else 72)
                    .apply {
                        if (!supportsGpuBlur) {
                            allowHardware(false)
                            transformations(SoftBlurTransformation(radius = 8, passes = 3))
                        }
                    }
                    .crossfade(600)
                    .build()
            }
            val spread = if (supportsGpuBlur) {
                Modifier.fillMaxSize().scale(1.35f).blur(75.dp)
            } else {
                Modifier.fillMaxSize().scale(1.35f)
            }
            AsyncImage(
                model = request,
                contentDescription = null,
                contentScale = ContentScale.Crop,
                modifier = spread,
            )
        }
        if (dynamicFrame != null) {
            Image(
                bitmap = dynamicFrame,
                contentDescription = null,
                contentScale = ContentScale.Crop,
                modifier = Modifier.fillMaxSize().scale(1.35f),
            )
        }
        Box(Modifier.fillMaxSize().background(Color.Black.copy(alpha = 0.4f)))
    }
}

/** Fast separable 3-pass box blur (Gaussian equivalent) for Android 8-11 TVs without RenderEffect. */
private class SoftBlurTransformation(
    private val radius: Int = 8,
    private val passes: Int = 3,
) : Transformation() {
    override val cacheKey: String = "ondelo_soft_blur_${radius}_${passes}"

    override suspend fun transform(input: Bitmap, size: Size): Bitmap = softBlurBitmap(input, radius, passes)
}

private fun softBlurBitmap(input: Bitmap, radius: Int = 8, passes: Int = 3): Bitmap {
    val w = input.width
    val h = input.height
    if (w <= 2 || h <= 2) return input
    val src = if (input.config == Bitmap.Config.ARGB_8888) input else input.copy(Bitmap.Config.ARGB_8888, false)
    val pix = IntArray(w * h)
    val tmp = IntArray(w * h)
    src.getPixels(pix, 0, w, 0, 0, w, h)
    val r = radius.coerceIn(1, minOf(w, h) / 2)
    val div = r * 2 + 1

    repeat(passes) {
        // Horizontal pass
        for (y in 0 until h) {
            val row = y * w
            var sr = 0; var sg = 0; var sb = 0
            for (i in -r..r) {
                val c = pix[row + i.coerceIn(0, w - 1)]
                sr += (c ushr 16) and 0xFF; sg += (c ushr 8) and 0xFF; sb += c and 0xFF
            }
            for (x in 0 until w) {
                tmp[row + x] = (0xFF shl 24) or ((sr / div) shl 16) or ((sg / div) shl 8) or (sb / div)
                val outC = pix[row + (x - r).coerceIn(0, w - 1)]
                val inC = pix[row + (x + r + 1).coerceIn(0, w - 1)]
                sr += ((inC ushr 16) and 0xFF) - ((outC ushr 16) and 0xFF)
                sg += ((inC ushr 8) and 0xFF) - ((outC ushr 8) and 0xFF)
                sb += (inC and 0xFF) - (outC and 0xFF)
            }
        }
        // Vertical pass
        for (x in 0 until w) {
            var sr = 0; var sg = 0; var sb = 0
            for (i in -r..r) {
                val c = tmp[i.coerceIn(0, h - 1) * w + x]
                sr += (c ushr 16) and 0xFF; sg += (c ushr 8) and 0xFF; sb += c and 0xFF
            }
            for (y in 0 until h) {
                pix[y * w + x] = (0xFF shl 24) or ((sr / div) shl 16) or ((sg / div) shl 8) or (sb / div)
                val outC = tmp[(y - r).coerceIn(0, h - 1) * w + x]
                val inC = tmp[(y + r + 1).coerceIn(0, h - 1) * w + x]
                sr += ((inC ushr 16) and 0xFF) - ((outC ushr 16) and 0xFF)
                sg += ((inC ushr 8) and 0xFF) - ((outC ushr 8) and 0xFF)
                sb += (inC and 0xFF) - (outC and 0xFF)
            }
        }
    }
    val out = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
    out.setPixels(pix, 0, w, 0, 0, w, h)
    return out
}

@Composable
private fun LyricsPane(
    lines: List<LyricLine>,
    subLines: List<LyricLine>,
    playheadMs: Long,
    fontScale: Float,
    full: Boolean,
    loading: Boolean,
) {
    if (loading && lines.isEmpty()) {
        Text(stringResource(R.string.tv_looking_lyrics), color = Color.White.copy(alpha = 0.45f), fontSize = 24.sp)
        return
    }
    if (lines.isEmpty()) {
        Text(stringResource(R.string.tv_no_lyrics), color = Color.White.copy(alpha = 0.45f), fontSize = 24.sp)
        return
    }

    val synced = remember(lines) { lines.any { it.timeMs > 0L } }
    val activeIndex = remember(lines, playheadMs, synced) {
        if (!synced) -1 else lines.indexOfLast { it.timeMs <= playheadMs + 80L }
    }
    val listState = rememberLazyListState()
    var viewportHeightPx by remember { mutableIntStateOf(0) }
    val density = LocalDensity.current

    // In Compose LazyColumn, scrollOffset is relative to beforeContentPadding (padV),
    // so scrollOffset = 0 places the active line right at padV (~middle of the album art).
    LaunchedEffect(activeIndex, fontScale, viewportHeightPx) {
        if (activeIndex >= 0 && viewportHeightPx > 0) {
            runCatching { listState.animateScrollToItem(index = activeIndex, scrollOffset = 0) }
        }
    }

    val baseSize = (30f * fontScale).sp
    val baseLineHeight = (39f * fontScale).sp
    val rowGap = (20f * fontScale).dp
    val padV = with(density) { (viewportHeightPx * 0.46f).toDp() }.coerceAtLeast(140.dp)
    val canBlur = full && Build.VERSION.SDK_INT >= Build.VERSION_CODES.S

    LazyColumn(
        state = listState,
        contentPadding = PaddingValues(top = padV, bottom = padV),
        verticalArrangement = Arrangement.spacedBy(rowGap),
        modifier = Modifier
            .fillMaxSize()
            .onSizeChanged { viewportHeightPx = it.height },
    ) {
        itemsIndexed(lines, key = { idx, line -> "$idx:${line.timeMs}" }) { index, line ->
            val isCurrent = synced && index == activeIndex
            val isPast = synced && activeIndex >= 0 && index < activeIndex
            val endAligned = line.alignment == LyricAlignment.End
            val textAlign = if (endAligned) TextAlign.End else TextAlign.Start
            val colAlign = if (endAligned) Alignment.End else Alignment.Start

            val targetAlpha = when {
                !synced -> 0.85f
                isCurrent -> 1.0f
                isPast -> SUNG_ALPHA[(activeIndex - index).coerceAtMost(SUNG_ALPHA.lastIndex)]
                else -> FALLOFF_ALPHA[abs(index - activeIndex.coerceAtLeast(0)).coerceAtMost(FALLOFF_ALPHA.lastIndex)]
            }
            val animAlpha by animateFloatAsState(
                targetValue = targetAlpha,
                animationSpec = tween(durationMillis = if (full) 340 else 200, easing = FastOutSlowInEasing),
                label = "lyricAlpha",
            )
            val targetScale = if (full && synced && !isCurrent) 0.94f else 1.0f
            val animScale by animateFloatAsState(
                targetValue = targetScale,
                animationSpec = tween(durationMillis = 360, easing = FastOutSlowInEasing),
                label = "lyricScale",
            )
            val blurDp = if (canBlur && isPast) {
                SUNG_BLUR_DP[(activeIndex - index).coerceAtMost(SUNG_BLUR_DP.lastIndex)].dp
            } else {
                0.dp
            }

            val rowModifier = Modifier
                .fillMaxWidth()
                .graphicsLayer {
                    alpha = animAlpha
                    scaleX = animScale
                    scaleY = animScale
                    transformOrigin = TransformOrigin(if (endAligned) 1f else 0f, 0.5f)
                }
                .let { if (blurDp > 0.dp) it.blur(blurDp) else it }

            if (line.isGap && synced) {
                val nextMs = lines.getOrNull(index + 1)?.timeMs ?: (line.timeMs + 3_000L)
                val progress = if (isCurrent) {
                    ((playheadMs - line.timeMs).toFloat() / (nextMs - line.timeMs).coerceAtLeast(1L)).coerceIn(0f, 1f)
                } else if (isPast) 1f else 0f
                BreathingDots(
                    progress = progress,
                    alignEnd = endAligned,
                    modifier = rowModifier.padding(vertical = 8.dp),
                )
            } else {
                val subLine = remember(subLines, index, line.timeMs) {
                    if (subLines.isEmpty()) null
                    else {
                        val direct = subLines.getOrNull(index)
                        val match = if (direct != null && abs(direct.timeMs - line.timeMs) <= 1500L) {
                            direct
                        } else {
                            subLines.minByOrNull { abs(it.timeMs - line.timeMs) }
                                ?.takeIf { abs(it.timeMs - line.timeMs) <= 1500L }
                        }
                        match?.takeIf { it.text.isNotBlank() }
                    }
                }
                val activeGlow = if (full) {
                    Shadow(color = Color.White.copy(alpha = 0.42f), offset = Offset.Zero, blurRadius = 14f)
                } else {
                    null
                }

                Column(
                    horizontalAlignment = colAlign,
                    modifier = rowModifier,
                ) {
                    if (isCurrent && line.isWordSynced) {
                        val annotated = buildAnnotatedString {
                            line.words.forEachIndexed { wIdx, word ->
                                if (wIdx > 0) append(" ")
                                val singing = playheadMs >= word.startMs && playheadMs <= word.endMs
                                val sung = playheadMs >= word.startMs
                                withStyle(
                                    SpanStyle(
                                        color = if (sung) Color.White else Color.White.copy(alpha = 0.34f),
                                        shadow = if (singing) activeGlow else null,
                                    ),
                                ) {
                                    append(word.text)
                                }
                            }
                        }
                        Text(
                            text = annotated,
                            fontSize = baseSize,
                            lineHeight = baseLineHeight,
                            fontWeight = FontWeight.Bold,
                            textAlign = textAlign,
                            modifier = Modifier.fillMaxWidth(),
                        )
                    } else {
                        Text(
                            text = line.text,
                            color = Color.White,
                            fontSize = baseSize,
                            lineHeight = baseLineHeight,
                            fontWeight = if (isCurrent) FontWeight.Bold else FontWeight.SemiBold,
                            textAlign = textAlign,
                            modifier = Modifier.fillMaxWidth(),
                        )
                    }

                    // Mirrored Romanization / Translation (split cleanly on \n rows)
                    if (subLine != null) {
                        Spacer(Modifier.height((6f * fontScale).dp))
                        val subSize = (19f * fontScale).sp
                        val subLineHeight = (25f * fontScale).sp
                        if (isCurrent && subLine.isWordSynced) {
                            val textRows = remember(subLine.text) {
                                subLine.text.split('\n').map { it.trim() }.filter { it.isNotEmpty() }
                            }
                            val rowCounts = remember(textRows) {
                                textRows.map { r -> r.split(Regex("\\s+")).count { it.isNotEmpty() } }
                            }
                            val subAnnotated = buildAnnotatedString {
                                if (rowCounts.size > 1 && rowCounts.sum() == subLine.words.size) {
                                    var offset = 0
                                    rowCounts.forEachIndexed { rIdx, count ->
                                        if (rIdx > 0) append("\n")
                                        for (j in 0 until count) {
                                            if (j > 0) append(" ")
                                            val word = subLine.words[offset + j]
                                            val sung = playheadMs >= word.startMs
                                            withStyle(
                                                SpanStyle(
                                                    color = if (sung) Color.White.copy(alpha = 0.84f) else Color.White.copy(alpha = 0.30f),
                                                ),
                                            ) {
                                                append(word.text)
                                            }
                                        }
                                        offset += count
                                    }
                                } else {
                                    subLine.words.forEachIndexed { wIdx, word ->
                                        if (wIdx > 0) append(" ")
                                        val sung = playheadMs >= word.startMs
                                        withStyle(
                                            SpanStyle(
                                                color = if (sung) Color.White.copy(alpha = 0.84f) else Color.White.copy(alpha = 0.30f),
                                            ),
                                        ) {
                                            append(word.text)
                                        }
                                    }
                                }
                            }
                            Text(
                                text = subAnnotated,
                                fontSize = subSize,
                                lineHeight = subLineHeight,
                                fontWeight = FontWeight.Medium,
                                textAlign = textAlign,
                                modifier = Modifier.fillMaxWidth(),
                            )
                        } else {
                            Text(
                                text = subLine.text,
                                color = Color.White.copy(alpha = 0.72f),
                                fontSize = subSize,
                                lineHeight = subLineHeight,
                                fontWeight = FontWeight.Medium,
                                textAlign = textAlign,
                                modifier = Modifier.fillMaxWidth(),
                            )
                        }
                    }

                    // Backing vocals under the lead line
                    val bg = line.background
                    if (bg != null && bg.text.isNotBlank()) {
                        Spacer(Modifier.height((5f * fontScale).dp))
                        val bgSize = (20f * fontScale).sp
                        val bgLineHeight = (26f * fontScale).sp
                        if (isCurrent && bg.isWordSynced) {
                            val bgAnnotated = buildAnnotatedString {
                                bg.words.forEachIndexed { wIdx, word ->
                                    val clean = word.text.replace("(", "").replace(")", "").trim()
                                    if (clean.isEmpty()) return@forEachIndexed
                                    if (wIdx > 0) append(" ")
                                    val sung = playheadMs >= word.startMs
                                    withStyle(
                                        SpanStyle(
                                            color = if (sung) Color.White.copy(alpha = 0.82f) else Color.White.copy(alpha = 0.30f),
                                        ),
                                    ) {
                                        append(clean)
                                    }
                                }
                            }
                            Text(
                                text = bgAnnotated,
                                fontSize = bgSize,
                                lineHeight = bgLineHeight,
                                fontWeight = FontWeight.Medium,
                                textAlign = textAlign,
                                modifier = Modifier.fillMaxWidth(),
                            )
                        } else {
                            Text(
                                text = bg.text.replace("(", "").replace(")", "").trim(),
                                color = Color.White.copy(alpha = 0.62f),
                                fontSize = bgSize,
                                lineHeight = bgLineHeight,
                                fontWeight = FontWeight.Medium,
                                textAlign = textAlign,
                                modifier = Modifier.fillMaxWidth(),
                            )
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun BreathingDots(
    progress: Float,
    alignEnd: Boolean,
    modifier: Modifier = Modifier,
) {
    Row(
        horizontalArrangement = Arrangement.spacedBy(10.dp, if (alignEnd) Alignment.End else Alignment.Start),
        verticalAlignment = Alignment.CenterVertically,
        modifier = modifier,
    ) {
        for (i in 0 until 3) {
            val dotAlpha = ((progress * 3f) - i).coerceIn(0.22f, 1f)
            Box(
                modifier = Modifier
                    .size(11.dp)
                    .clip(CircleShape)
                    .background(Color.White.copy(alpha = dotAlpha)),
            )
        }
    }
}

@Composable
private fun AnimatedCoverVideo(
    url: String,
    playing: Boolean,
    sampleDynamicBlur: Boolean,
    onDynamicFrame: (ImageBitmap?) -> Unit,
) {
    val context = LocalContext.current
    var textureViewRef by remember(url) { mutableStateOf<TextureView?>(null) }
    val exo = remember(url) {
        ExoPlayer.Builder(context).build().apply {
            repeatMode = Player.REPEAT_MODE_ONE
            volume = 0f
            setMediaItem(MediaItem.fromUri(url))
            prepare()
            playWhenReady = playing
        }
    }
    LaunchedEffect(exo, playing) {
        exo.playWhenReady = playing
    }
    LaunchedEffect(textureViewRef, sampleDynamicBlur, playing) {
        if (!sampleDynamicBlur) {
            onDynamicFrame(null)
            return@LaunchedEffect
        }
        val tv = textureViewRef ?: return@LaunchedEffect
        while (true) {
            if (playing && tv.isAvailable) {
                val frame = tv.getBitmap(48, 48)
                if (frame != null) {
                    val blurred = withContext(Dispatchers.Default) {
                        softBlurBitmap(frame, radius = 6, passes = 3).asImageBitmap()
                    }
                    frame.recycle()
                    onDynamicFrame(blurred)
                }
            }
            delay(160L)
        }
    }
    DisposableEffect(exo) {
        onDispose {
            onDynamicFrame(null)
            exo.release()
        }
    }
    AndroidView(
        factory = { ctx ->
            TextureView(ctx).apply {
                layoutParams = ViewGroup.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.MATCH_PARENT,
                )
                exo.setVideoTextureView(this)
                textureViewRef = this
            }
        },
        modifier = Modifier.fillMaxSize(),
    )
}

private fun hiResUrl(url: String?, size: Int): String? {
    if (url.isNullOrBlank()) return url
    return url
        .replace(Regex("=w\\d+-h\\d+"), "=w$size-h$size")
        .replace(Regex("=s\\d+"), "=s$size")
}
