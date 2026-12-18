package com.music.ondelo.desktop

import com.music.ondelo.data.lyrics.LyricLine
import com.music.ondelo.data.lyrics.LyricsSource
import com.music.ondelo.data.lyrics.NativeLyricsSync
import com.music.ondelo.data.model.Song
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.isActive
import kotlinx.coroutines.withContext
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.ConcurrentHashMap

/**
 * Desktop glue for [NativeLyricsSync]: decodes the playing song with the
 * bundled ffmpeg (mono, 16 kHz, at most [MAX_SECONDS]), asks the Rust core how
 * far the lyrics are off, and remembers the answer for the session.
 */
internal object DesktopLyricsSync {
    private const val RATE = 16_000
    private const val MAX_SECONDS = 300

    private val remembered = ConcurrentHashMap<String, NativeLyricsSync.Estimate>()

    init {
        NativeLyricsSync.install { System.load(libraryFile().absolutePath) }
    }

    /**
     * The correction to apply to [lines] for [song], or null when there is none
     * worth applying (not confident, not timed, library missing).
     */
    suspend fun offsetFor(player: DesktopAudioPlayer, song: Song, lines: List<LyricLine>, source: LyricsSource?): Long? {
        if (lines.size < 4) return null
        val key = "${song.videoId}|${source?.name}|${lines.first().timeMs}|${lines.size}"
        val estimate = remembered[key] ?: run {
            val pcm = decode(player.streamSourceFor(song)) ?: return null
            val found = withContext(Dispatchers.Default) { NativeLyricsSync.detect(pcm, RATE, lines) } ?: return null
            remembered[key] = found
            found
        }
        System.err.println(
            "[lyrics-sync] ${song.title} (${source?.label}, ${lines.count { it.isWordSynced }}/${lines.size} lines word-timed): " +
                "offset=${estimate.offsetMs}ms " +
                "score=${"%.2f".format(estimate.score)} prominence=${"%.1f".format(estimate.prominence)} " +
                "accepted=${estimate.accepted}",
        )
        return estimate.offsetMs.takeIf { estimate.accepted && it != 0L }
    }

    private suspend fun decode(input: String): FloatArray? = withContext(Dispatchers.IO) {
        val process = ProcessBuilder(
            DesktopBinaries.ffmpeg, "-v", "error",
            "-i", input,
            "-t", MAX_SECONDS.toString(),
            "-f", "f32le", "-ac", "1", "-ar", RATE.toString(),
            "pipe:1",
        ).redirectError(ProcessBuilder.Redirect.DISCARD).start()
        try {
            var samples = FloatArray(RATE * 60)
            var count = 0
            val bytes = ByteArray(1 shl 16)
            val stream = process.inputStream
            var carry = 0
            while (currentCoroutineContext().isActive) {
                val read = stream.read(bytes, carry, bytes.size - carry)
                if (read <= 0) break
                val total = carry + read
                val whole = total / 4
                if (count + whole > samples.size) samples = samples.copyOf(maxOf(samples.size * 2, count + whole))
                ByteBuffer.wrap(bytes, 0, whole * 4).order(ByteOrder.LITTLE_ENDIAN).asFloatBuffer().get(samples, count, whole)
                count += whole
                carry = total - whole * 4
                if (carry > 0) System.arraycopy(bytes, whole * 4, bytes, 0, carry)
            }
            if (count < RATE * 20) null else samples.copyOf(count)
        } finally {
            process.destroyForcibly()
        }
    }

    private fun libraryFile(): File {
        val os = System.getProperty("os.name").orEmpty().lowercase()
        val name = when {
            os.contains("win") -> "sonora_core.dll"
            os.contains("mac") -> "libsonora_core.dylib"
            else -> "libsonora_core.so"
        }
        val candidates = buildList {
            System.getProperty("compose.application.resources.dir")?.takeIf { it.isNotBlank() }?.let { add(File(it, name)) }
            add(File("sonora-desktop/resources/macos/$name"))
            add(File("resources/macos/$name"))
            add(File("native/target/release/$name"))
            add(File("../native/target/release/$name"))
        }
        return candidates.firstOrNull { it.isFile } ?: candidates.last()
    }
}
