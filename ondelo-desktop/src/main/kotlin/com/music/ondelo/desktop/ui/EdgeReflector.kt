package com.music.ondelo.desktop.ui

import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.dp
import coil3.PlatformContext
import coil3.SingletonImageLoader
import coil3.compose.LocalPlatformContext
import coil3.request.ImageRequest
import coil3.request.SuccessResult
import com.music.ondelo.ui.graphics.toImageBitmap
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicLong
import kotlin.math.max
import kotlin.math.min

/**
 * Lightweight, zero-blur edge reflector for the desktop sidebar.
 *
 * Content cards/covers near the sidebar's right edge report their vertical screen bounds as they
 * scroll; their dominant color is extracted once from a tiny 32×32 thumbnail and cached. The
 * sidebar reads [revision] solely inside its Canvas draw lambda -> zero recompositions, ~0.15% GPU.
 */
internal class SidebarEdgeReflector {
    internal class Entry(
        @Volatile var topY: Float,
        @Volatile var bottomY: Float,
        @Volatile var proximity: Float,
        @Volatile var url: String,
    )

    private val entries = ConcurrentHashMap<Long, Entry>()
    private val colorCache = ConcurrentHashMap<String, Color>()
    private val inflight = ConcurrentHashMap.newKeySet<String>()
    private val nextId = AtomicLong(1L)
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    /** Right X coordinate of the sidebar in root pixels; covers inside the sidebar are ignored. */
    @Volatile
    var sidebarRightPx: Float = 238f

    /** Top Y coordinate of the sidebar in root pixels. */
    @Volatile
    var sidebarTopPx: Float = 10f

    var revision by mutableIntStateOf(0)
        private set

    fun allocId(): Long = nextId.getAndIncrement()

    fun update(
        id: Long,
        leftX: Float,
        rightX: Float,
        topY: Float,
        bottomY: Float,
        maxDistPx: Float,
        url: String,
        context: PlatformContext,
    ) {
        val rightEdge = sidebarRightPx
        // Ignore covers inside the sidebar itself; include all content elements near or crossing the right edge.
        val insideSidebar = rightX <= rightEdge + 4f
        val nearEdge = !insideSidebar && leftX <= rightEdge + maxDistPx && (bottomY - topY) >= 20f
        if (!nearEdge) {
            if (entries.remove(id) != null) revision++
            return
        }
        val dx = (leftX - rightEdge).coerceAtLeast(0f)
        val proximity = (1f - (dx / maxDistPx).coerceIn(0f, 1f)).let { it * it }.coerceIn(0.15f, 1f)
        val existing = entries[id]
        if (existing != null) {
            val moved = kotlin.math.abs(existing.topY - topY) > 1f ||
                kotlin.math.abs(existing.bottomY - bottomY) > 1f ||
                kotlin.math.abs(existing.proximity - proximity) > 0.02f ||
                existing.url != url
            existing.topY = topY
            existing.bottomY = bottomY
            existing.proximity = proximity
            existing.url = url
            if (moved) revision++
        } else {
            entries[id] = Entry(topY, bottomY, proximity, url)
            revision++
        }
        ensureColor(url, context)
    }

    fun remove(id: Long) {
        if (entries.remove(id) != null) revision++
    }

    internal data class VisibleGlow(val topY: Float, val bottomY: Float, val proximity: Float, val color: Color)

    fun snapshotVisible(sidebarHeightPx: Float): List<VisibleGlow> {
        if (entries.isEmpty()) return emptyList()
        val baseTop = sidebarTopPx
        val out = ArrayList<VisibleGlow>(entries.size)
        for (e in entries.values) {
            val color = colorCache[e.url] ?: continue
            val relTop = e.topY - baseTop
            val relBottom = e.bottomY - baseTop
            if (relBottom < -40f || relTop > sidebarHeightPx + 40f) continue
            out.add(VisibleGlow(relTop, relBottom, e.proximity, color))
        }
        return out
    }

    private fun ensureColor(url: String, context: PlatformContext) {
        if (colorCache.containsKey(url) || !inflight.add(url)) return
        scope.launch {
            try {
                val request = ImageRequest.Builder(context)
                    .data(url)
                    .size(32, 32)
                    .build()
                val result = SingletonImageLoader.get(context).execute(request) as? SuccessResult
                val bmp = result?.image?.toImageBitmap() ?: return@launch
                val extracted = extractEdgeColor(bmp)
                if (colorCache.size > 256) colorCache.clear()
                colorCache[url] = extracted
                revision++
            } catch (_: Throwable) {
                // Ignore failed thumbnail fetches; border gracefully stays neutral.
            } finally {
                inflight.remove(url)
            }
        }
    }
}

internal val LocalEdgeReflector = staticCompositionLocalOf<SidebarEdgeReflector?> { null }

/** Registers a content artwork's position with [LocalEdgeReflector] if it sits near the sidebar. */
@Composable
internal fun Modifier.reflectToSidebarEdge(resolvedUrl: String?): Modifier {
    val reflector = LocalEdgeReflector.current ?: return this
    if (resolvedUrl.isNullOrBlank()) return this
    val context = LocalPlatformContext.current
    val maxDistPx = with(LocalDensity.current) { 280.dp.toPx() }
    val id = remember { reflector.allocId() }
    DisposableEffect(reflector, id) {
        onDispose { reflector.remove(id) }
    }
    return this.onGloballyPositioned { coords ->
        if (!coords.isAttached) return@onGloballyPositioned
        val b = coords.boundsInRoot()
        reflector.update(id, b.left, b.right, b.top, b.bottom, maxDistPx, resolvedUrl, context)
    }
}

/** Extracts a single crisp, vivid-yet-faithful rim color from a tiny 32×32 cover thumbnail. */
private fun extractEdgeColor(bmp: androidx.compose.ui.graphics.ImageBitmap): Color {
    val w = bmp.width
    val h = bmp.height
    if (w <= 0 || h <= 0) return Color.White.copy(alpha = 0.25f)
    val grid = 8
    val row = IntArray(w)
    var bestR = 0.6f
    var bestG = 0.6f
    var bestB = 0.65f
    var sumR = 0.0
    var sumG = 0.0
    var sumB = 0.0
    var sumW = 0.0

    for (gy in 0 until grid) {
        val y = ((gy + 0.5) * h / grid).toInt().coerceIn(0, h - 1)
        bmp.readPixels(row, startX = 0, startY = y, width = w, height = 1)
        for (gx in 0 until grid) {
            val x = ((gx + 0.5) * w / grid).toInt().coerceIn(0, w - 1)
            val argb = row[x]
            val r = ((argb ushr 16) and 0xFF) / 255.0
            val g = ((argb ushr 8) and 0xFF) / 255.0
            val b = (argb and 0xFF) / 255.0
            val hi = max(r, max(g, b))
            val lo = min(r, min(g, b))
            val chroma = hi - lo
            // Weight by chroma so vivid card colors shine along the prism hairline while dark covers stay subtle.
            val weight = 0.12 + chroma * chroma * 4.5
            sumR += r * weight
            sumG += g * weight
            sumB += b * weight
            sumW += weight
        }
    }
    if (sumW > 1e-6) {
        bestR = (sumR / sumW).toFloat()
        bestG = (sumG / sumW).toFloat()
        bestB = (sumB / sumW).toFloat()
    }
    val hi = max(bestR, max(bestG, bestB))
    val lo = min(bestR, min(bestG, bestB))
    val chroma = hi - lo
    val lum = 0.2126f * bestR + 0.7152f * bestG + 0.0722f * bestB
    // Gentle boost only for genuinely colored cards so dark/monochrome covers reflect soft silver.
    val satBoost = if (chroma > 0.08f) 1.25f else 1.0f
    var nr = (lum + (bestR - lum) * satBoost).coerceIn(0f, 1f)
    var ng = (lum + (bestG - lum) * satBoost).coerceIn(0f, 1f)
    var nb = (lum + (bestB - lum) * satBoost).coerceIn(0f, 1f)
    if (lum < 0.28f && chroma > 0.08f) {
        val scale = (0.34f / lum.coerceAtLeast(0.08f)).coerceAtMost(2.2f)
        nr = (nr * scale).coerceAtMost(0.95f)
        ng = (ng * scale).coerceAtMost(0.95f)
        nb = (nb * scale).coerceAtMost(0.95f)
    }
    return Color(nr.coerceIn(0.12f, 0.96f), ng.coerceIn(0.12f, 0.96f), nb.coerceIn(0.14f, 0.98f), 1f)
}
