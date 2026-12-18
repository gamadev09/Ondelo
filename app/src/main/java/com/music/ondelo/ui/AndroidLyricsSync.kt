package com.music.ondelo.ui

import android.net.Uri
import android.os.SystemClock
import android.util.Log
import com.music.ondelo.data.lyrics.LyricLine
import com.music.ondelo.data.lyrics.LyricsSource
import com.music.ondelo.data.lyrics.NativeLyricsSync
import com.music.ondelo.playback.AudioCache
import com.music.ondelo.playback.smart.AudioDecoder
import java.util.concurrent.ConcurrentHashMap
import kotlin.coroutines.coroutineContext
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext

/**
 * How far the shown lyrics sit from the playing song, measured by the Rust estimator in
 * [NativeLyricsSync]: the Android twin of the desktop's `DesktopLyricsSync`.
 *
 * It reads the audio the player has already cached rather than fetching the song again, so it
 * waits for playback to have it on disk. Only a confident answer is returned; anything else
 * leaves the lyrics as the provider timed them.
 */
internal object AndroidLyricsSync {
    private const val TAG = "LyricsSync"
    private const val RATE = 16_000
    private const val MAX_SECONDS = 300.0
    private const val MIN_SECONDS = 20
    private const val WAIT_FOR_AUDIO_MS = 120_000L

    /** Offsets already measured this session, 0 meaning "leave as is". */
    private val measured = ConcurrentHashMap<String, Long>()

    suspend fun offsetFor(
        videoId: String,
        lines: List<LyricLine>,
        source: LyricsSource?,
        durationMs: Long,
    ): Long? {
        if (!NativeLyricsSync.available) return null
        val key = "$videoId|${source?.name}|${lines.firstOrNull { it.timeMs > 0 }?.timeMs}|${lines.size}"
        measured[key]?.let { return it.takeIf { offset -> offset != 0L } }

        val uri = Uri.parse("bitchord://watch?v=$videoId")
        val deadline = SystemClock.elapsedRealtime() + WAIT_FOR_AUDIO_MS
        while (!AudioCache.isFullyCached(uri) && SystemClock.elapsedRealtime() < deadline) delay(3_000)

        val seconds = if (durationMs > 0) minOf(durationMs / 1000.0, MAX_SECONDS) else MAX_SECONDS
        val job = coroutineContext[Job]
        val pcm = withContext(Dispatchers.IO) {
            val audio = AudioCache.mediaDataSource(uri)
                ?: AudioCache.headMediaDataSource(uri)?.takeIf { AudioCache.cachedPrefixBytes(uri) > 0 }
                ?: return@withContext null
            audio.use { decode16k(it, seconds) { job?.isActive == false } }
        } ?: return null
        if (pcm.size < RATE * MIN_SECONDS) return null

        val estimate = withContext(Dispatchers.Default) { NativeLyricsSync.detect(pcm, RATE, lines) } ?: return null
        Log.d(
            TAG,
            "$videoId (${source?.name}): offset=${estimate.offsetMs}ms score=${"%.2f".format(estimate.score)} " +
                "prominence=${"%.1f".format(estimate.prominence)} accepted=${estimate.accepted}",
        )
        val offset = if (estimate.accepted) estimate.offsetMs else 0L
        measured[key] = offset
        return offset.takeIf { it != 0L }
    }

    /**
     * Mono at 16 kHz, averaged down from whatever rate the file decodes at as it streams, so a
     * five minute song is 19 MB here rather than the 58 MB it would be at 48 kHz.
     */
    private fun decode16k(audio: android.media.MediaDataSource, seconds: Double, abort: () -> Boolean): FloatArray? {
        val out = FloatArray((seconds * RATE).toInt() + RATE)
        var written = 0
        var sum = 0f
        var count = 0
        var phase = 0.0
        AudioDecoder.streamRegion(audio, 0.0, seconds, abort) { samples, _, rate ->
            val step = rate / RATE.toDouble()
            for (sample in samples) {
                sum += sample
                count++
                phase += 1.0
                if (phase >= step) {
                    phase -= step
                    if (written < out.size) out[written++] = sum / count
                    sum = 0f
                    count = 0
                }
            }
        } ?: return null
        return out.copyOf(written)
    }
}
