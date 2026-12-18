package com.music.ondelo.desktop

import java.io.File
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * A song with its voice apart: a WAV of four channels, the first two without the voice and the last two with only it.
 *
 * It can be played before it's finished. Until a part has been separated it holds the song as it was, with the voice's
 * channels silent.
 */
internal class StemFile(val file: File, mix: ShortArray) : AutoCloseable {
    private val frames = mix.size / 2
    private val out = RandomAccessFile(file, "rw")

    init {
        out.setLength(0)
        val bytes = frames * FRAME_BYTES
        out.write(
            ByteBuffer.allocate(HEADER).order(ByteOrder.LITTLE_ENDIAN).apply {
                put("RIFF".toByteArray()); putInt(HEADER - 8 + bytes); put("WAVEfmt ".toByteArray()); putInt(16)
                putShort(1); putShort(CHANNELS.toShort()); putInt(RATE); putInt(RATE * FRAME_BYTES); putShort(FRAME_BYTES.toShort()); putShort(16)
                put("data".toByteArray()); putInt(bytes)
            }.array(),
        )
        writeFrames(0, frames) { frame, channel -> if (channel < 2) mix[frame * 2 + channel] else 0 }
    }

    /** Puts in the separated part from [start]: [vocals] of both sides, taken out of [mix]. */
    fun write(start: Int, vocals: Array<FloatArray>, mix: ShortArray) {
        writeFrames(start, vocals[0].size) { frame, channel ->
            val voice = vocals[channel % 2][frame - start] * 32767f
            (if (channel < 2) mix[frame * 2 + channel] - voice else voice).toInt().coerceIn(-32768, 32767).toShort()
        }
    }

    private fun writeFrames(start: Int, count: Int, sample: (Int, Int) -> Short) {
        val buffer = ByteBuffer.allocate(AT_ONCE * FRAME_BYTES).order(ByteOrder.LITTLE_ENDIAN)
        out.seek(HEADER + start.toLong() * FRAME_BYTES)
        for (first in start until start + count step AT_ONCE) {
            buffer.clear()
            for (frame in first until minOf(first + AT_ONCE, start + count)) {
                for (channel in 0 until CHANNELS) buffer.putShort(sample(frame, channel))
            }
            out.write(buffer.array(), 0, buffer.position())
        }
    }

    override fun close() = out.close()

    companion object {
        const val RATE = 44_100
        private const val CHANNELS = 4
        private const val FRAME_BYTES = CHANNELS * 2
        private const val HEADER = 44
        private const val AT_ONCE = 16_384
    }
}
