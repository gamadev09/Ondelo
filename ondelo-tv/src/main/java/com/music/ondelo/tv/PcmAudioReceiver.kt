package com.music.ondelo.tv

import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import com.music.ondelo.data.Http
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import okhttp3.Request
import java.util.concurrent.TimeUnit

/**
 * Plays the live 44.1 kHz, 16-bit, stereo PCM `/stream.wav` cast by Ondelo Desktop or Android
 * natively through Android's [AudioTrack]. Exposes the hardware sample clock ([currentTimeSec])
 * so lyrics stay locked to what the TV speakers are actually outputting.
 */
class PcmAudioReceiver(
    private val scope: CoroutineScope,
    private val url: String,
    initialVolume: Float,
    private val onPlaying: () -> Unit,
    private val onEnded: () -> Unit,
) {
    @Volatile private var closed = false
    @Volatile private var volume = initialVolume.coerceIn(0f, 1f)
    @Volatile private var track: AudioTrack? = null
    @Volatile private var started = false
    @Volatile private var totalFramesWritten = 0L

    private var job: Job? = null
    private var call: okhttp3.Call? = null

    /** Seconds of the PCM stream the TV's hardware audio pipeline has actually played. */
    val currentTimeSec: Double
        get() {
            val t = track ?: return 0.0
            if (!started) return 0.0
            val headFrames = t.playbackHeadPosition.toLong() and 0xFFFF_FFFFL
            return headFrames.coerceAtMost(totalFramesWritten) / SAMPLE_RATE.toDouble()
        }

    fun start() {
        job = scope.launch(Dispatchers.IO) {
            val streamClient = Http.client.newBuilder()
                .connectTimeout(5, TimeUnit.SECONDS)
                .readTimeout(0, TimeUnit.MILLISECONDS)
                .build()
            val req = Request.Builder().url(url).build()
            val c = streamClient.newCall(req)
            call = c
            try {
                c.execute().use { resp ->
                    if (!resp.isSuccessful) return@use
                    val input = resp.body?.byteStream() ?: return@use

                    val minBuf = AudioTrack.getMinBufferSize(
                        SAMPLE_RATE,
                        AudioFormat.CHANNEL_OUT_STEREO,
                        AudioFormat.ENCODING_PCM_16BIT,
                    ).coerceAtLeast(32 * 1024)

                    val audioTrack = AudioTrack.Builder()
                        .setAudioAttributes(
                            AudioAttributes.Builder()
                                .setUsage(AudioAttributes.USAGE_MEDIA)
                                .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                                .build(),
                        )
                        .setAudioFormat(
                            AudioFormat.Builder()
                                .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                                .setSampleRate(SAMPLE_RATE)
                                .setChannelMask(AudioFormat.CHANNEL_OUT_STEREO)
                                .build(),
                        )
                        .setTransferMode(AudioTrack.MODE_STREAM)
                        .setBufferSizeInBytes(minBuf * 2)
                        .build()

                    audioTrack.setVolume(volume)
                    audioTrack.play()
                    track = audioTrack

                    // Skip 44-byte RIFF/WAVE header.
                    var headerLeft = WAV_HEADER_BYTES
                    val buf = ByteArray(16 * 1024)
                    var carryLen = 0
                    val carry = ByteArray(BYTES_PER_FRAME)

                    while (isActive && !closed) {
                        val n = input.read(buf)
                        if (n <= 0) break
                        var off = 0
                        var len = n
                        if (headerLeft > 0) {
                            val skip = minOf(headerLeft, len)
                            headerLeft -= skip
                            off += skip
                            len -= skip
                        }
                        if (len <= 0) continue

                        if (carryLen > 0) {
                            val need = BYTES_PER_FRAME - carryLen
                            if (len >= need) {
                                System.arraycopy(buf, off, carry, carryLen, need)
                                audioTrack.write(carry, 0, BYTES_PER_FRAME)
                                totalFramesWritten += 1
                                off += need
                                len -= need
                                carryLen = 0
                            } else {
                                System.arraycopy(buf, off, carry, carryLen, len)
                                carryLen += len
                                continue
                            }
                        }

                        val aligned = (len / BYTES_PER_FRAME) * BYTES_PER_FRAME
                        if (aligned > 0) {
                            val written = audioTrack.write(buf, off, aligned)
                            if (written > 0) {
                                totalFramesWritten += written / BYTES_PER_FRAME
                                if (!started) {
                                    started = true
                                    onPlaying()
                                }
                            }
                            off += aligned
                            len -= aligned
                        }
                        if (len > 0) {
                            System.arraycopy(buf, off, carry, 0, len)
                            carryLen = len
                        }
                    }
                }
            } catch (_: Exception) {
                // Stream ended or closed.
            } finally {
                releaseTrack()
                if (!closed) onEnded()
            }
        }
    }

    fun setVolume(level: Float) {
        volume = level.coerceIn(0f, 1f)
        runCatching { track?.setVolume(volume) }
    }

    fun close() {
        if (closed) return
        closed = true
        runCatching { call?.cancel() }
        job?.cancel()
        releaseTrack()
    }

    private fun releaseTrack() {
        val t = track
        track = null
        if (t != null) {
            runCatching { t.pause() }
            runCatching { t.flush() }
            runCatching { t.stop() }
            runCatching { t.release() }
        }
    }

    companion object {
        private const val SAMPLE_RATE = 44_100
        private const val BYTES_PER_FRAME = 4
        private const val WAV_HEADER_BYTES = 44
    }
}
