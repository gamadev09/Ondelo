package com.music.ondelo.desktop

import java.io.File
import java.util.concurrent.TimeUnit
import kotlin.math.abs

/** What a file really holds, read from the file and not from what its source promised. */
data class AudioFormat(val codec: String, val bits: Int?, val sampleRate: Int, val seconds: Double) {
    val lossless: Boolean get() = codec in LOSSLESS || codec.startsWith("pcm_") || codec.startsWith("dsd_")

    /** The player's label. Ordinary streams get none. */
    val label: String?
        get() = when {
            !lossless -> null
            (bits ?: 0) > 16 || sampleRate > 48_000 -> "Hi-Res Lossless"
            else -> "Lossless"
        }

    /** The kind of file that can hold it as it is. */
    val extension: String
        get() = when {
            codec == "flac" -> "flac"
            codec == "mp3" -> "mp3"
            codec == "opus" || codec == "vorbis" -> "mka"
            codec.startsWith("pcm_") -> "wav"
            else -> "m4a"
        }

    companion object {
        private val LOSSLESS = setOf("flac", "alac", "ape", "wavpack", "tta")
        private val DURATION = Regex("""Duration: (\d+):(\d+):(\d+\.?\d*)""")
        private val STREAM = Regex("""Audio: (\w+).*?, (\d+) Hz, [^,]+, (\w+)(?: \((\d+) bit\))?""")

        /** Asks ffmpeg, which describes a file it's given nothing to do with. Null when there's no audio it can read. */
        fun of(file: File): AudioFormat? = runCatching {
            val process = ProcessBuilder(DesktopBinaries.ffmpeg, "-hide_banner", "-nostdin", "-i", file.absolutePath).redirectErrorStream(true).start()
            val said = process.inputStream.bufferedReader().readText()
            process.waitFor(5, TimeUnit.SECONDS)
            val (codec, rate, sample, stated) = STREAM.find(said)?.destructured ?: return null
            val (hours, minutes, seconds) = DURATION.find(said)?.destructured ?: return null
            // 24-bit audio is carried in 32-bit samples, with the real depth after it.
            val bits = stated.toIntOrNull() ?: Regex("""\d+""").find(sample)?.value?.toIntOrNull()
            AudioFormat(codec, bits, rate.toInt(), hours.toInt() * 3600 + minutes.toInt() * 60 + seconds.toDouble())
        }.getOrNull()
    }

    fun lasts(wanted: Int): Boolean = abs(seconds - wanted) <= 5
}
