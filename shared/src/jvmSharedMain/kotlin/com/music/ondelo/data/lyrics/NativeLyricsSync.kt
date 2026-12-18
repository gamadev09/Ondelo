package com.music.ondelo.data.lyrics

import com.music.ondelo.data.DebugLog

/**
 * Automatic lyrics offset detection, done by the Rust core
 * (`native/sonora-core/src/lyrics_sync`).
 *
 * Given the song's audio and its timed lyrics, finds how many milliseconds
 * the lyrics are early or late (the same amount for every line) by matching
 * when singing happens in the audio against when the lines say it should.
 * Only results marked [Estimate.accepted] should be applied.
 */
object NativeLyricsSync {

    /** Milliseconds to add to every lyric timestamp, and how sure the match is. */
    data class Estimate(
        val offsetMs: Long,
        val score: Double,
        val prominence: Double,
        val accepted: Boolean,
    )

    private const val TAG = "LyricsSync"
    private const val LIBRARY = "sonora_core"

    @Volatile private var loader: (() -> Unit)? = null

    /** Lets an app load the library its own way (e.g. from a bundled path). Call before first use. */
    fun install(loader: () -> Unit) {
        this.loader = loader
    }

    val available: Boolean by lazy {
        try {
            val custom = loader
            if (custom != null) custom() else System.loadLibrary(LIBRARY)
            true
        } catch (t: Throwable) {
            DebugLog.w(TAG, "native library unavailable", t)
            false
        }
    }

    /**
     * Estimates the offset for [lines] against mono [pcm] at [sampleRate].
     * Null when the library is missing, the lyrics aren't timed, or there is
     * too little to go on. Blocking and CPU-heavy: call off the main thread.
     */
    fun detect(pcm: FloatArray, sampleRate: Int, lines: List<LyricLine>): Estimate? {
        val sung = lines.filter { !it.isGap && it.timeMs >= 0 }
        if (sung.size < 4 || pcm.isEmpty() || !available) return null
        // Untimed lyrics all sit at 0 and say nothing about timing.
        if (sung.map { it.timeMs }.distinct().size < 4) return null

        val starts = LongArray(sung.size) { sung[it].timeMs }
        val ends = LongArray(sung.size) { if (sung[it].hasKnownEnd) sung[it].endMs else -1L }
        val words = IntArray(sung.size) { i ->
            val line = sung[i]
            if (line.words.isNotEmpty()) line.words.size
            else line.text.split(' ').count { it.isNotBlank() }
        }
        val out = DoubleArray(4)
        val ok = runCatching { estimate(pcm, sampleRate, starts, ends, words, out) }
            .onFailure { DebugLog.w(TAG, "native estimate failed", it) }
            .getOrDefault(false)
        if (!ok) return null
        return Estimate(out[0].toLong(), out[1], out[2], out[3] != 0.0)
    }

    @JvmStatic
    private external fun estimate(
        pcm: FloatArray,
        rate: Int,
        starts: LongArray,
        ends: LongArray,
        words: IntArray,
        out: DoubleArray,
    ): Boolean
}

/** Every timestamp in these lines moved by [offsetMs], clamped at 0. */
fun List<LyricLine>.shiftedBy(offsetMs: Long): List<LyricLine> =
    if (offsetMs == 0L) this else map { it.shiftedBy(offsetMs) }

fun LyricLine.shiftedBy(offsetMs: Long): LyricLine {
    fun t(ms: Long) = (ms + offsetMs).coerceAtLeast(0L)
    return copy(
        timeMs = t(timeMs),
        words = words.map { w ->
            w.copy(
                startMs = t(w.startMs),
                endMs = t(w.endMs),
                syllables = w.syllables.map { s -> s.copy(startMs = t(s.startMs), endMs = t(s.endMs)) },
            )
        },
        sungUntilMs = sungUntilMs?.let(::t),
        background = background?.shiftedBy(offsetMs),
        timingSource = timingSource?.shiftedBy(offsetMs),
    )
}
