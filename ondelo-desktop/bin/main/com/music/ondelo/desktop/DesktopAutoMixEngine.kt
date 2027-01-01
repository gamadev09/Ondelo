package com.music.ondelo.desktop

import com.music.ondelo.playback.smart.AnalysisLog
import com.music.ondelo.playback.smart.BeatTracker
import com.music.ondelo.playback.smart.MelSpectrogram
import com.music.ondelo.playback.smart.NativeAnalysisLibrary
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import okhttp3.OkHttpClient
import okhttp3.Request
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.Locale
import kotlin.math.abs
import kotlin.math.ln
import kotlin.math.roundToInt
import kotlin.math.sqrt

/** How two songs are joined; all times in seconds. */
data class AutoMixPlan(
    /** Where in the song playing now the next one comes in, and where the next one starts. */
    val outStart: Double,
    val inStart: Double,
    /** How long both play. */
    val seconds: Double,
    /** The next song's speed while both play. */
    val rate: Double = 1.0,
    /** Length of one beat; null when it's a plain fade. */
    val beat: Double? = null,
) {
    val isBeatmatched: Boolean get() = beat != null
    val fadeDurationMs: Long get() = (seconds * 1000).toLong()
}

/**
 * Plans AutoMix, the same way as the iPhone and Mac app (`BeatAnalyzer.swift`), with Android's beat model
 * ([BeatTracker]) finding the beats. Both songs' beats and bars line up while they overlap. Music without a steady
 * beat, or with tempos too far apart, gets a plain fade between where the one ends and the other starts sounding.
 */
object DesktopAutoMixEngine {

    private val http = OkHttpClient()
    private val audioCacheDir by lazy {
        File(System.getProperty("java.io.tmpdir"), "sonora-automix").apply { mkdirs() }
    }

    init {
        NativeAnalysisLibrary.install {
            val os = System.getProperty("os.name").lowercase()
            val arch = System.getProperty("os.arch").lowercase().let {
                when (it) {
                    "amd64", "x86_64" -> "x86_64"
                    "aarch64", "arm64" -> "aarch64"
                    else -> it
                }
            }
            val (plat, lib) = when {
                os.contains("mac") -> "macos-$arch" to "libbitchord_analysis.dylib"
                os.contains("win") -> "windows-$arch" to "bitchord_analysis.dll"
                else -> "linux-$arch" to "libbitchord_analysis.so"
            }
            val res = DesktopAutoMixEngine::class.java.getResourceAsStream("/native/$plat/$lib")
            if (res == null) {
                System.loadLibrary(NativeAnalysisLibrary.LIBRARY_NAME)
            } else {
                val dir = File(System.getProperty("user.home"), ".cache/sonora-desktop/native/$plat").apply { mkdirs() }
                val out = File(dir, lib)
                res.use { input -> out.outputStream().use { input.copyTo(it) } }
                System.load(out.absolutePath)
            }
        }
        AnalysisLog.install { message, error ->
            println("[AutoMix/analysis] $message${error?.let { " (${it.message})" } ?: ""}")
        }
    }

    private val beatModelFile: File? by lazy {
        runCatching {
            val dir = File(System.getProperty("user.home"), ".cache/sonora-desktop/models").apply { mkdirs() }
            val out = File(dir, BeatTracker.MODEL_ASSET)
            if (!out.exists() || out.length() == 0L) {
                val res = DesktopAutoMixEngine::class.java.getResourceAsStream("/models/${BeatTracker.MODEL_ASSET}")
                    ?: error("Missing /models/${BeatTracker.MODEL_ASSET}")
                res.use { input -> out.outputStream().use { input.copyTo(it) } }
            }
            out
        }.onFailure { println("[AutoMix] Beat model unavailable: ${it.message}") }.getOrNull()
    }

    private val beatTracker by lazy {
        BeatTracker(
            modelPath = { beatModelFile?.absolutePath ?: error("no beat model") },
            inferenceThreads = { (Runtime.getRuntime().availableProcessors() / 2).coerceIn(1, 4) },
        )
    }

    private const val FADE_SECONDS = 6.0
    private const val MIN_CONFIDENCE = 0.6

    /** How far a song may be slowed or sped up to match. */
    private val RATES = 0.9..1.25

    /** -45 dBFS: anything quieter is silence. */
    private const val SILENCE = 0.0056

    /** For when nothing is known about either song. */
    fun fade(end: Double, inStart: Double = 0.0) = AutoMixPlan((end - FADE_SECONDS).coerceAtLeast(0.0), inStart, FADE_SECONDS)

    /** [outSource] and [inSource] are files or addresses: the very ones that play, as another copy may start elsewhere. */
    suspend fun plan(outSource: String, outSeconds: Double, inSource: String): AutoMixPlan = withContext(Dispatchers.IO) {
        val outFile = localFileFor(outSource)
        val inFile = localFileFor(inSource)
        currentCoroutineContext().ensureActive()
        val rate = MelSpectrogram.sampleRate.toInt()
        val tailFrom = (outSeconds - 60).coerceAtLeast(0.0)
        val tail = outFile?.let { decodeMono(it, tailFrom, 62.0, rate) } ?: FloatArray(0)
        val head = inFile?.let { decodeMono(it, 0.0, 60.0, rate) } ?: FloatArray(0)
        val end = lastSound(tail, rate)?.let { (tailFrom + it).coerceAtMost(outSeconds) } ?: outSeconds
        val start = firstSound(head, rate) ?: 0.0
        currentCoroutineContext().ensureActive()
        beatMatched(tail, tailFrom, end, head, start) ?: fade(end, start)
    }

    private fun beatMatched(tail: FloatArray, tailFrom: Double, end: Double, head: FloatArray, start: Double): AutoMixPlan? {
        val out = runCatching { beatTracker.track(tail, tailFrom) }.getOrNull() ?: return null
        val into = runCatching { beatTracker.track(head, 0.0) }.getOrNull() ?: return null
        if (out.beatConfidence < MIN_CONFIDENCE || into.beatConfidence < MIN_CONFIDENCE) return null
        // A hair early still counts as the first bar.
        val inBar = into.downbeats.firstOrNull { it >= start - 0.05 } ?: return null
        for (beats in listOf(32, 16, 8)) {
            val seconds = beats * out.beatInterval
            if (seconds !in 3.5..16.0) continue
            val outBar = out.downbeats.lastOrNull { it <= end - seconds + 0.05 } ?: continue
            // The exact tempo right there, not the whole stretch's: music played by hand wanders.
            val outLine = Line.through(out.beats, outBar, seconds) ?: continue
            val inLine = Line.through(into.beats, inBar, seconds) ?: continue
            // Counted in half or double time if that's closer.
            val ratio = listOf(0.5, 1.0, 2.0).map { inLine.interval * it / outLine.interval }.minBy { abs(ln(it)) }
            if (ratio !in RATES) continue
            return AutoMixPlan(
                outStart = outLine.first,
                inStart = inLine.first.coerceAtLeast(0.0),
                seconds = beats * outLine.interval,
                rate = ratio,
                beat = outLine.interval,
            )
        }
        return null
    }

    /** An even beat through uneven ones: [first] is the beat nearest the place asked for. */
    private class Line(val first: Double, val interval: Double) {
        companion object {
            fun through(beats: List<Double>, from: Double, seconds: Double): Line? {
                val near = beats.filter { it > from - 0.1 && it < from + seconds + 0.1 }
                if (near.size < 6) return null
                val usual = near.zipWithNext { a, b -> b - a }.sorted().let { it[it.size / 2] }
                var count = 0
                val numbers = near.mapIndexed { i, time -> if (i > 0) count += ((time - near[i - 1]) / usual).roundToInt(); count.toDouble() }
                // A hole in the beats says the music stops or the beat was lost.
                if (near.size < (seconds / usual) * 0.7) return null
                val n = near.size
                val meanNumber = numbers.average()
                val meanTime = near.average()
                val interval = numbers.indices.sumOf { (numbers[it] - meanNumber) * (near[it] - meanTime) } /
                    numbers.sumOf { (it - meanNumber) * (it - meanNumber) }
                val first = meanTime - meanNumber * interval
                // The usual miss, so one odd beat doesn't count against the rest.
                val off = numbers.indices.map { abs(near[it] - first - numbers[it] * interval) }.sorted()[n / 2]
                return Line(first, interval).takeIf { off < 0.02 }
            }
        }
    }

    private fun firstSound(pcm: FloatArray, rate: Int): Double? {
        val window = rate / 20
        return (0 until pcm.size / window).firstOrNull { loud(pcm, it * window, window) }?.let { it * window / rate.toDouble() }
    }

    private fun lastSound(pcm: FloatArray, rate: Int): Double? {
        val window = rate / 20
        return (pcm.size / window - 1 downTo 0).firstOrNull { loud(pcm, it * window, window) }?.let { (it + 1) * window / rate.toDouble() }
    }

    private fun loud(pcm: FloatArray, from: Int, count: Int): Boolean {
        var sum = 0.0
        for (i in from until from + count) sum += pcm[i] * pcm[i]
        return sqrt(sum / count) > SILENCE
    }

    /** The song as a file; a stream is fetched whole, once. */
    private fun localFileFor(source: String): File? {
        if (!source.startsWith("http")) return File(source).takeIf { it.exists() }
        val file = File(audioCacheDir, source.substringAfter("id=").replace(Regex("[^A-Za-z0-9_-]"), "_") + ".audio")
        if (file.length() > 0L) {
            file.setLastModified(System.currentTimeMillis())
            return file
        }
        return runCatching {
            val part = File.createTempFile("song", ".part", audioCacheDir)
            try {
                http.newCall(Request.Builder().url(source).build()).execute().use { reply ->
                    if (!reply.isSuccessful) error("HTTP ${reply.code}")
                    part.outputStream().use { reply.body.byteStream().copyTo(it) }
                }
                part.renameTo(file)
            } finally {
                part.delete()
            }
            audioCacheDir.listFiles().orEmpty().filter { it.name.endsWith(".audio") }.sortedByDescending { it.lastModified() }.drop(6).forEach { it.delete() }
            file
        }.onFailure { println("[AutoMix] Couldn't fetch a song to analyse: ${it.message}") }.getOrNull()
    }

    private fun decodeMono(file: File, from: Double, seconds: Double, rate: Int): FloatArray = runCatching {
        val process = ProcessBuilder(
            DesktopBinaries.ffmpeg, "-v", "quiet",
            "-ss", String.format(Locale.US, "%.3f", from),
            "-t", String.format(Locale.US, "%.3f", seconds),
            "-i", file.absolutePath,
            "-ac", "1", "-ar", rate.toString(), "-f", "f32le", "pipe:1",
        ).redirectError(ProcessBuilder.Redirect.DISCARD).start()
        val bytes = process.inputStream.use { it.readBytes() }
        process.waitFor()
        val floats = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN).asFloatBuffer()
        FloatArray(floats.remaining()).also { floats.get(it) }
    }.getOrElse { FloatArray(0) }
}
