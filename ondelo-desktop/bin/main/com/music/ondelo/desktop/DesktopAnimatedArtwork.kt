package com.music.ondelo.desktop

import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asComposeImageBitmap
import com.music.ondelo.data.canvas.AppleMusicCanvas
import java.io.DataInputStream
import java.io.File
import java.util.concurrent.ConcurrentHashMap
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.withContext
import org.jetbrains.skia.Bitmap
import org.jetbrains.skia.ColorAlphaType
import org.jetbrains.skia.ColorType
import org.jetbrains.skia.ImageInfo

/**
 * Resolves Apple Music square animated album artwork (`.m3u8`) for desktop Now Playing
 * using the exact same [AppleMusicCanvas] engine from `:shared` as Android mobile.
 */
object DesktopAnimatedArtworkResolver {
    private val cache = ConcurrentHashMap<String, String>()
    private val misses = ConcurrentHashMap.newKeySet<String>()

    suspend fun resolve(videoId: String, title: String, artist: String, album: String?): String? {
        cache[videoId]?.let { return it }
        if (videoId in misses) return null

        val (found, transientError) = withContext(Dispatchers.IO) {
            var transient = false
            val res = runCatching { AppleMusicCanvas.searchWithResult(title, artist, album) }.getOrNull()
            when (res) {
                is AppleMusicCanvas.LookupResult.Found -> return@withContext res.artwork.url to false
                is AppleMusicCanvas.LookupResult.TransientError, null -> transient = true
                is AppleMusicCanvas.LookupResult.NotFound -> {
                    val cleaned = title.replace(Regex("\\s*[\\(\\[](Official|Audio|Video|Lyrics|Visualizer|HD|4K)[^\\)\\]]*[\\)\\]]", RegexOption.IGNORE_CASE), "").trim()
                    if (cleaned.isNotBlank() && cleaned != title) {
                        val retry = runCatching { AppleMusicCanvas.searchWithResult(cleaned, artist, album) }.getOrNull()
                        if (retry is AppleMusicCanvas.LookupResult.Found) return@withContext retry.artwork.url to false
                        if (retry is AppleMusicCanvas.LookupResult.TransientError || retry == null) transient = true
                    }
                }
            }
            null to transient
        }
        System.err.println("[artwork] RESULT '$title' / $artist / album=$album -> ${found ?: if (transientError) "failed (will retry)" else "none (remembered)"}") // TEMP DEBUG
        if (found != null) {
            cache[videoId] = found
        } else if (!transientError) {
            misses.add(videoId)
        }
        return found
    }
}

private const val FPS = 30

/**
 * The current frame of a short looping clip, cropped to [width] by [height], or null until there is one.
 * ffmpeg decodes the loop as it's shown, into two frames used in turn, so a clip of any length takes the same memory.
 */
@Composable
internal fun rememberClipFrame(url: String?, width: Int, height: Int, playing: Boolean): ImageBitmap? =
    rememberClipFrameState(url, width, height, playing).value

/**
 * State-backed variant of [rememberClipFrame] so callers can pass the [androidx.compose.runtime.State]
 * down without recomposing the whole window 30 times per second on every decoded frame.
 */
@Composable
internal fun rememberClipFrameState(
    url: String?,
    width: Int,
    height: Int,
    playing: Boolean,
): androidx.compose.runtime.State<ImageBitmap?> {
    val frame = remember(url) { mutableStateOf<ImageBitmap?>(null) }
    var decoder by remember(url) { mutableStateOf<Process?>(null) }
    val moving by rememberUpdatedState(playing)
    if (url == null) return frame

    // A blocked read only ends with the process it reads from.
    DisposableEffect(url) { onDispose { decoder?.destroyForcibly() } }

    LaunchedEffect(url, width, height) {
        withContext(Dispatchers.IO) {
            val process = runCatching { decode(storedClip(url) ?: url, width, height) }.getOrNull() ?: return@withContext
            decoder = process
            try {
                val input = DataInputStream(process.inputStream)
                val pixels = ByteArray(width * height * 4)
                val info = ImageInfo(width, height, ColorType.BGRA_8888, ColorAlphaType.OPAQUE)
                val buffers = List(2) { Bitmap().apply { allocPixels(info) } }
                var turn = 0
                var due = System.nanoTime()
                while (isActive) {
                    if (!moving && frame.value != null) {
                        delay(80)
                        due = System.nanoTime()
                        continue
                    }
                    input.readFully(pixels)
                    val next = buffers[turn++ % 2]
                    // On the thread that draws: written there, a buffer is never half
                    // replaced while the screen is reading it, which is what threw
                    // "Failed to Image::makeFromBitmap" and took the window down.
                    withContext(Dispatchers.Main) {
                        next.installPixels(info, pixels, width * 4)
                        frame.value = next.asComposeImageBitmap()
                    }
                    due = maxOf(due + 1_000_000_000L / FPS, System.nanoTime() - 200_000_000L)
                    delay(((due - System.nanoTime()) / 1_000_000L).coerceAtLeast(0))
                }
            } catch (_: java.io.IOException) {
                // The decoder ended: the last frame stays up.
            } finally {
                process.destroyForcibly()
            }
        }
    }
    return frame
}

private fun decode(source: String, width: Int, height: Int): Process = ProcessBuilder(
    DesktopBinaries.ffmpeg, "-loglevel", "quiet", "-stream_loop", "-1", "-i", source, "-an",
    "-vf", "scale=$width:$height:force_original_aspect_ratio=increase,crop=$width:$height,fps=$FPS",
    "-f", "rawvideo", "-pix_fmt", "bgra", "pipe:1",
).redirectError(ProcessBuilder.Redirect.DISCARD).start()

/**
 * The clip copied to disk, so that looping it doesn't fetch it again. Also what Sonora TV is
 * given (SonoraTvBridge's /clip): a TV's web player can't be trusted with Apple's HLS, which
 * lists HEVC beside H.264, but plays a plain MP4. Moov first, so a player can start before
 * it's all arrived.
 */
internal fun storedClip(url: String): String? {
    val folder = File(System.getProperty("user.home"), ".cache/sonora/canvas").apply { mkdirs() }
    val clip = File(folder, "${url.hashCode().toUInt().toString(16)}-fhd.mp4")
    if (clip.length() > 0L) return clip.absolutePath
    val source = fhdRendition(url) ?: url
    val partial = File.createTempFile("clip", ".mp4", folder)
    val result = ProcessBuilder(DesktopBinaries.ffmpeg, "-loglevel", "quiet", "-y", "-i", source, "-an", "-c:v", "copy", "-movflags", "+faststart", partial.absolutePath)
        .redirectErrorStream(true).redirectOutput(ProcessBuilder.Redirect.DISCARD).start().waitFor()
    if (result == 0 && partial.length() > 0L && partial.renameTo(clip)) return clip.absolutePath
    partial.delete()
    return null
}

private const val WANTED_SIZE = 1080

private class Rendition(val url: String, val size: Int, val bandwidth: Long, val h264: Boolean, val sdr: Boolean)

/**
 * Apple lists each clip in several sizes, up to 4K HEVC, and ffmpeg left to itself takes the
 * largest: a minute to fetch a seven second loop, and more than this Mac can decode smoothly,
 * for a picture shown at 600 points and blurred. This picks the 1080 one, H.264 where there is
 * one, or the nearest size, preferring a bigger one to a smaller one. Null keeps ffmpeg's choice.
 */
private fun fhdRendition(master: String): String? = runCatching {
    val connection = java.net.URI(master).toURL().openConnection().apply {
        connectTimeout = 10_000
        readTimeout = 10_000
    }
    val lines = connection.getInputStream().use { it.readBytes().decodeToString() }.lines()
    val renditions = lines.indices.mapNotNull { i ->
        val line = lines[i]
        if (!line.startsWith("#EXT-X-STREAM-INF:")) return@mapNotNull null
        val uri = lines.getOrNull(i + 1)?.trim()?.takeIf { it.isNotEmpty() && !it.startsWith("#") } ?: return@mapNotNull null
        val size = Regex("""RESOLUTION=(\d+)x\d+""").find(line)?.groupValues?.get(1)?.toInt() ?: return@mapNotNull null
        val bandwidth = Regex("""(?<![-A-Z])BANDWIDTH=(\d+)""").find(line)?.groupValues?.get(1)?.toLong() ?: Long.MAX_VALUE
        Rendition(
            url = java.net.URI(master).resolve(uri).toString(),
            size = size,
            bandwidth = bandwidth,
            h264 = line.contains("avc1"),
            sdr = !line.contains("VIDEO-RANGE=PQ") && !line.contains("VIDEO-RANGE=HLG"),
        )
    }
    val pick = renditions.filter { it.sdr }.ifEmpty { renditions }.minWithOrNull(
        compareBy<Rendition>(
            { if (it.size >= WANTED_SIZE) it.size - WANTED_SIZE else (WANTED_SIZE - it.size) * 2 },
            { !it.h264 },
            { it.bandwidth },
        ),
    )
    System.err.println("[artwork] picked ${pick?.size}px ${if (pick?.h264 == true) "H.264" else "HEVC"} of ${renditions.size} renditions") // TEMP DEBUG
    pick?.url
}.getOrNull()
