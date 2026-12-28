package com.music.ondelo.ui.components

import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import coil3.SingletonImageLoader
import coil3.compose.LocalPlatformContext
import coil3.request.ImageRequest
import coil3.request.SuccessResult
import coil3.toBitmap
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.jetbrains.skia.Bitmap
import org.jetbrains.skia.ColorAlphaType
import org.jetbrains.skia.ColorType
import org.jetbrains.skia.EncodedImageFormat
import org.jetbrains.skia.Image
import org.jetbrains.skia.ImageInfo
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.Collections

private const val STRIP = 0.4f
private const val WIDTH = 48
private const val RADIUS = 3
private const val PASSES = 3

private val blurredCache: MutableMap<String, ByteArray> = Collections.synchronizedMap(
    object : LinkedHashMap<String, ByteArray>(64, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, ByteArray>?): Boolean =
            size > 128
    },
)

/**
 * Matches Android's [BackdropBlur]: crops the bottom 40% of the cover, scales
 * it down to 48px wide, and applies 3 passes of a radius-3 box blur so
 * `TopPicksShelf` never squashes a sharp full cover into the caption strip.
 */
@Composable
actual fun rememberBlurredBackdrop(url: String?): Any? {
    val context = LocalPlatformContext.current
    var bytes by remember(url) { mutableStateOf(url?.let { blurredCache[it] }) }
    LaunchedEffect(url, context) {
        if (url == null) {
            bytes = null
            return@LaunchedEffect
        }
        blurredCache[url]?.let {
            bytes = it
            return@LaunchedEffect
        }
        val computed = withContext(Dispatchers.IO) {
            runCatching {
                val request = ImageRequest.Builder(context)
                    .data(url)
                    .size(160)
                    .build()
                val result = SingletonImageLoader.get(context).execute(request) as? SuccessResult
                    ?: return@runCatching null
                val input = result.image.toBitmap()
                blurBottomStripPng(input)
            }.getOrNull()
        }
        if (computed != null) {
            blurredCache[url] = computed
            bytes = computed
        }
    }
    return bytes
}

private fun blurBottomStripPng(input: Bitmap): ByteArray? {
    val srcW = input.width
    val srcH = input.height
    if (srcW <= 0 || srcH <= 0) return null

    val top = (srcH * (1f - STRIP)).toInt().coerceIn(0, srcH - 1)
    val cropH = (srcH - top).coerceAtLeast(1)
    val dstW = WIDTH
    val dstH = (cropH * dstW / srcW.toFloat()).toInt().coerceAtLeast(4)

    val pixels = IntArray(dstW * dstH)
    for (y in 0 until dstH) {
        val sy = (top + (y + 0.5f) * cropH / dstH).toInt().coerceIn(top, srcH - 1)
        for (x in 0 until dstW) {
            val sx = ((x + 0.5f) * srcW / dstW).toInt().coerceIn(0, srcW - 1)
            pixels[y * dstW + x] = input.getColor(sx, sy)
        }
    }

    repeat(PASSES) {
        boxBlur(pixels, dstW, dstH, RADIUS, horizontal = true)
        boxBlur(pixels, dstW, dstH, RADIUS, horizontal = false)
    }

    val out = Bitmap()
    out.allocPixels(ImageInfo(dstW, dstH, ColorType.BGRA_8888, ColorAlphaType.UNPREMUL))
    val buf = ByteBuffer.allocate(pixels.size * 4).order(ByteOrder.LITTLE_ENDIAN)
    buf.asIntBuffer().put(pixels)
    out.installPixels(buf.array())
    out.setImmutable()
    return Image.makeFromBitmap(out).encodeToData(EncodedImageFormat.PNG)?.bytes
}

private fun boxBlur(pixels: IntArray, width: Int, height: Int, radius: Int, horizontal: Boolean) {
    val lines = if (horizontal) height else width
    val length = if (horizontal) width else height
    val line = IntArray(length)
    val window = radius * 2 + 1
    for (l in 0 until lines) {
        fun at(i: Int) = if (horizontal) l * width + i else i * width + l
        for (i in 0 until length) line[i] = pixels[at(i)]
        var r = 0
        var g = 0
        var b = 0
        for (k in -radius..radius) {
            val p = line[k.coerceIn(0, length - 1)]
            r += p shr 16 and 0xFF
            g += p shr 8 and 0xFF
            b += p and 0xFF
        }
        for (i in 0 until length) {
            val old = line[(i - radius).coerceIn(0, length - 1)]
            val nxt = line[(i + radius + 1).coerceIn(0, length - 1)]
            pixels[at(i)] = (0xFF shl 24) or ((r / window) shl 16) or ((g / window) shl 8) or (b / window)
            r += (nxt shr 16 and 0xFF) - (old shr 16 and 0xFF)
            g += (nxt shr 8 and 0xFF) - (old shr 8 and 0xFF)
            b += (nxt and 0xFF) - (old and 0xFF)
        }
    }
}
