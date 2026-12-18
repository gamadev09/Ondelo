package com.music.ondelo.desktop

import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtSession
import com.music.ondelo.data.Http
import com.music.ondelo.data.model.Song
import com.music.ondelo.ui.player.VocalSeparationController
import com.music.ondelo.ui.player.VocalSeparationUiState
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import okhttp3.Request
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer
import java.security.MessageDigest
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.sin

/**
 * Sing: turns the voice down, the moment it's asked.
 *
 * At first that's by taking away what both sides share, which any song allows but which takes some of the music too.
 * Meanwhile the Open-Unmix model Android uses (`vocals_umxhq_int8.onnx`, MIT) separates the voice properly, from the part
 * being played on, and takes over as soon as it's ahead of the player.
 */
class DesktopVocalSeparation(
    private val player: DesktopAudioPlayer,
) : VocalSeparationController {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val _state = MutableStateFlow<VocalSeparationUiState>(VocalSeparationUiState.Idle)
    override val state: StateFlow<VocalSeparationUiState> = _state.asStateFlow()

    private val cacheRoot = File(System.getProperty("user.home"), ".cache/sonora-desktop")
    private val modelFile = File(cacheRoot, "models/vocals_umxhq_int8.onnx")
    private val stemsRoot = File(cacheRoot, "stems-v3")

    private var job: Job? = null
    private var gain = 0.15f

    init {
        player.onSongStarted = { song ->
            val singing = (_state.value as? VocalSeparationUiState.Active)?.trackId
            if (singing == song.videoId) start(song) else if (singing != null) forget()
        }
    }

    override fun toggle(song: Song) {
        if (_state.value is VocalSeparationUiState.Active) cancel() else start(song)
    }

    override fun setVocalGain(gain: Float) {
        this.gain = gain.coerceIn(0f, 1f)
        val current = _state.value as? VocalSeparationUiState.Active ?: return
        _state.value = current.copy(vocalGain = this.gain)
        player.setVocalGain(this.gain)
    }

    override fun cancel() {
        forget()
        player.stopSinging()
    }

    private fun forget() {
        job?.cancel()
        job = null
        _state.value = VocalSeparationUiState.Idle
    }

    private fun start(song: Song) {
        job?.cancel()
        _state.value = VocalSeparationUiState.Active(song.videoId, gain)
        player.startSinging(gain)
        job = scope.launch {
            try {
                val folder = File(stemsRoot, sha256(song.videoId.toByteArray()))
                val file = File(folder, "stems.wav")
                val finished = File(folder, "finished")
                if (!finished.exists()) {
                    ensureModel()
                    folder.mkdirs()
                    separate(song, file)
                    finished.createNewFile()
                    trim(folder)
                } else {
                    finished.setLastModified(System.currentTimeMillis())
                    player.playStems(song, file)
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Throwable) {
                // The simple way goes on working.
                System.err.println("[Sing] couldn't separate '${song.title}': ${e.message}")
            }
        }
    }

    /** Keeps the songs sung to last. Each takes about 20 MB a minute. */
    private fun trim(keep: File) {
        stemsRoot.listFiles().orEmpty().filter { it != keep }.sortedByDescending { File(it, "finished").lastModified() }.drop(KEPT - 1).forEach { it.deleteRecursively() }
    }

    private suspend fun separate(song: Song, file: File) {
        val mix = decode(song)
        val frames = mix.size / 2
        if (frames == 0) error("no audio")
        // Each part is separated with a little of what's around it, which is then left out: the model is weakest there.
        val part = WINDOW - 2 * MARGIN
        val parts = (frames + part - 1) / part
        val done = BooleanArray(parts)
        val tails = arrayOfNulls<Array<FloatArray>>(parts)
        val options = OrtSession.SessionOptions().apply { setIntraOpNumThreads((Runtime.getRuntime().availableProcessors() / 2).coerceIn(1, 6)) }
        val env = OrtEnvironment.getEnvironment()
        StemFile(file, mix).use { stems ->
            env.createSession(modelFile.absolutePath, options).use { session ->
                var playing = false
                while (true) {
                    currentCoroutineContext().ensureActive()
                    val now = (player.positionMs.value * StemFile.RATE / 1000).toInt().coerceIn(0, frames - 1)
                    val here = now / part
                    val next = (here until parts).firstOrNull { !done[it] } ?: done.indexOfFirst { !it }
                    if (next < 0) break

                    val from = next * part
                    val count = minOf(part, frames - from)
                    val window = Array(2) { side ->
                        FloatArray(WINDOW) { i ->
                            val frame = from - MARGIN + i
                            if (frame in 0 until frames) mix[frame * 2 + side] / 32768f else 0f
                        }
                    }
                    val (left, right) = runUmxChunk(env, session, session.inputNames.first(), window[0], window[1])
                    val voices = arrayOf(left, right)
                    tails[next] = Array(2) { voices[it].copyOfRange(MARGIN + part, MARGIN + part + BLEND) }
                    val voice = Array(2) { voices[it].copyOfRange(MARGIN, MARGIN + count) }
                    // From one part into the next without a step.
                    tails.getOrNull(next - 1)?.let { before ->
                        for (side in 0..1) for (i in 0 until minOf(BLEND, count)) {
                            val share = i.toFloat() / BLEND
                            voice[side][i] = before[side][i] * (1 - share) + voice[side][i] * share
                        }
                    }
                    stems.write(from, voice, mix)
                    done[next] = true

                    if (!playing) {
                        val at = (player.positionMs.value * StemFile.RATE / 1000).toInt().coerceIn(0, frames - 1)
                        val soon = minOf(at + SOON, frames - 1)
                        if (done[at / part] && done[soon / part]) {
                            player.playStems(song, file)
                            playing = true
                        }
                    }
                }
                if (!playing) player.playStems(song, file)
            }
        }
    }

    private fun decode(song: Song): ShortArray {
        val process = ProcessBuilder(
            DesktopBinaries.ffmpeg, "-v", "error", "-nostdin", "-i", player.streamSourceFor(song),
            "-f", "s16le", "-ac", "2", "-ar", StemFile.RATE.toString(), "pipe:1",
        ).redirectError(ProcessBuilder.Redirect.DISCARD).start()
        try {
            val bytes = process.inputStream.use { it.readBytes() }
            return ShortArray(bytes.size / 4 * 2).also { ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN).asShortBuffer().get(it) }
        } finally {
            process.destroyForcibly()
        }
    }

    private fun ensureModel() {
        if (modelFile.length() == MODEL_BYTES && sha256(modelFile.readBytes()) == MODEL_SHA256) return
        modelFile.parentFile.mkdirs()
        val part = File(modelFile.parentFile, "${modelFile.name}.part")
        Http.client.newCall(Request.Builder().url(MODEL_URL).build()).execute().use { response ->
            if (!response.isSuccessful) error("the model answered HTTP ${response.code}")
            part.outputStream().use { response.body.byteStream().copyTo(it) }
        }
        if (sha256(part.readBytes()) != MODEL_SHA256) {
            part.delete()
            error("the model isn't the one expected")
        }
        modelFile.delete()
        part.renameTo(modelFile)
    }

    private fun runUmxChunk(
        env: OrtEnvironment,
        session: OrtSession,
        inputName: String,
        chunkL: FloatArray,
        chunkR: FloatArray,
    ): Pair<FloatArray, FloatArray> {
        val nFft = 4096
        val hop = 1024
        val nBins = nFft / 2 + 1 // 2049
        val len = chunkL.size
        // The model takes exactly this many, so a window is always WINDOW samples.
        val nFrames = MODEL_FRAMES
        val paddedLen = (nFrames - 1) * hop + nFft

        val padL = FloatArray(paddedLen)
        val padR = FloatArray(paddedLen)
        val halfFft = nFft / 2
        for (i in 0 until len) {
            if (i + halfFft < paddedLen) {
                padL[i + halfFft] = chunkL[i]
                padR[i + halfFft] = chunkR[i]
            }
        }

        val hann = DoubleArray(nFft) { 0.5 - 0.5 * cos(2.0 * PI * it / nFft) }
        val magData = FloatArray(2 * nBins * nFrames)
        val reL = Array(nFrames) { DoubleArray(nBins) }
        val imL = Array(nFrames) { DoubleArray(nBins) }
        val reR = Array(nFrames) { DoubleArray(nBins) }
        val imR = Array(nFrames) { DoubleArray(nBins) }

        val fftRe = DoubleArray(nFft)
        val fftIm = DoubleArray(nFft)

        for (t in 0 until nFrames) {
            val off = t * hop
            // Left
            for (i in 0 until nFft) {
                fftRe[i] = padL[off + i] * hann[i]
                fftIm[i] = 0.0
            }
            fft(fftRe, fftIm, false)
            for (f in 0 until nBins) {
                reL[t][f] = fftRe[f]
                imL[t][f] = fftIm[f]
                magData[0 * nBins * nFrames + f * nFrames + t] = hypot(fftRe[f], fftIm[f]).toFloat()
            }
            // Right
            for (i in 0 until nFft) {
                fftRe[i] = padR[off + i] * hann[i]
                fftIm[i] = 0.0
            }
            fft(fftRe, fftIm, false)
            for (f in 0 until nBins) {
                reR[t][f] = fftRe[f]
                imR[t][f] = fftIm[f]
                magData[1 * nBins * nFrames + f * nFrames + t] = hypot(fftRe[f], fftIm[f]).toFloat()
            }
        }

        val shape = longArrayOf(1L, 2L, nBins.toLong(), nFrames.toLong())
        val outMag = OnnxTensor.createTensor(env, FloatBuffer.wrap(magData), shape).use { tensor ->
            session.run(mapOf(inputName to tensor)).use { results ->
                @Suppress("UNCHECKED_CAST")
                val arr = results[0].value as Array<Array<Array<FloatArray>>>
                arr[0]
            }
        }

        val outPadL = DoubleArray(paddedLen)
        val outPadR = DoubleArray(paddedLen)
        val winSum = DoubleArray(paddedLen)

        for (t in 0 until nFrames) {
            val off = t * hop
            // Left ISTFT with Wiener-like ratio mask
            for (f in 0 until nBins) {
                val inMag = magData[0 * nBins * nFrames + f * nFrames + t].toDouble().coerceAtLeast(1e-8)
                val estMag = outMag[0][f][t].toDouble().coerceAtLeast(0.0)
                val ratio = (estMag / inMag).coerceIn(0.0, 1.0)
                fftRe[f] = reL[t][f] * ratio
                fftIm[f] = imL[t][f] * ratio
                if (f in 1 until nBins - 1) {
                    fftRe[nFft - f] = fftRe[f]
                    fftIm[nFft - f] = -fftIm[f]
                }
            }
            fft(fftRe, fftIm, true)
            for (i in 0 until nFft) {
                outPadL[off + i] += fftRe[i] * hann[i]
                winSum[off + i] += hann[i] * hann[i]
            }

            // Right ISTFT
            for (f in 0 until nBins) {
                val inMag = magData[1 * nBins * nFrames + f * nFrames + t].toDouble().coerceAtLeast(1e-8)
                val estMag = outMag[1][f][t].toDouble().coerceAtLeast(0.0)
                val ratio = (estMag / inMag).coerceIn(0.0, 1.0)
                fftRe[f] = reR[t][f] * ratio
                fftIm[f] = imR[t][f] * ratio
                if (f in 1 until nBins - 1) {
                    fftRe[nFft - f] = fftRe[f]
                    fftIm[nFft - f] = -fftIm[f]
                }
            }
            fft(fftRe, fftIm, true)
            for (i in 0 until nFft) {
                outPadR[off + i] += fftRe[i] * hann[i]
            }
        }

        val outL = FloatArray(len)
        val outR = FloatArray(len)
        for (i in 0 until len) {
            val idx = i + halfFft
            if (idx < paddedLen) {
                val w = winSum[idx].coerceAtLeast(1e-8)
                outL[i] = (outPadL[idx] / w).toFloat()
                outR[i] = (outPadR[idx] / w).toFloat()
            }
        }
        return outL to outR
    }

    private fun fft(re: DoubleArray, im: DoubleArray, inverse: Boolean) {
        val n = re.size
        var j = 0
        for (i in 1 until n) {
            var bit = n shr 1
            while (j and bit != 0) {
                j = j xor bit
                bit = bit shr 1
            }
            j = j xor bit
            if (i < j) {
                val tr = re[i]; re[i] = re[j]; re[j] = tr
                val ti = im[i]; im[i] = im[j]; im[j] = ti
            }
        }
        var len = 2
        while (len <= n) {
            val ang = 2.0 * PI / len * if (inverse) 1.0 else -1.0
            val wlenRe = cos(ang)
            val wlenIm = sin(ang)
            var i = 0
            while (i < n) {
                var wRe = 1.0
                var wIm = 0.0
                for (k in 0 until len / 2) {
                    val uRe = re[i + k]
                    val uIm = im[i + k]
                    val vRe = re[i + k + len / 2] * wRe - im[i + k + len / 2] * wIm
                    val vIm = re[i + k + len / 2] * wIm + im[i + k + len / 2] * wRe
                    re[i + k] = uRe + vRe
                    im[i + k] = uIm + vIm
                    re[i + k + len / 2] = uRe - vRe
                    im[i + k + len / 2] = uIm - vIm
                    val nextWRe = wRe * wlenRe - wIm * wlenIm
                    wIm = wRe * wlenIm + wIm * wlenRe
                    wRe = nextWRe
                }
                i += len
            }
            len = len shl 1
        }
        if (inverse) {
            for (i in 0 until n) {
                re[i] /= n
                im[i] /= n
            }
        }
    }

    private fun sha256(bytes: ByteArray): String = MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

    companion object {
        private const val MODEL_FRAMES = 960
        private const val WINDOW = (MODEL_FRAMES - 1) * 1024
        private const val MARGIN = StemFile.RATE
        private const val BLEND = StemFile.RATE / 20
        private const val SOON = StemFile.RATE * 3
        private const val KEPT = 8
        private const val MODEL_URL =
            "https://github.com/kushagrasinghx/BitChord/releases/latest/download/model_vocals_umxhq_int8.onnx"
        private const val MODEL_BYTES = 9_054_206L
        private const val MODEL_SHA256 =
            "a2be987b55a29bc149d3a6ae99b08175d81f85ee292a8ea21f96c3a473bc94cb"
    }
}
