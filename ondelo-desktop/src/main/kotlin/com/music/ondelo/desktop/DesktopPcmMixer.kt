package com.music.ondelo.desktop

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import javax.sound.sampled.AudioFormat
import javax.sound.sampled.AudioSystem
import javax.sound.sampled.DataLine
import javax.sound.sampled.SourceDataLine
import kotlin.math.cos
import kotlin.math.sin

/**
 * Dual-deck JVM PCM mixer (44.1kHz stereo 16-bit LE) using ffmpeg for decoding
 * and SourceDataLine for output, enabling sample-accurate TransitionPlanner
 * cueing, equal-power blending, and real-time DSP filtering.
 */
class DesktopPcmMixer {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val format = AudioFormat(44100f, 16, 2, true, false)
    private var line: SourceDataLine? = null
    private var mixJob: Job? = null

    @Volatile
    var volume: Float = 1f

    @Volatile
    var isPaused: Boolean = false

    fun start() {
        if (line != null) return
        val info = DataLine.Info(SourceDataLine::class.java, format)
        val sdl = AudioSystem.getLine(info) as SourceDataLine
        sdl.open(format, 16384)
        sdl.start()
        line = sdl
    }

    fun stop() {
        mixJob?.cancel()
        mixJob = null
        line?.drain()
        line?.close()
        line = null
    }

    fun mixAndPlay(
        outgoingUrl: String,
        outgoingStartSec: Double,
        incomingUrl: String,
        incomingCueSec: Double,
        fadeDurationMs: Long,
        tempoRatio: Double = 1.0,
        useBassSwap: Boolean = false,
        onComplete: (Boolean) -> Unit,
    ) {
        start()
        mixJob?.cancel()
        mixJob = scope.launch {
            val outProc = spawnPcmDecoder(outgoingUrl, outgoingStartSec, 1.0)
            val inProc = spawnPcmDecoder(incomingUrl, incomingCueSec, tempoRatio)
            val outStream = outProc.inputStream
            val inStream = inProc.inputStream

            val framesPerChunk = 1024
            val bytesPerChunk = framesPerChunk * 4
            val outBuf = ByteArray(bytesPerChunk)
            val inBuf = ByteArray(bytesPerChunk)
            val mixBuf = ByteArray(bytesPerChunk)

            val totalFadeFrames = ((fadeDurationMs / 1000.0) * 44100.0).toLong().coerceAtLeast(1L)
            var mixedFrames = 0L
            var wroteAnyAudio = false
            // 1-pole ~200Hz low-pass state per channel for bass swap
            val lpAlpha = 0.0281
            val outLp = DoubleArray(2)
            val inLp = DoubleArray(2)

            try {
                while (isActive) {
                    if (isPaused) {
                        kotlinx.coroutines.delay(20L)
                        continue
                    }
                    val outRead = outStream.readNBytes(outBuf, 0, bytesPerChunk)
                    val inRead = inStream.readNBytes(inBuf, 0, bytesPerChunk)
                    if (outRead == 0 && inRead == 0) break
                    if (mixedFrames >= totalFadeFrames) break

                    val frames = maxOf(outRead, inRead) / 4
                    for (f in 0 until frames) {
                        val t = (mixedFrames.toDouble() / totalFadeFrames.toDouble()).coerceIn(0.0, 1.0)
                        val angle = t * (Math.PI / 2.0)
                        val outGain = cos(angle) * volume
                        val inGain = sin(angle) * volume

                        val idx = f * 4
                        // Bass swap: outgoing bass ducks in first half, incoming bass rises in second half
                        val outBassGain = if (useBassSwap) (1.0 - (t * 2.0).coerceIn(0.0, 1.0)) else 1.0
                        val inBassGain = if (useBassSwap) ((t - 0.5) * 2.0).coerceIn(0.0, 1.0) else 1.0
                        for (ch in 0 until 2) {
                            val bOff = idx + ch * 2
                            val oRaw = if (bOff + 1 < outRead) {
                                ((outBuf[bOff + 1].toInt() shl 8) or (outBuf[bOff].toInt() and 0xFF)).toShort().toDouble()
                            } else 0.0
                            val iRaw = if (bOff + 1 < inRead) {
                                ((inBuf[bOff + 1].toInt() shl 8) or (inBuf[bOff].toInt() and 0xFF)).toShort().toDouble()
                            } else 0.0
                            outLp[ch] += lpAlpha * (oRaw - outLp[ch])
                            inLp[ch] += lpAlpha * (iRaw - inLp[ch])
                            val oSample = (oRaw - outLp[ch]) + outLp[ch] * outBassGain
                            val iSample = (iRaw - inLp[ch]) + inLp[ch] * inBassGain

                            val mixed = (oSample * outGain + iSample * inGain).toInt().coerceIn(-32768, 32767)
                            mixBuf[bOff] = (mixed and 0xFF).toByte()
                            mixBuf[bOff + 1] = ((mixed shr 8) and 0xFF).toByte()
                        }
                        mixedFrames++
                    }
                    line?.write(mixBuf, 0, frames * 4)
                    if (frames > 0) wroteAnyAudio = true
                }
            } finally {
                outProc.destroy()
                inProc.destroy()
                onComplete(wroteAnyAudio)
            }
        }
    }

    private fun extractUpstreamUrl(url: String): String {
        val marker = "?url="
        val idx = url.indexOf(marker)
        if (url.startsWith("http://127.0.0.1:") && idx >= 0) {
            return java.net.URLDecoder.decode(url.substring(idx + marker.length), "UTF-8")
        }
        return url
    }

    private fun spawnPcmDecoder(url: String, startSec: Double, tempoRatio: Double = 1.0): Process {
        val upstream = extractUpstreamUrl(url)
        val isHttp = upstream.startsWith("http://") || upstream.startsWith("https://")
        val cmd = if (isHttp) {
            mutableListOf(
                DesktopBinaries.ffmpeg, "-v", "error",
                "-i", "pipe:0",
                "-ss", String.format(java.util.Locale.US, "%.2f", startSec),
            )
        } else {
            mutableListOf(
                DesktopBinaries.ffmpeg, "-v", "error",
                "-ss", String.format(java.util.Locale.US, "%.2f", startSec),
                "-i", upstream,
            )
        }
        if (tempoRatio != 1.0 && tempoRatio in 0.5..2.0) {
            cmd.add("-af")
            cmd.add(String.format(java.util.Locale.US, "atempo=%.4f", tempoRatio))
        }
        cmd.addAll(listOf("-ac", "2", "-ar", "44100", "-f", "s16le", "pipe:1"))
        val proc = ProcessBuilder(cmd).start()
        if (isHttp) {
            Thread {
                try {
                    val req = okhttp3.Request.Builder()
                        .url(upstream)
                        .header("User-Agent", "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36")
                        .build()
                    okhttp3.OkHttpClient().newCall(req).execute().use { resp ->
                        resp.body.byteStream().use { input ->
                            proc.outputStream.use { out ->
                                input.copyTo(out)
                            }
                        }
                    }
                } catch (_: Throwable) {
                    runCatching { proc.outputStream.close() }
                }
            }.start()
        }
        return proc
    }
}
