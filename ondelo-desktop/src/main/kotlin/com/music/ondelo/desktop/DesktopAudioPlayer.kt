package com.music.ondelo.desktop

import com.music.ondelo.data.Http
import com.music.ondelo.data.innertube.Innertube
import com.music.ondelo.data.innertube.PlayerClient
import com.music.ondelo.data.innertube.StreamResolver
import com.music.ondelo.data.model.Song
import com.music.ondelo.data.model.durationMillis
import com.music.ondelo.desktop.playback.airplay.DesktopAirPlayController
import com.music.ondelo.desktop.playback.cast.CastLanServer
import com.music.ondelo.desktop.playback.cast.DesktopCastController
import com.music.ondelo.desktop.playback.dlna.DesktopDlnaController
import com.sun.net.httpserver.HttpServer
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.runBlocking
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.Request
import java.io.BufferedReader
import java.io.Closeable
import java.io.File
import java.io.IOException
import java.io.InputStreamReader
import java.io.RandomAccessFile
import java.net.InetSocketAddress
import java.net.StandardProtocolFamily
import java.net.UnixDomainSocketAddress
import java.net.URLDecoder
import java.net.URLEncoder
import java.nio.channels.Channels
import java.nio.channels.SocketChannel
import java.nio.charset.StandardCharsets
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicLong
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cbrt
import kotlin.math.cos
import kotlin.math.roundToInt
import kotlin.math.sin

/**
 * Desktop audio engine backed by `mpv` over a JDK 21 Unix domain IPC socket,
 * paired with a local OkHttp stream proxy (`127.0.0.1`) that serves `StreamResolver`
 * URLs using `:shared`'s exact `Http.client` (same IP family, User-Agent, and cookies
 * as Android's ExoPlayer — instant start, Range seeking, zero 403s, zero yt-dlp delay).
 */
/** The bass of each song, which AutoMix hands from one to the other; flat the rest of the time. */
private const val MIX_FILTER = "@mix:lavfi=[bass=g=0:f=180]"

/** Seconds before the end at which the next mix is planned. */
private const val PLAN_AHEAD = 100.0

/** Initial slice streamed directly so first audio arrives immediately without backpressuring upstream. */
private const val INITIAL_RANGE_CHUNK_BYTES = 128L * 1024L
private const val UPSTREAM_RANGE_CHUNK_BYTES = 512L * 1024L

private val REFUSAL_HTTP_CODES = setOf(403, 404, 410)

private val CONTENT_RANGE_TOTAL = Regex("""bytes\s+\d+-\d+/(\d+)""")

/** Signals that mpv/ffmpeg closed the local proxy socket (normal on seek/skip). */
private class ClientClosedException : RuntimeException()

/** Seconds the next song plays unheard before a mix, to line it up, and those its player needs to start. */
private const val LEAD = 4.0
private const val START_UP = 3.5

private val AUDIO_DEVICE = Regex(""""name":"([^"]*)","description":"([^"]*)"""")

class DesktopAudioPlayer {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val isWindows = System.getProperty("os.name").orEmpty().lowercase().contains("win")
    private val ipcLock = Any()
    private val ipcRequestId = AtomicLong(0)
    private val ipcConnections = HashMap<String, PersistentIpc>()
    private val readyDeferred = CompletableDeferred<Unit>()
    private val lastResolvedUrls = ConcurrentHashMap<String, String>()
    private val headCache = ConcurrentHashMap<String, CachedHead>()
    private val playGeneration = AtomicLong(0)

    private class CachedHead(
        val resolved: DesktopResolvedStream,
        val contentType: String?,
        val totalLen: Long,
        val bytes: ByteArray,
        val atMs: Long,
    )

    @Volatile
    private var loadingTrack = false

    @Volatile
    private var trackEverPlayed = false

    @Volatile
    private var pendingPauseUntilMs = 0L

    @Volatile
    private var recoveryAttempts = 0

    @Volatile
    private var recoveryStartMs = 0L

    @Volatile
    private var failedMixKey: String? = null

    private var prefetchJob: Job? = null

    @Volatile
    private var socketPath = makeIpcPath()
    private var deckCounter = 0

    private class PersistentIpc private constructor(
        private val raf: RandomAccessFile?,
        private val channel: SocketChannel?,
        private val unixReader: BufferedReader?,
        private val unixOut: java.io.OutputStream?,
    ) : Closeable {
        private val readBuf = ByteArray(4096)
        private var bufPos = 0
        private var bufLen = 0

        fun writeLine(line: String) {
            val bytes = "$line\n".toByteArray(StandardCharsets.UTF_8)
            if (raf != null) {
                raf.write(bytes)
            } else {
                unixOut!!.write(bytes)
                unixOut.flush()
            }
        }

        fun readLine(): String? {
            if (unixReader != null) return unixReader.readLine()
            val pipe = raf ?: return null
            val out = java.io.ByteArrayOutputStream(128)
            while (true) {
                if (bufPos >= bufLen) {
                    bufLen = pipe.read(readBuf)
                    bufPos = 0
                    if (bufLen <= 0) {
                        return if (out.size() > 0) out.toString(StandardCharsets.UTF_8) else null
                    }
                }
                while (bufPos < bufLen) {
                    val b = readBuf[bufPos++].toInt()
                    if (b == '\n'.code) {
                        return out.toString(StandardCharsets.UTF_8)
                    }
                    if (b != '\r'.code) {
                        out.write(b)
                    }
                }
            }
        }

        override fun close() {
            runCatching { unixReader?.close() }
            runCatching { unixOut?.close() }
            runCatching { channel?.close() }
            runCatching { raf?.close() }
        }

        companion object {
            fun openWindows(sock: String): PersistentIpc =
                PersistentIpc(RandomAccessFile(sock, "rw"), null, null, null)

            fun openUnix(sock: String): PersistentIpc {
                val addr = UnixDomainSocketAddress.of(sock)
                val ch = SocketChannel.open(StandardProtocolFamily.UNIX)
                ch.connect(addr)
                val reader = BufferedReader(InputStreamReader(Channels.newInputStream(ch), StandardCharsets.UTF_8))
                val out = Channels.newOutputStream(ch)
                return PersistentIpc(null, ch, reader, out)
            }
        }
    }

    private fun makeIpcPath(suffix: String = ""): String =
        if (isWindows) """\\.\pipe\sonora-desktop-mpv-${ProcessHandle.current().pid()}$suffix"""
        else "/tmp/sonora-desktop-mpv-${ProcessHandle.current().pid()}$suffix.sock"

    private fun cleanupIpcPath(path: String) {
        if (!isWindows) runCatching { File(path).delete() }
    }

    private fun isIpcReady(path: String): Boolean {
        if (synchronized(ipcLock) { ipcConnections.containsKey(path) }) return true
        return if (isWindows) runCatching { RandomAccessFile(path, "rw").use { true } }.getOrDefault(false)
        else File(path).exists()
    }
    /** The file or address that's playing, when it's a song as it came. */
    @Volatile
    private var currentSource: String? = null

    private var process: Process? = null
    private var playJob: Job? = null
    private var improveJob: Job? = null
    @Volatile
    private var stemsActive = false
    @Volatile
    private var stemsPlaying = false
    @Volatile
    private var vocalGain = 0.15f
    /** The song has played to its end, and nothing has followed it yet. */
    @Volatile
    private var ended = false
    private var pcmFeederJob: Job? = null
    private var pcmProcess: Process? = null
    private var proxyServer: HttpServer? = null
    @Volatile
    private var proxyPort: Int = 0
    private val mpris = DesktopMprisService(this)
    private val pcmMixer = DesktopPcmMixer()

    private val _currentSong = MutableStateFlow<Song?>(null)
    val currentSong: StateFlow<Song?> = _currentSong.asStateFlow()

    private val _queue = MutableStateFlow<List<Song>>(emptyList())
    val queue: StateFlow<List<Song>> = _queue.asStateFlow()

    private val _queueIndex = MutableStateFlow(0)
    val queueIndex: StateFlow<Int> = _queueIndex.asStateFlow()

    private val _isPlaying = MutableStateFlow(false)
    val isPlaying: StateFlow<Boolean> = _isPlaying.asStateFlow()

    private val _positionMs = MutableStateFlow(0L)
    val positionMs: StateFlow<Long> = _positionMs.asStateFlow()

    /** Exact `System.nanoTime()` when [_positionMs] was last sampled from mpv/feeder. */
    @Volatile
    var positionSampledAtNanos: Long = 0L
        private set

    private val _durationMs = MutableStateFlow(0L)
    val durationMs: StateFlow<Long> = _durationMs.asStateFlow()

    private val _volume = MutableStateFlow(100)
    val volume: StateFlow<Int> = _volume.asStateFlow()

    private val _audioQualityLabel = MutableStateFlow<String?>(null)
    val audioQualityLabel: StateFlow<String?> = _audioQualityLabel.asStateFlow()

    private val _isLossless = MutableStateFlow(false)
    val isLossless: StateFlow<Boolean> = _isLossless.asStateFlow()

    init {
        scope.launch(Dispatchers.IO) {
            try {
                StreamResolver.skipInitialProbe = true
                startStreamProxy()
                startMpv()
                waitForIpc(socketPath, timeoutMs = 5_000L)
            } finally {
                readyDeferred.complete(Unit)
            }
            startPolling()
            mpris.start()
            setupCastDelegates()
        }
        Runtime.getRuntime().addShutdownHook(Thread { release() })
    }

    private suspend fun waitForIpc(path: String, timeoutMs: Long): Boolean {
        var waited = 0L
        while (waited < timeoutMs) {
            if (isIpcReady(path)) return true
            delay(40L)
            waited += 40L
        }
        return isIpcReady(path)
    }

    private suspend fun ensureMpvReady(): Boolean {
        readyDeferred.await()
        if (process?.isAlive == true && isIpcReady(socketPath)) return true
        if (process?.isAlive != true) {
            val oldSock = socketPath
            closeIpc(oldSock)
            cleanupIpcPath(oldSock)
            socketPath = makeIpcPath("-r${++deckCounter}")
            startMpv()
        }
        val ready = waitForIpc(socketPath, timeoutMs = 5_000L)
        if (ready) {
            sendCommand("""{"command":["set_property","volume",${_volume.value}]}""")
            val af = fullAfFilter().replace("\\", "\\\\").replace("\"", "\\\"")
            sendCommand("""{"command":["set_property","af","$af"]}""")
            audioDevice?.let { dev ->
                val escaped = dev.replace("\\", "\\\\").replace("\"", "\\\"")
                sendCommand("""{"command":["set_property","audio-device","$escaped"]}""")
            }
        }
        return ready
    }

    fun streamSourceFor(song: Song): String {
        fileFor(song)?.let { return it.absolutePath }
        val encoded = URLEncoder.encode(song.videoId, "UTF-8")
        return "http://127.0.0.1:$proxyPort/stream?id=$encoded"
    }

    /** [song] on this computer: a file of yours, a download, Offline Vault, or an addon's copy fetched earlier. */
    private fun fileFor(song: Song): File? =
        DesktopLocalStore.downloadedFileFor(song.videoId)
            ?: DesktopLocalStore.vaultFileFor(song.videoId)
            ?: BetterCopies.existing(song)

    /** Says what's playing, as the file itself has it. */
    private fun describe(song: Song, file: File) {
        val format = AudioFormat.of(file)
        if (_currentSong.value?.videoId != song.videoId) return
        _isLossless.value = format?.lossless == true
        _audioQualityLabel.value = format?.label
    }

    /**
     * Finds an addon's better copy of the song that just started and changes over to it, at the same place. Then gets
     * the next song's ready, so that one starts with it.
     */
    private fun improve(song: Song) {
        improveJob?.cancel()
        val next = _queue.value.getOrNull(_queueIndex.value + 1)
        BetterCopies.keepOnly(listOfNotNull(song, next))
        improveJob = scope.launch {
            val file = fileFor(song)
            if (file != null) describe(song, file) else BetterCopies.fetch(song)?.let { changeOver(song, it) }
            if (next != null && fileFor(next) == null) BetterCopies.fetch(next)
            // Let mpv resolve and buffer smoothly first without competing for bandwidth.
            delay(10_000L)
            if (_currentSong.value?.videoId != song.videoId) return@launch
            DesktopLocalStore.cacheSongInVault(song)
        }
    }

    private suspend fun changeOver(song: Song, file: File) {
        val remote = DesktopCastController.isCasting || DesktopAirPlayController.isStreaming || DesktopDlnaController.isStreaming
        // Left for next time when the song is being sung over, mixed into another, or nearly over.
        if (remote || stemsActive || _currentSong.value?.videoId != song.videoId) return
        mixJob?.join()
        if (_durationMs.value - _positionMs.value < 15_000L) return
        val at = parseDoubleData(sendCommand("""{"command":["get_property","time-pos"]}""")) ?: return
        val path = file.absolutePath.replace("\\", "\\\\").replace("\"", "\\\"")
        currentCoroutineContext().ensureActive()
        sendCommand("""{"command":["loadfile","$path","replace",0,{"start":"${String.format(Locale.US, "%.3f", at)}"}]}""")
        currentSource = file.absolutePath
        describe(song, file)
    }

    private fun startStreamProxy() {
        runCatching {
            val server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
            server.executor = Executors.newCachedThreadPool()
            server.createContext("/stream") { exchange ->
                try {
                    val query = exchange.requestURI.rawQuery.orEmpty()
                    val rawId = query.split("&")
                        .firstOrNull { it.startsWith("id=") }
                        ?.removePrefix("id=")
                        ?.trim()
                    val videoId = rawId?.let { URLDecoder.decode(it, "UTF-8") }
                    if (videoId.isNullOrBlank()) {
                        exchange.sendResponseHeaders(400, -1)
                        exchange.close()
                        return@createContext
                    }

                    val localFile = DesktopLocalStore.downloadedFileFor(videoId)
                        ?: DesktopLocalStore.vaultFileFor(videoId)
                        ?: File(videoId).takeIf { it.exists() }
                    if (localFile != null && localFile.isFile) {
                        serveLocalFile(exchange, localFile)
                        return@createContext
                    }

                    val rangeHeader = exchange.requestHeaders.getFirst("Range")
                    val rangeSpec = rangeHeader?.trim()?.removePrefix("bytes=")?.substringBefore(",")?.trim()
                    val dashIdx = rangeSpec?.indexOf('-') ?: -1
                    val reqStart = if (dashIdx > 0) rangeSpec!!.substring(0, dashIdx).trim().toLongOrNull() ?: 0L else 0L
                    val reqEnd = if (dashIdx >= 0) rangeSpec!!.substring(dashIdx + 1).trim().toLongOrNull() else null
                    val isHead = exchange.requestMethod.equals("HEAD", ignoreCase = true)

                    // Fast path: if the opening 128 KB is already in RAM (from prebuffering the next
                    // song or an earlier mpv open/probe request), serve it in <1ms with zero network wait.
                    val cached = headCache[videoId]?.takeIf {
                        System.currentTimeMillis() - it.atMs < 15 * 60 * 1000L && reqStart < it.bytes.size
                    }
                    if (cached != null) {
                        System.err.println("[DesktopAudioPlayer] Proxy HIT headCache for $videoId (reqStart=$reqStart, bytes=${cached.bytes.size})")
                        var currentResolved = cached.resolved
                        lastResolvedUrls[videoId] = currentResolved.url
                        if (_currentSong.value?.videoId == videoId) {
                            val kbps = currentResolved.format.kbps ?: 0
                            val isPremiumYt = currentResolved.sourceLabel == "YouTube Music" && kbps >= 200
                            _isLossless.value = false
                            _audioQualityLabel.value = if (isPremiumYt) "Premium Quality" else null
                        }
                        fun buildUpstreamReq(range: String?): Request {
                            val b = Request.Builder().url(currentResolved.url)
                            val headers = if (currentResolved.sourceLabel == "YouTube Music") {
                                currentResolved.headers.ifEmpty { StreamResolver.mediaHeadersFor(currentResolved.url) }
                            } else {
                                currentResolved.headers
                            }
                            headers.forEach { (k, v) -> b.header(k, v) }
                            range?.let { b.header("Range", it) }
                            return b.build()
                        }
                        val totalLen = cached.totalLen
                        val targetEnd = (reqEnd ?: (totalLen - 1L)).coerceAtMost(totalLen - 1L)
                        val responseLen = (targetEnd - reqStart + 1L).coerceAtLeast(0L)
                        val clientCode = if (rangeHeader != null) 206 else 200
                        cached.contentType?.let { exchange.responseHeaders.add("Content-Type", it) }
                        exchange.responseHeaders.add("Accept-Ranges", "bytes")
                        if (clientCode == 206) {
                            exchange.responseHeaders.add("Content-Range", "bytes $reqStart-$targetEnd/$totalLen")
                        }
                        if (isHead) {
                            exchange.sendResponseHeaders(clientCode, -1)
                            exchange.close()
                            return@createContext
                        }
                        exchange.sendResponseHeaders(clientCode, if (responseLen > 0L) responseLen else 0L)
                        exchange.responseBody.use { output ->
                            fun writeDownstream(src: ByteArray, offset: Int, count: Int) {
                                try {
                                    output.write(src, offset, count)
                                } catch (_: IOException) {
                                    throw ClientClosedException()
                                }
                            }
                            val startOff = reqStart.toInt()
                            val avail = (cached.bytes.size - startOff).coerceAtMost(responseLen.toInt())
                            if (avail > 0) writeDownstream(cached.bytes, startOff, avail)
                            var cursor = reqStart + avail
                            val sliceBuf = ByteArray(UPSTREAM_RANGE_CHUNK_BYTES.toInt())
                            val backoffs = longArrayOf(250L, 500L, 1_000L, 2_000L)
                            while (cursor <= targetEnd) {
                                val chunkSize = minOf(UPSTREAM_RANGE_CHUNK_BYTES, PlayerClient.rangeBytesFor(currentResolved.url))
                                val sliceEnd = minOf(targetEnd, cursor + chunkSize - 1L)
                                val expectedBytes = (sliceEnd - cursor + 1L).toInt()
                                var filled = 0
                                var lastErr: Exception? = null
                                for (attempt in 0..4) {
                                    val beforeFilled = filled
                                    try {
                                        val reqStartByte = cursor + filled
                                        Http.client.newCall(buildUpstreamReq("bytes=$reqStartByte-$sliceEnd")).execute().use { sliceResp ->
                                            if (sliceResp.code in REFUSAL_HTTP_CODES) {
                                                headCache.remove(videoId)
                                                if (currentResolved.sourceLabel == "YouTube Music") {
                                                    StreamResolver.onPlaybackRefused(currentResolved.url, sliceResp.code)
                                                }
                                                val nextResolved = runBlocking { DesktopSourceResolver.resolve(videoId) }
                                                val nextClen = nextResolved.url.toHttpUrlOrNull()?.queryParameter("clen")?.toLongOrNull()
                                                if (nextClen != null && nextClen != totalLen) {
                                                    throw IOException("Stream rendition changed ($totalLen -> $nextClen)")
                                                }
                                                currentResolved = nextResolved
                                                lastResolvedUrls[videoId] = currentResolved.url
                                                throw IOException("HTTP ${sliceResp.code} (re-resolved)")
                                            }
                                            if (sliceResp.code >= 400) throw IOException("HTTP ${sliceResp.code}")
                                            sliceResp.body.byteStream().use { input ->
                                                while (filled < expectedBytes) {
                                                    val n = input.read(sliceBuf, filled, expectedBytes - filled)
                                                    if (n <= 0) break
                                                    filled += n
                                                }
                                            }
                                        }
                                        if (filled >= expectedBytes) break
                                        if (filled == beforeFilled) throw IOException("Empty upstream slice at byte ${cursor + filled}")
                                    } catch (e: IOException) {
                                        if (e.message?.startsWith("Stream rendition changed") == true) throw e
                                        lastErr = e
                                        if (attempt < 4) Thread.sleep(backoffs[attempt])
                                    } catch (e: Exception) {
                                        lastErr = e
                                        if (attempt < 4) Thread.sleep(backoffs[attempt])
                                    }
                                }
                                if (filled > 0) {
                                    writeDownstream(sliceBuf, 0, filled)
                                    cursor += filled
                                }
                                if (filled < expectedBytes) throw lastErr ?: IOException("Failed upstream slice at byte $cursor")
                            }
                        }
                        return@createContext
                    }

                    val t0 = System.currentTimeMillis()
                    var currentResolved = runBlocking { DesktopSourceResolver.resolve(videoId) }
                    lastResolvedUrls[videoId] = currentResolved.url
                    val resolveMs = System.currentTimeMillis() - t0
                    if (_currentSong.value?.videoId == videoId) {
                        val kbps = currentResolved.format.kbps ?: 0
                        val isPremiumYt = currentResolved.sourceLabel == "YouTube Music" && kbps >= 200
                        _isLossless.value = false
                        _audioQualityLabel.value = if (isPremiumYt) "Premium Quality" else null
                    }
                    if (currentResolved.manifest != null) {
                        // A list of pieces is no use to a player that asked for a song.
                        val song = _queue.value.firstOrNull { it.videoId == videoId } ?: Song(videoId, "", "", null)
                        val whole = runBlocking { BetterCopies.fetch(song) }
                        if (whole != null) serveLocalFile(exchange, whole) else exchange.sendResponseHeaders(502, -1)
                        exchange.close()
                        return@createContext
                    }
                    if (reqStart == 0L) {
                        System.err.println("[DesktopAudioPlayer] Proxy resolve($videoId -> ${currentResolved.sourceLabel}, codec=${currentResolved.format.codec}) took ${resolveMs}ms")
                    }

                    fun buildUpstreamReq(range: String?): Request {
                        val b = Request.Builder().url(currentResolved.url)
                        val headers = if (currentResolved.sourceLabel == "YouTube Music") {
                            currentResolved.headers.ifEmpty { StreamResolver.mediaHeadersFor(currentResolved.url) }
                        } else {
                            currentResolved.headers
                        }
                        headers.forEach { (k, v) -> b.header(k, v) }
                        range?.let { b.header("Range", it) }
                        return b.build()
                    }

                    val firstSliceBytes = INITIAL_RANGE_CHUNK_BYTES
                    val firstChunkEnd = if (reqEnd != null) {
                        minOf(reqEnd, reqStart + firstSliceBytes - 1L)
                    } else {
                        reqStart + firstSliceBytes - 1L
                    }

                    // Fetch a small initial range slice so first audio starts quickly without
                    // holding a long-lived TCP socket open against googlevideo.com.
                    val tUp = System.currentTimeMillis()
                    var firstResp = Http.client.newCall(buildUpstreamReq("bytes=$reqStart-$firstChunkEnd")).execute()
                    var initialResolves = 0
                    while (firstResp.code in REFUSAL_HTTP_CODES && initialResolves < 2) {
                        System.err.println("[DesktopAudioPlayer] Proxy firstResp HTTP ${firstResp.code} for $videoId (retry #${initialResolves + 1})")
                        if (currentResolved.sourceLabel == "YouTube Music") {
                            StreamResolver.onPlaybackRefused(currentResolved.url, firstResp.code)
                        }
                        firstResp.close()
                        currentResolved = runBlocking { DesktopSourceResolver.resolve(videoId) }
                        lastResolvedUrls[videoId] = currentResolved.url
                        initialResolves++
                        firstResp = Http.client.newCall(buildUpstreamReq("bytes=$reqStart-$firstChunkEnd")).execute()
                    }
                    if (reqStart == 0L) {
                        System.err.println("[DesktopAudioPlayer] Proxy firstResp($videoId) HTTP ${firstResp.code} in ${System.currentTimeMillis() - tUp}ms")
                    }

                    firstResp.use { resp ->
                        val code = resp.code
                        if (code >= 400) {
                            System.err.println("[DesktopAudioPlayer] Proxy upstream HTTP $code for $videoId")
                        }
                        resp.header("Content-Type")?.let { exchange.responseHeaders.add("Content-Type", it) }
                        exchange.responseHeaders.add("Accept-Ranges", resp.header("Accept-Ranges") ?: "bytes")

                        val totalLen = resp.header("Content-Range")
                            ?.let { CONTENT_RANGE_TOTAL.find(it)?.groupValues?.get(1)?.toLongOrNull() }

                        if (code == 206 && totalLen != null && totalLen > 0L) {
                            val targetEnd = (reqEnd ?: (totalLen - 1L)).coerceAtMost(totalLen - 1L)
                            val responseLen = (targetEnd - reqStart + 1L).coerceAtLeast(0L)
                            val clientCode = if (rangeHeader != null) 206 else 200
                            if (clientCode == 206) {
                                exchange.responseHeaders.add("Content-Range", "bytes $reqStart-$targetEnd/$totalLen")
                            }
                            if (isHead) {
                                exchange.sendResponseHeaders(clientCode, -1)
                                exchange.close()
                                return@createContext
                            }
                            exchange.sendResponseHeaders(clientCode, if (responseLen > 0L) responseLen else 0L)
                            exchange.responseBody.use { output ->
                                val buf = ByteArray(32 * 1024)
                                val sliceBuf = ByteArray(UPSTREAM_RANGE_CHUNK_BYTES.toInt())
                                var cursor = reqStart

                                fun writeDownstream(src: ByteArray, offset: Int, count: Int) {
                                    try {
                                        output.write(src, offset, count)
                                    } catch (_: IOException) {
                                        throw ClientClosedException()
                                    }
                                }

                                // Drain the first 128 KB slice directly for lowest time-to-first-audio,
                                // and remember it when starting at byte 0 so any immediate mpv re-open is instant.
                                val headCapture = if (reqStart == 0L) java.io.ByteArrayOutputStream(INITIAL_RANGE_CHUNK_BYTES.toInt()) else null
                                try {
                                    resp.body.byteStream().use { input ->
                                        while (cursor <= targetEnd) {
                                            val n = input.read(buf)
                                            if (n <= 0) break
                                            val toWrite = minOf(n.toLong(), targetEnd - cursor + 1L).toInt()
                                            headCapture?.write(buf, 0, toWrite)
                                            writeDownstream(buf, 0, toWrite)
                                            cursor += toWrite
                                        }
                                    }
                                    if (headCapture != null && headCapture.size() > 0) {
                                        cacheHead(videoId, currentResolved, resp.header("Content-Type"), totalLen, headCapture.toByteArray())
                                    }
                                } catch (e: ClientClosedException) {
                                    throw e
                                } catch (_: IOException) {
                                    // First slice reset mid-read; the loop below resumes from `cursor`.
                                }

                                // Buffer each subsequent slice in full and close the upstream response
                                // BEFORE writing downstream, so slow drain or pauses never time out upstream.
                                while (cursor <= targetEnd) {
                                    val chunkSize = minOf(UPSTREAM_RANGE_CHUNK_BYTES, PlayerClient.rangeBytesFor(currentResolved.url))
                                    val sliceEnd = minOf(targetEnd, cursor + chunkSize - 1L)
                                    val expectedBytes = (sliceEnd - cursor + 1L).toInt()
                                    var filled = 0
                                    var lastErr: Exception? = null
                                    val backoffs = longArrayOf(250L, 500L, 1_000L, 2_000L)
                                    for (attempt in 0..4) {
                                        val beforeFilled = filled
                                        try {
                                            val reqStartByte = cursor + filled
                                            Http.client.newCall(buildUpstreamReq("bytes=$reqStartByte-$sliceEnd")).execute().use { sliceResp ->
                                                if (sliceResp.code in REFUSAL_HTTP_CODES) {
                                                    if (currentResolved.sourceLabel == "YouTube Music") {
                                                        StreamResolver.onPlaybackRefused(currentResolved.url, sliceResp.code)
                                                    }
                                                    val nextResolved = runBlocking { DesktopSourceResolver.resolve(videoId) }
                                                    val nextClen = nextResolved.url.toHttpUrlOrNull()?.queryParameter("clen")?.toLongOrNull()
                                                    if (nextClen != null && nextClen != totalLen) {
                                                        throw IOException("Stream rendition changed ($totalLen -> $nextClen)")
                                                    }
                                                    currentResolved = nextResolved
                                                    lastResolvedUrls[videoId] = currentResolved.url
                                                    throw IOException("HTTP ${sliceResp.code} (re-resolved)")
                                                }
                                                if (sliceResp.code >= 400) {
                                                    throw IOException("HTTP ${sliceResp.code}")
                                                }
                                                val sliceTotal = sliceResp.header("Content-Range")
                                                    ?.let { CONTENT_RANGE_TOTAL.find(it)?.groupValues?.get(1)?.toLongOrNull() }
                                                if (sliceTotal != null && sliceTotal != totalLen) {
                                                    throw IOException("Stream rendition changed ($totalLen -> $sliceTotal)")
                                                }
                                                sliceResp.body?.byteStream()?.use { input ->
                                                    while (filled < expectedBytes) {
                                                        val n = input.read(sliceBuf, filled, expectedBytes - filled)
                                                        if (n <= 0) break
                                                        filled += n
                                                    }
                                                }
                                            }
                                            if (filled >= expectedBytes) break
                                            if (filled == beforeFilled) {
                                                throw IOException("Empty upstream slice at byte ${cursor + filled}")
                                            }
                                        } catch (e: IOException) {
                                            if (e.message?.startsWith("Stream rendition changed") == true) throw e
                                            lastErr = e
                                            if (attempt < 4) Thread.sleep(backoffs[attempt])
                                        } catch (e: Exception) {
                                            lastErr = e
                                            if (attempt < 4) Thread.sleep(backoffs[attempt])
                                        }
                                    }
                                    if (filled > 0) {
                                        writeDownstream(sliceBuf, 0, filled)
                                        cursor += filled
                                    }
                                    if (filled < expectedBytes) {
                                        throw lastErr ?: IOException("Failed upstream slice at byte $cursor")
                                    }
                                }
                            }
                        } else {
                            // Upstream doesn't support Range (returned 200 or error) — pass through directly.
                            resp.header("Content-Range")?.let { exchange.responseHeaders.add("Content-Range", it) }
                            val len = resp.body?.contentLength() ?: -1L
                            if (isHead) {
                                exchange.sendResponseHeaders(code, -1)
                                exchange.close()
                                return@createContext
                            }
                            exchange.sendResponseHeaders(code, if (len > 0L) len else 0L)
                            resp.body?.byteStream()?.use { input ->
                                exchange.responseBody.use { output ->
                                    val buf = ByteArray(32 * 1024)
                                    while (true) {
                                        val n = input.read(buf)
                                        if (n <= 0) break
                                        try {
                                            output.write(buf, 0, n)
                                        } catch (_: IOException) {
                                            throw ClientClosedException()
                                        }
                                    }
                                }
                            }
                        }
                    }
                } catch (_: ClientClosedException) {
                    runCatching { exchange.close() }
                } catch (e: Exception) {
                    System.err.println("[DesktopAudioPlayer] Proxy error (hasCookie=${!Innertube.cookie.isNullOrBlank()}): ${e.message}")
                    runCatching { exchange.close() }
                }
            }
            server.start()
            proxyServer = server
            proxyPort = server.address.port
        }.onFailure {
            System.err.println("[DesktopAudioPlayer] Failed to start stream proxy: ${it.message}")
        }
    }

    private fun startMpv() {
        runCatching {
            process = launchMpv(socketPath)
        }.onFailure {
            System.err.println("[DesktopAudioPlayer] Failed to start mpv: ${it.message}")
        }
    }

    private fun fullAfFilter(eq: String = DesktopEqualizer.mpvAfFilter()): String =
        if (eq.isBlank()) MIX_FILTER else "$MIX_FILTER,$eq"

    private fun applyEqualizerFilter(eq: String) {
        val af = fullAfFilter(eq).replace("\\", "\\\\").replace("\"", "\\\"")
        scope.launch {
            sendCommand("""{"command":["set_property","af","$af"]}""")
        }
    }

    private fun launchMpv(socket: String, vararg more: String): Process {
        DesktopEqualizer.onChanged = ::applyEqualizerFilter
        cleanupIpcPath(socket)
        return ProcessBuilder(
            DesktopBinaries.mpv,
            "--no-video",
            "--idle=yes",
            "--force-window=no",
            "--load-scripts=no",
            "--title=Ondelo",
            "--audio-client-name=Ondelo",
            "--ytdl=no",
            "--audio-buffer=0.25",
            "--cache=yes",
            "--cache-pause=yes",
            "--cache-pause-initial=no",
            "--cache-pause-wait=0.5",
            "--demuxer-lavf-probesize=32768",
            "--demuxer-lavf-analyzeduration=0.2",
            "--demuxer-readahead-secs=30",
            "--input-ipc-server=$socket",
            "--af=${fullAfFilter()}",
            "--really-quiet",
            // Sonora shows itself in Windows' media controls (WindowsMediaControls), not mpv.
            *(if (isWindows) arrayOf("--media-controls=no") else emptyArray()),
            *more,
        )
            .redirectOutput(ProcessBuilder.Redirect.DISCARD)
            .redirectError(ProcessBuilder.Redirect.DISCARD)
            .start()
    }

    private fun closeIpc(sock: String) {
        synchronized(ipcLock) {
            ipcConnections.remove(sock)?.close()
        }
    }

    private fun openIpcLocked(sock: String): PersistentIpc {
        if (isWindows) {
            var lastErr: Throwable? = null
            for (attempt in 0 until 8) {
                val res = runCatching { PersistentIpc.openWindows(sock) }
                if (res.isSuccess) return res.getOrThrow()
                lastErr = res.exceptionOrNull()
                if (attempt < 7) Thread.sleep(25L)
            }
            throw IOException(lastErr?.message ?: "Failed to open Windows IPC pipe $sock", lastErr)
        }
        return PersistentIpc.openUnix(sock)
    }

    private fun injectRequestId(json: String, reqId: Long): String {
        val trimmed = json.trimEnd()
        return if (trimmed.endsWith("}")) {
            trimmed.dropLast(1) + ""","request_id":$reqId}"""
        } else {
            trimmed
        }
    }

    private fun sendCommand(json: String): String? = sendCommandTo(socketPath, json)

    private fun sendCommandTo(sock: String, json: String): String? {
        val reqId = ipcRequestId.incrementAndGet()
        val payload = injectRequestId(json, reqId)
        val marker = "\"request_id\":$reqId"
        return synchronized(ipcLock) {
            var lastErr: Throwable? = null
            for (attempt in 0 until 2) {
                val conn = ipcConnections[sock] ?: try {
                    openIpcLocked(sock).also { ipcConnections[sock] = it }
                } catch (e: Throwable) {
                    lastErr = e
                    continue
                }
                try {
                    conn.writeLine(payload)
                    var guard = 0
                    while (guard++ < 64) {
                        val line = conn.readLine() ?: throw IOException("IPC EOF")
                        if (line.contains(marker)) return@synchronized line
                    }
                    return@synchronized null
                } catch (e: Throwable) {
                    lastErr = e
                    ipcConnections.remove(sock)?.close()
                }
            }
            if (json.contains("loadfile")) {
                System.err.println("[DesktopAudioPlayer] IPC failed for $sock: ${lastErr?.message}")
            }
            null
        }
    }

    private fun startPolling() {
        scope.launch {
            while (isActive) {
                delay(if (_isPlaying.value) 100L else 400L)
                if (_currentSong.value == null) continue
                if (DesktopCastController.isCasting || DesktopAirPlayController.isStreaming || DesktopDlnaController.isStreaming) {
                    continue
                }
                val gen = playGeneration.get()
                if (process?.isAlive != true && _isPlaying.value && !ended && mixJob?.isActive != true && playJob?.isActive != true) {
                    recoverPlayback(gen)
                    continue
                }
                val posResp = sendCommand("""{"command":["get_property","time-pos"]}""")
                val sampledAt = System.nanoTime()
                val durResp = sendCommand("""{"command":["get_property","duration"]}""")
                val pauseResp = sendCommand("""{"command":["get_property","pause"]}""")
                if (playGeneration.get() != gen) continue

                val posSec = parseDoubleData(posResp)
                val durSec = parseDoubleData(durResp)
                posSec?.let {
                    positionSampledAtNanos = sampledAt
                    _positionMs.value = (it * 1000).toLong().coerceAtLeast(0L)
                }
                durSec?.let { _durationMs.value = (it * 1000).toLong().coerceAtLeast(0L) }

                val dur = _durationMs.value
                val pos = _positionMs.value
                if (pos > 50L) {
                    loadingTrack = false
                    trackEverPlayed = true
                    if (recoveryAttempts > 0 && pos >= recoveryStartMs + 2_000L) {
                        recoveryAttempts = 0
                    }
                }
                if (!loadingTrack && System.currentTimeMillis() >= pendingPauseUntilMs) {
                    parseBooleanData(pauseResp)?.let { paused -> _isPlaying.value = !paused }
                }

                // mpv goes idle when a song ends or when the stream drops unexpectedly.
                if (!ended && mixJob?.isActive != true && playJob?.isActive != true &&
                    (posSec == null || (dur > 0L && dur - pos < 5_000L))
                ) {
                    val isIdle = parseBooleanData(sendCommand("""{"command":["get_property","idle-active"]}""")) == true
                    if (isIdle && playGeneration.get() == gen) {
                        val normalEnd = trackEverPlayed && dur > 0L && (
                            dur - pos < 5_000L || (pos > 5_000L && pos >= (dur * 0.96).toLong())
                        )
                        if (normalEnd) {
                            ended = true
                            _isPlaying.value = false
                            next()
                            continue
                        } else if (_isPlaying.value) {
                            if (recoveryAttempts < 3) {
                                recoverPlayback(gen)
                            } else {
                                System.err.println("[DesktopAudioPlayer] Giving up recovery after $recoveryAttempts attempts")
                                ended = true
                                _isPlaying.value = false
                            }
                            continue
                        }
                    }
                }
                if (autoMixEnabled && _isPlaying.value && dur > 20_000L) considerMix(pos / 1000.0, dur / 1000.0)
            }
        }
    }

    private suspend fun recoverPlayback(gen: Long) {
        val song = _currentSong.value ?: return
        if (playGeneration.get() != gen) return
        recoveryAttempts++
        val resumeMs = _positionMs.value
        recoveryStartMs = resumeMs
        loadingTrack = true
        pendingPauseUntilMs = System.currentTimeMillis() + 2_000L
        System.err.println("[DesktopAudioPlayer] Recovering playback for ${song.videoId} at ${resumeMs}ms (attempt $recoveryAttempts)")
        headCache.remove(song.videoId)
        lastResolvedUrls.remove(song.videoId)?.let { url ->
            StreamResolver.onPlaybackRefused(url, 403)
        }
        delay(500L * recoveryAttempts)
        if (playGeneration.get() != gen || _currentSong.value?.videoId != song.videoId) return
        if (!ensureMpvReady()) return
        if (playGeneration.get() != gen) return
        val target = streamSourceFor(song)
        val escapedTarget = target.replace("\\", "\\\\").replace("\"", "\\\"")
        val startSec = String.format(Locale.US, "%.3f", (resumeMs / 1000.0).coerceAtLeast(0.0))
        currentSource = target
        sendCommand("""{"command":["loadfile","$escapedTarget","replace",0,{"start":"$startSec"}]}""")
        sendCommand("""{"command":["set_property","pause",false]}""")
    }

    fun play(song: Song, newQueue: List<Song> = listOf(song), index: Int = 0) {
        val gen = playGeneration.incrementAndGet()
        _queue.value = newQueue
        val safeIdx = index.coerceIn(0, (newQueue.size - 1).coerceAtLeast(0))
        _queueIndex.value = safeIdx
        _currentSong.value = song
        _audioQualityLabel.value = null
        _isLossless.value = false
        positionSampledAtNanos = System.nanoTime()
        _positionMs.value = 0L
        _durationMs.value = song.durationMillis().coerceAtLeast(0L)
        _isPlaying.value = true
        loadingTrack = true
        trackEverPlayed = false
        recoveryAttempts = 0
        recoveryStartMs = 0L
        failedMixKey = null
        pendingPauseUntilMs = System.currentTimeMillis() + 1_500L

        if (autoPlayEnabled && safeIdx + 1 !in newQueue.indices) {
            onAutoPlayRequest?.invoke(song, false)
        }

        val sang = stemsActive
        stemsActive = false
        stemsPlaying = false
        ended = false
        onSongStarted?.invoke(song)
        // Start resolving the stream URL immediately in parallel with mpv IPC / endMix.
        if (!song.isLocalFile && fileFor(song) == null) {
            scope.launch { runCatching { DesktopSourceResolver.resolve(song.videoId) } }
        }
        improve(song)
        playJob?.cancel()
        prefetchJob?.cancel()
        mixJob?.cancel()
        playJob = scope.launch {
            endMix()
            if (DesktopCastController.isCasting) {
                // The device connected to already: looking for it on the network again held up every song by seconds.
                val castHost = DesktopCastController.connectedDevice?.host
                val directUrl = runCatching { StreamResolver.resolve(song.videoId) }.getOrNull()
                val streamUrl = directUrl ?: lanStreamUrlFor(song, castHost)
                if (streamUrl != null) {
                    val mime = castContentType(song, directUrl)
                    DesktopCastController.loadMedia(
                        DesktopCastController.MediaItem(
                            streamUrl = streamUrl,
                            title = song.title,
                            artist = song.artist,
                            artworkUrl = song.thumbnailUrl,
                            contentType = mime,
                            startPositionSec = 0.0,
                        ),
                    )
                }
            } else if (DesktopAirPlayController.isStreaming || DesktopDlnaController.isStreaming) {
                if (DesktopAirPlayController.isStreaming) {
                    DesktopAirPlayController.flushAudio()
                    DesktopAirPlayController.onTrackChanged(song.toAirPlayMeta(0L))
                }
                if (DesktopDlnaController.isStreaming) {
                    DesktopDlnaController.flush()
                    DesktopDlnaController.onTrackChanged(song.toDlnaMeta(0L))
                }
                startPcmFeeder(song, startSec = 0.0)
            } else {
                val tPlay = System.currentTimeMillis()
                ensureMpvReady()
                if (playGeneration.get() != gen) return@launch
                val target = streamSourceFor(song)
                val escapedTarget = target.replace("\\", "\\\\").replace("\"", "\\\"")
                val escapedTitle = song.title.replace("\\", "\\\\").replace("\"", "\\\"")
                val escapedArtist = song.artist.replace("\\", "\\\\").replace("\"", "\\\"")
                val mediaTitle = if (escapedArtist.isNotBlank()) "$escapedTitle - $escapedArtist" else escapedTitle
                currentSource = target
                val loadReply = sendCommand("""{"command":["loadfile","$escapedTarget","replace"]}""")
                if (loadReply == null && ensureMpvReady() && playGeneration.get() == gen) {
                    sendCommand("""{"command":["loadfile","$escapedTarget","replace"]}""")
                }
                sendCommand("""{"command":["set_property","pause",false]}""")
                sendCommand("""{"command":["set_property","force-media-title","$mediaTitle"]}""")
                if (sang && !stemsActive) resetFilters()
                System.err.println("[DesktopAudioPlayer] loadfile sent for '${song.title}' (${song.videoId}) in ${System.currentTimeMillis() - tPlay}ms (target=${if (target.startsWith("http")) "proxy" else "local"})")

                // Wait until mpv actually starts playing before prefetching so prefetch never
                // queues ahead of the current song in StreamResolver.extractionGate.
                var waitedMs = 0L
                while (waitedMs < 10_000L && playGeneration.get() == gen) {
                    if (parseDoubleData(sendCommand("""{"command":["get_property","time-pos"]}""")) != null) {
                        System.err.println("[DesktopAudioPlayer] FIRST AUDIO '${song.title}' in ${System.currentTimeMillis() - tPlay}ms")
                        break
                    }
                    delay(100L)
                    waitedMs += 100L
                }
            }

            if (playGeneration.get() == gen) prefetchAfter(safeIdx)
        }
    }

    /** Resolves and prebuffers the next song's opening 128 KB in RAM so skipping/advancing is instant. */
    private fun prefetchAfter(index: Int) {
        prefetchJob?.cancel()
        val nextSong = _queue.value.getOrNull(index + 1) ?: return
        if (nextSong.videoId.startsWith("local:") ||
            DesktopLocalStore.isDownloaded(nextSong.videoId) ||
            DesktopLocalStore.vaultFileFor(nextSong.videoId) != null ||
            headCache.containsKey(nextSong.videoId)
        ) {
            return
        }
        prefetchJob = scope.launch {
            runCatching {
                val resolved = DesktopSourceResolver.resolve(nextSong.videoId)
                if (resolved.manifest != null) return@runCatching
                val reqBuilder = Request.Builder().url(resolved.url)
                val headers = if (resolved.sourceLabel == "YouTube Music") {
                    resolved.headers.ifEmpty { StreamResolver.mediaHeadersFor(resolved.url) }
                } else {
                    resolved.headers
                }
                headers.forEach { (k, v) -> reqBuilder.header(k, v) }
                reqBuilder.header("Range", "bytes=0-${INITIAL_RANGE_CHUNK_BYTES - 1L}")
                Http.client.newCall(reqBuilder.build()).execute().use { resp ->
                    if (resp.code == 206) {
                        val totalLen = resp.header("Content-Range")
                            ?.let { CONTENT_RANGE_TOTAL.find(it)?.groupValues?.get(1)?.toLongOrNull() }
                            ?: return@use
                        val bytes = resp.body.bytes()
                        if (bytes.isNotEmpty()) {
                            cacheHead(nextSong.videoId, resolved, resp.header("Content-Type"), totalLen, bytes)
                        }
                    }
                }
            }
        }
    }

    private fun cacheHead(videoId: String, resolved: DesktopResolvedStream, contentType: String?, totalLen: Long, bytes: ByteArray) {
        if (headCache.size >= 6) {
            headCache.entries.minByOrNull { it.value.atMs }?.key?.let { headCache.remove(it) }
        }
        headCache[videoId] = CachedHead(resolved, contentType, totalLen, bytes, System.currentTimeMillis())
    }

    fun togglePlayPause() {
        if (ended) {
            _currentSong.value?.let { play(it, _queue.value, _queueIndex.value) }
            return
        }
        pendingPauseUntilMs = System.currentTimeMillis() + 1_000L
        val nextPaused = _isPlaying.value
        _isPlaying.value = !nextPaused
        if (DesktopCastController.isCasting) {
            if (nextPaused) DesktopCastController.pause() else DesktopCastController.play()
            return
        }
        if (DesktopAirPlayController.isStreaming || DesktopDlnaController.isStreaming) {
            if (nextPaused) {
                if (DesktopAirPlayController.isStreaming) DesktopAirPlayController.flushAudio()
                if (DesktopDlnaController.isStreaming) DesktopDlnaController.flush()
            }
            return
        }
        scope.launch {
            sendCommand("""{"command":["set_property","pause",$nextPaused]}""")
            otherDeck?.takeIf { it.sounding }?.let { sendCommandTo(it.socket, """{"command":["set_property","pause",$nextPaused]}""") }
        }
    }

    fun seekTo(fraction: Float) {
        val dur = _durationMs.value
        if (dur <= 0L) return
        val targetSec = (dur * fraction.coerceIn(0f, 1f)) / 1000.0
        positionSampledAtNanos = System.nanoTime()
        _positionMs.value = (targetSec * 1000).toLong()
        if (DesktopCastController.isCasting) {
            DesktopCastController.seek(targetSec)
            return
        }
        if (DesktopAirPlayController.isStreaming || DesktopDlnaController.isStreaming) {
            if (DesktopAirPlayController.isStreaming) {
                DesktopAirPlayController.flushAudio()
                DesktopAirPlayController.onProgressTick(_positionMs.value, dur)
            }
            if (DesktopDlnaController.isStreaming) DesktopDlnaController.flush()
            _currentSong.value?.let { startPcmFeeder(it, startSec = targetSec) }
            return
        }
        mixJob?.cancel()
        scope.launch {
            endMix()
            sendCommand("""{"command":["seek",$targetSec,"absolute"]}""")
        }
    }

    fun appendToQueue(songs: List<Song>) {
        if (songs.isEmpty()) return
        val existingIds = _queue.value.map { it.videoId }.toSet()
        val filtered = songs.filter { it.videoId !in existingIds }
        if (filtered.isNotEmpty()) {
            _queue.value = _queue.value + filtered
        }
    }

    fun playNext(song: Song) {
        val current = _queue.value
        if (current.isEmpty()) {
            play(song)
            return
        }
        val insertIdx = (_queueIndex.value + 1).coerceIn(0, current.size)
        val updated = current.toMutableList().apply { add(insertIdx, song) }
        _queue.value = updated
    }

    fun removeFromQueue(index: Int) {
        val list = _queue.value
        val current = _queueIndex.value
        if (index !in list.indices || index == current) return
        _queue.value = list.filterIndexed { i, _ -> i != index }
        if (index < current) _queueIndex.value = current - 1
    }

    /** Moves a song that hasn't played yet, within the part of the queue still to come. */
    fun moveInQueue(from: Int, to: Int) {
        val upNext = _queueIndex.value + 1.._queue.value.lastIndex
        if (from !in upNext || to !in upNext || from == to) return
        _queue.value = _queue.value.toMutableList().apply { add(to, removeAt(from)) }
    }

    fun clearUpNext() {
        _queue.value = _queue.value.take(_queueIndex.value + 1)
    }

    fun next() {
        val q = _queue.value
        if (q.isEmpty()) return
        val curIdx = _queueIndex.value
        if (repeatSongEnabled && curIdx in q.indices) {
            play(q[curIdx], q, curIdx)
            return
        }
        val nextIdx = when {
            shuffleEnabled && q.size > 1 -> shuffledNext(q, curIdx)
            curIdx + 1 in q.indices -> curIdx + 1
            repeatListEnabled -> 0
            else -> {
                if (autoPlayEnabled && curIdx in q.indices) {
                    onAutoPlayRequest?.invoke(q[curIdx], true)
                }
                return
            }
        }
        play(q[nextIdx], q, nextIdx)
    }

    /** Which song a shuffled queue goes on with: the same answer each time, so it can be got ready. */
    private fun shuffledNext(q: List<Song>, curIdx: Int): Int {
        val here = q[curIdx].videoId to curIdx
        shuffledPick?.let { (from, id) -> if (from == here) q.indexOfFirst { it.videoId == id }.takeIf { it >= 0 && it != curIdx }?.let { return it } }
        return (q.indices - curIdx).random().also { shuffledPick = here to q[it].videoId }
    }

    private var shuffledPick: Pair<Pair<String, Int>, String>? = null

    fun previous() {
        val q = _queue.value
        if (q.isEmpty()) return
        val curIdx = _queueIndex.value
        val prevIdx = when {
            curIdx - 1 in q.indices -> curIdx - 1
            repeatListEnabled -> q.lastIndex
            else -> return
        }
        play(q[prevIdx], q, prevIdx)
    }

    fun setVolume(percent: Int) {
        val clamped = percent.coerceIn(0, 100)
        _volume.value = clamped
        if (DesktopCastController.isCasting) {
            DesktopCastController.setVolume(clamped / 100f)
            return
        }
        if (DesktopAirPlayController.isStreaming) {
            DesktopAirPlayController.setVolume(clamped / 100f)
            return
        }
        if (DesktopDlnaController.isStreaming) {
            DesktopDlnaController.setVolume(clamped / 100f)
            return
        }
        // A mix sets both songs' volume from this many times a second.
        if (otherDeck?.sounding == true) return
        scope.launch {
            sendCommand("""{"command":["set_property","volume",$clamped]}""")
        }
    }

    /** mpv's own outputs, by the names [setAudioDevice] takes: "auto" first, then each device once. */
    suspend fun audioDevices(): List<Pair<String, String>> = withContext(Dispatchers.IO) {
        val reply = sendCommand("""{"command":["get_property","audio-device-list"]}""").orEmpty()
        val api = if (isWindows) "wasapi/" else if (System.getProperty("os.name").startsWith("Mac")) "coreaudio/" else ""
        AUDIO_DEVICE.findAll(reply).map { it.groupValues[1] to it.groupValues[2] }
            .filter { (name, _) -> '/' in name && name.startsWith(api) }
            .distinctBy { it.second }
            .toList()
    }

    fun setAudioDevice(deviceName: String) {
        disconnectNetworkOutput(resumeLocal = true)
        scope.launch {
            endMix()
            audioDevice = deviceName
            val escaped = deviceName.replace("\\", "\\\\").replace("\"", "\\\"")
            sendCommand("""{"command":["set_property","audio-device","$escaped"]}""")
        }
    }

    fun disconnectNetworkOutput(resumeLocal: Boolean = true) {
        scope.launch {
            sendCommand("""{"command":["set_property","mute",false]}""")
        }
        val wasRemote = DesktopAirPlayController.isStreaming ||
            DesktopAirPlayController.state.value.connecting ||
            DesktopDlnaController.isStreaming ||
            DesktopDlnaController.state.value.connecting ||
            DesktopCastController.isCasting ||
            DesktopCastController.state.value.connecting
        stopPcmFeeder()
        DesktopAirPlayController.disconnect()
        DesktopDlnaController.disconnect()
        DesktopCastController.disconnect()
        if (resumeLocal && wasRemote) {
            val song = _currentSong.value ?: return
            val posSec = (_positionMs.value / 1000.0).coerceAtLeast(0.0)
            scope.launch {
                val src = streamSourceFor(song).replace("\\", "\\\\").replace("\"", "\\\"")
                currentSource = streamSourceFor(song)
                sendCommand("""{"command":["loadfile","$src","replace",0,{"start":"$posSec"}]}""")
                sendCommand("""{"command":["set_property","pause",${!_isPlaying.value}]}""")
            }
        }
    }

    fun castToNetworkDevice(device: NetworkOutputDevice) {
        mixJob?.cancel()
        scope.launch {
            endMix()
            // Pause and mute local mpv immediately so audio never leaks out of the computer.
            sendCommand("""{"command":["set_property","pause",true]}""")
            sendCommand("""{"command":["set_property","mute",true]}""")
            stopPcmFeeder()
            when (device.protocol) {
                "AirPlay" -> {
                    DesktopDlnaController.disconnect()
                    DesktopCastController.disconnect()
                    val apDev = device.airPlayDevice ?: return@launch
                    DesktopAirPlayController.connect(apDev)
                }
                "DLNA" -> {
                    DesktopAirPlayController.disconnect()
                    DesktopCastController.disconnect()
                    val dlnaDev = device.dlnaDevice ?: return@launch
                    DesktopDlnaController.connect(dlnaDev)
                }
                "Cast" -> {
                    DesktopAirPlayController.disconnect()
                    DesktopDlnaController.disconnect()
                    val castDev = device.castDevice ?: return@launch
                    val song = _currentSong.value
                    val media = song?.let {
                        val directUrl = runCatching { StreamResolver.resolve(it.videoId) }.getOrNull()
                        val url = directUrl ?: lanStreamUrlFor(it, castDev.host) ?: return@let null
                        val mime = castContentType(it, directUrl)
                        DesktopCastController.MediaItem(
                            streamUrl = url,
                            title = it.title,
                            artist = it.artist,
                            artworkUrl = it.thumbnailUrl,
                            contentType = mime,
                            startPositionSec = (_positionMs.value / 1000.0).coerceAtLeast(0.0),
                        )
                    }
                    DesktopCastController.connectAndLoad(castDev, media)
                }
            }
        }
    }

    /** Called with each song as it starts, also when it's the same one again. */
    var onSongStarted: ((Song) -> Unit)? = null

    /** Turns the voice down at once, by taking away what both sides share, until [playStems] does it properly. */
    fun startSinging(gain: Float) {
        vocalGain = gain
        stemsActive = true
        mixJob?.cancel()
        scope.launch {
            endMix()
            dampVocals(gain)
        }
    }

    private fun resetFilters() {
        sendCommand("""{"command":["af","set","$MIX_FILTER"]}""")
    }

    private fun dampVocals(gain: Float) {
        val share = String.format(Locale.US, "%.3f", (1f - gain).coerceIn(0f, 1f) * 0.85f)
        sendCommand("""{"command":["af","set","lavfi=[pan=stereo|c0=c0-$share*c1|c1=c1-$share*c0]"]}""")
    }

    /** Goes on with [song] from a [StemFile], at the same place. */
    suspend fun playStems(song: Song, file: File) {
        // No place yet while the song is still starting.
        var at = parseDoubleData(sendCommand("""{"command":["get_property","time-pos"]}"""))
        while (at == null) {
            delay(200L)
            at = parseDoubleData(sendCommand("""{"command":["get_property","time-pos"]}"""))
        }
        currentCoroutineContext().ensureActive()
        if (!stemsActive || _currentSong.value?.videoId != song.videoId) return
        val gain = String.format(Locale.US, "%.3f", vocalGain)
        val graph = "[in]asplit[a][b];[a]pan=stereo|c0=c0|c1=c1[music];[b]pan=stereo|c0=c2|c1=c3,volume=$gain[voice];[music][voice]amix=inputs=2:normalize=0[out]"
        val path = file.absolutePath.replace("\\", "\\\\").replace("\"", "\\\"")
        resetFilters()
        // Read only just ahead: further on, the file may not be ready yet.
        sendCommand(
            """{"command":["loadfile","$path","replace",0,{"start":"${String.format(Locale.US, "%.3f", at)}","cache":"no",""" +
                """"demuxer-readahead-secs":"0.5","af":"@sing:lavfi=graph=%${graph.length}%$graph"}]}""",
        )
        stemsPlaying = true
        _isLossless.value = false
        _audioQualityLabel.value = null
    }

    fun setVocalGain(gain: Float) {
        vocalGain = gain
        scope.launch {
            if (stemsPlaying) sendCommand("""{"command":["af-command","sing","volume","${String.format(Locale.US, "%.3f", gain)}","volume"]}""") else dampVocals(gain)
        }
    }

    /** Back to the song as it was. */
    fun stopSinging() {
        val reload = stemsPlaying
        stemsActive = false
        stemsPlaying = false
        scope.launch {
            resetFilters()
            if (!reload) return@launch
            val song = _currentSong.value ?: return@launch
            val at = parseDoubleData(sendCommand("""{"command":["get_property","time-pos"]}""")) ?: return@launch
            val source = streamSourceFor(song).replace("\\", "\\\\").replace("\"", "\\\"")
            sendCommand("""{"command":["loadfile","$source","replace",0,{"start":"${String.format(Locale.US, "%.3f", at)}"}]}""")
            improve(song)
        }
    }

    @Volatile
    private var autoMixEnabled: Boolean = false

    @Volatile
    private var audioDevice: String? = null

    /** A plan and what it was made for. */
    private class ReadyMix(val key: String, val song: Song, val source: String, val plan: AutoMixPlan)

    /** The second player: the next song before a mix, the last one during it. */
    private class OtherDeck(val process: Process, val socket: String) {
        /** Both songs can be heard. */
        @Volatile var sounding = false
    }

    @Volatile private var readyMix: ReadyMix? = null
    @Volatile private var planningKey: String? = null
    private var planJob: Job? = null
    @Volatile private var mixJob: Job? = null
    @Volatile private var otherDeck: OtherDeck? = null

    private val _upcomingMixPlan = MutableStateFlow<AutoMixPlan?>(null)
    val upcomingMixPlan: StateFlow<AutoMixPlan?> = _upcomingMixPlan.asStateFlow()

    private val _activeMixPlan = MutableStateFlow<AutoMixPlan?>(null)
    val activeMixPlan: StateFlow<AutoMixPlan?> = _activeMixPlan.asStateFlow()

    @Volatile
    private var repeatSongEnabled: Boolean = false

    @Volatile
    private var repeatListEnabled: Boolean = false

    @Volatile
    private var shuffleEnabled: Boolean = false

    @Volatile
    private var autoPlayEnabled: Boolean = true

    var onAutoPlayRequest: ((Song, Boolean) -> Unit)? = null

    fun setAutoMix(enabled: Boolean) {
        autoMixEnabled = enabled
        if (!enabled) {
            planJob?.cancel()
            planningKey = null
            readyMix = null
            _upcomingMixPlan.value = null
        }
    }

    /** The song that follows by itself, if it's known yet. */
    private fun upcomingIndex(): Int? {
        val q = _queue.value
        val curIdx = _queueIndex.value
        return when {
            curIdx !in q.indices -> null
            repeatSongEnabled -> curIdx
            shuffleEnabled && q.size > 1 -> shuffledNext(q, curIdx)
            curIdx + 1 in q.indices -> curIdx + 1
            repeatListEnabled -> 0
            else -> null
        }
    }

    /** Plans the mix well before the end, and starts it when it's time. */
    private fun considerMix(position: Double, length: Double) {
        if (mixJob?.isActive == true) return
        val remaining = length - position
        if (remaining > PLAN_AHEAD) return
        val song = _currentSong.value ?: return
        val next = upcomingIndex()?.let { _queue.value.getOrNull(it) } ?: return
        val outSource = currentSource ?: return
        val inSource = streamSourceFor(next)
        val key = "${song.videoId} $outSource ${next.videoId}"
        if (failedMixKey == key) return
        val ready = readyMix?.takeIf { it.key == key }
        if (ready == null && planningKey != key) {
            planJob?.cancel()
            planningKey = key
            _upcomingMixPlan.value = null
            planJob = scope.launch {
                val plan = DesktopAutoMixEngine.plan(outSource, length, inSource)
                ensureActive()
                readyMix = ReadyMix(key, next, inSource, plan)
                _upcomingMixPlan.value = plan
            }
        }
        var mix = ready ?: ReadyMix(key, next, inSource, DesktopAutoMixEngine.fade(length)).takeIf { remaining < 11 } ?: return
        // The song being sung over has no bass of its own to hand over, and after a jump it may be too late for the beat.
        if (mix.plan.isBeatmatched && (stemsActive || mix.plan.outStart < position + 1.5)) {
            mix = ReadyMix(key, mix.song, mix.source, DesktopAutoMixEngine.fade(length, mix.plan.inStart))
        }
        if (position < mix.plan.outStart - LEAD - START_UP) return
        val late = position + 1.5 - mix.plan.outStart
        if (late > 0) {
            val left = mix.plan.seconds - late
            // Nothing worth fading: it plays out and the next one follows.
            if (left < 1) return
            mix = ReadyMix(key, mix.song, mix.source, mix.plan.copy(outStart = position + 1.5, seconds = left))
        }
        mixJob = scope.launch { performMix(mix) }
    }

    /**
     * Starts the next song silently in a second player, a little before it's due, and steers it until its beats fall on
     * the ones playing. Then one fades into the other, the bass changing hands in the middle, and the new song eases
     * back to its own speed.
     */
    private suspend fun performMix(mix: ReadyMix) = coroutineScope {
        val plan = mix.plan
        val outSocket = socketPath
        val inSocket = makeIpcPath("-${++deckCounter}")
        val options = listOfNotNull("--pause=yes", "--volume=0", audioDevice?.let { "--audio-device=$it" })
        val deck = OtherDeck(launchMpv(inSocket, *options.toTypedArray()), inSocket)
        otherDeck = deck

        fun out(json: String) = sendCommandTo(outSocket, json)
        fun into(json: String) = sendCommandTo(inSocket, json)
        fun place(socket: String) = parseDoubleData(sendCommandTo(socket, """{"command":["get_property","audio-pts"]}"""))
        fun number(value: Double) = String.format(Locale.US, "%.5f", value)
        fun speed(value: Double) = into("""{"command":["set_property","speed",${number(value)}]}""")
        suspend fun giveUp() {
            println("[AutoMix] The next song wasn't ready in time")
            failedMixKey = mix.key
            readyMix = null
            planningKey = null
            _upcomingMixPlan.value = null
            endMix(stopping = false)
        }

        var waited = 0
        while (!isIpcReady(inSocket)) {
            delay(40L)
            waited += 40
            if (waited > 3_000) return@coroutineScope giveUp()
        }
        var now = place(outSocket) ?: return@coroutineScope giveUp()
        // It starts this much early, or as early as there is song before its place.
        val lead = minOf(LEAD, plan.inStart / plan.rate, plan.outStart - now - 0.8).coerceAtLeast(0.0)
        val source = mix.source.replace("\\", "\\\\").replace("\"", "\\\"")
        val title = "${mix.song.title} - ${mix.song.artist}".replace("\\", "\\\\").replace("\"", "\\\"")
        into("""{"command":["set_property","force-media-title","$title"]}""")
        speed(plan.rate)
        if (plan.isBeatmatched) into("""{"command":["af-command","mix","g","-24","bass"]}""")
        into("""{"command":["loadfile","$source","replace",0,{"start":"${number(plan.inStart - lead * plan.rate)}"}]}""")
        waited = 0
        while (parseDoubleData(into("""{"command":["get_property","time-pos"]}""")) == null) {
            delay(40L)
            waited += 40
            if (waited > 8_000) return@coroutineScope giveUp()
        }
        while (true) {
            now = place(outSocket) ?: return@coroutineScope giveUp()
            val wait = plan.outStart - lead - now
            if (wait <= 0.02) break
            delay(if (_isPlaying.value) (wait * 1000 - 10).toLong().coerceIn(5L, 100L) else 100L)
        }
        into("""{"command":["set_property","pause",false]}""")

        /** How far the next song is ahead of where it should be, in seconds. */
        fun ahead(): Double? {
            val readings = (0 until 5).mapNotNull {
                val t0 = System.nanoTime()
                val a = place(outSocket)
                val b = place(inSocket)
                val t1 = System.nanoTime()
                if (a == null || b == null) null else (b - plan.inStart) / plan.rate - (a - plan.outStart) - (t1 - t0) / 2e9
            }
            return readings.sorted().getOrNull(readings.size / 2)
        }

        val steering = launch {
            if (!plan.isBeatmatched) return@launch
            delay(350L)
            while (isActive) {
                if (!_isPlaying.value) {
                    delay(200L)
                    continue
                }
                val off = ahead() ?: break
                if (abs(off) < 0.004) {
                    delay(700L)
                    continue
                }
                // Quickly while it can't be heard, gently once it can.
                val most = if ((place(outSocket) ?: 0.0) < plan.outStart) 0.2 else 0.03
                val over = (abs(off) / most).coerceAtLeast(0.15)
                speed(plan.rate * (1 - off / over))
                delay((over * 1000).toLong())
                speed(plan.rate)
                delay(350L)
            }
        }

        while (true) {
            val place = place(outSocket) ?: break
            if (place >= plan.outStart) break
            delay(((plan.outStart - place) * 1000).toLong().coerceIn(5L, 50L))
        }
        ensureActive()
        val outgoing = OtherDeck(process ?: return@coroutineScope giveUp(), outSocket)
        synchronized(mixLock) {
            ensureActive()
            outgoing.sounding = true
            otherDeck = outgoing
            process = deck.process
            socketPath = inSocket
            _activeMixPlan.value = plan
            _upcomingMixPlan.value = null
            readyMix = null
            planningKey = null
            startMixedSong(mix)
        }
        println("[AutoMix] ${if (plan.isBeatmatched) "Beat mix, ${(60 / plan.beat!!).toInt()} bpm, rate ${number(plan.rate)}" else "Fade"}, ${number(plan.seconds)} s")

        // Told by the song going out, so a pause holds the mix too; by the clock once it's over.
        var elapsed = 0.0
        var last = System.nanoTime()
        while (elapsed < plan.seconds) {
            delay(20L)
            val tick = System.nanoTime()
            if (_isPlaying.value) elapsed += (tick - last) / 1e9
            last = tick
            place(outSocket)?.let { heard -> if (abs(heard - plan.outStart - elapsed) < 1) elapsed = heard - plan.outStart }
            val t = (elapsed / plan.seconds).coerceIn(0.0, 1.0)
            // mpv's volume is a cube: this makes both songs together as loud as one all the way.
            val volume = _volume.value
            out("""{"command":["set_property","volume",${number(volume * cbrt(cos(t * PI / 2)))}]}""")
            into("""{"command":["set_property","volume",${number(volume * cbrt(sin(t * PI / 2)))}]}""")
            if (plan.beat != null) {
                // The bass changes hands over one beat, halfway.
                val swap = ((elapsed - plan.seconds / 2) / plan.beat + 0.5).coerceIn(0.0, 1.0)
                if (swap > 0) out("""{"command":["af-command","mix","g","${number(-24 * swap)}","bass"]}""")
                if (swap > 0) into("""{"command":["af-command","mix","g","${number(-24 * (1 - swap))}","bass"]}""")
            }
        }
        steering.cancelAndJoin()
        otherDeck = null
        _activeMixPlan.value = null
        retire(outgoing)
        into("""{"command":["set_property","volume",${_volume.value}]}""")
        if (plan.beat != null && abs(plan.rate - 1) > 0.0005) {
            val steps = (plan.beat * 16 / 0.1).toInt()
            for (step in 1..steps) {
                delay(100L)
                speed(plan.rate + (1 - plan.rate) * step / steps)
            }
        }
        speed(1.0)
        Unit
    }

    /** The mixed-in song is the one playing from here on. */
    private fun startMixedSong(mix: ReadyMix) {
        playGeneration.incrementAndGet()
        loadingTrack = false
        trackEverPlayed = true
        recoveryAttempts = 0
        recoveryStartMs = 0L
        failedMixKey = null
        val index = upcomingIndex()?.takeIf { _queue.value.getOrNull(it)?.videoId == mix.song.videoId }
            ?: _queue.value.indexOfFirst { it.videoId == mix.song.videoId }.coerceAtLeast(0)
        _queueIndex.value = index
        _currentSong.value = mix.song
        _positionMs.value = (mix.plan.inStart * 1000).toLong()
        _durationMs.value = 0L
        currentSource = mix.source
        _audioQualityLabel.value = null
        _isLossless.value = false
        stemsActive = false
        stemsPlaying = false
        ended = false
        if (autoPlayEnabled && index + 1 !in _queue.value.indices) onAutoPlayRequest?.invoke(mix.song, false)
        onSongStarted?.invoke(mix.song)
        improve(mix.song)
        prefetchAfter(index)
    }

    /** Stops a mix wherever it is and leaves only the current song, as it should sound. */
    private suspend fun endMix(stopping: Boolean = true) {
        val job = mixJob
        if (stopping) job?.cancelAndJoin()
        val deck = synchronized(mixLock) { otherDeck.also { otherDeck = null } }
        _activeMixPlan.value = null
        deck?.let(::retire)
        if (job == null || !stopping) return
        mixJob = null
        sendCommand("""{"command":["set_property","speed",1.0]}""")
        sendCommand("""{"command":["set_property","volume",${_volume.value}]}""")
        sendCommand("""{"command":["af-command","mix","g","0","bass"]}""")
    }

    private fun retire(deck: OtherDeck) {
        closeIpc(deck.socket)
        deck.process.destroy()
        cleanupIpcPath(deck.socket)
    }

    private val mixLock = Any()

    fun setRepeatSong(enabled: Boolean) {
        repeatSongEnabled = enabled
    }

    fun setRepeatList(enabled: Boolean) {
        repeatListEnabled = enabled
    }

    fun setShuffle(enabled: Boolean) {
        shuffleEnabled = enabled
    }

    fun setAutoPlay(enabled: Boolean) {
        autoPlayEnabled = enabled
    }

    fun release() {
        stopPcmFeeder()
        DesktopAirPlayController.disconnect()
        DesktopDlnaController.disconnect()
        DesktopCastController.disconnect()
        mpris.release()
        runCatching { proxyServer?.stop(0) }
        proxyServer = null
        runCatching { sendCommand("""{"command":["quit"]}""") }
        synchronized(ipcLock) {
            ipcConnections.values.forEach { it.close() }
            ipcConnections.clear()
        }
        runCatching {
            process?.toHandle()?.descendants()?.forEach { it.destroyForcibly() }
            process?.destroyForcibly()
            otherDeck?.process?.destroyForcibly()
        }
        process = null
        runCatching { File(socketPath).delete() }
    }

    private fun setupCastDelegates() {
        DesktopAirPlayController.setDelegate(
            object : DesktopAirPlayController.PlaybackDelegate {
                override fun onAirPlayConnected() {
                    val song = _currentSong.value ?: return
                    val posSec = (_positionMs.value / 1000.0).coerceAtLeast(0.0)
                    _isPlaying.value = true
                    startPcmFeeder(song, posSec)
                }

                override fun onAirPlayRouteChanged() {
                    if (!DesktopAirPlayController.isStreaming && !DesktopDlnaController.isStreaming) {
                        stopPcmFeeder()
                    }
                }

                override fun onAirPlayVolumeChanged() {
                    _volume.value = (DesktopAirPlayController.volume.value * 100f).roundToInt().coerceIn(0, 100)
                }

                override fun onAirPlayRemoteCommand(command: String) {
                    when (command) {
                        "play" -> if (!_isPlaying.value) togglePlayPause()
                        "pause" -> if (_isPlaying.value) togglePlayPause()
                        "playpause" -> togglePlayPause()
                        "nextitem" -> next()
                        "previtem" -> previous()
                        "volumeup" -> setVolume(_volume.value + 5)
                        "volumedown" -> setVolume(_volume.value - 5)
                    }
                }

                override fun currentTrackMetadata(): DesktopAirPlayController.TrackMetadata? {
                    return _currentSong.value?.toAirPlayMeta(_positionMs.value)
                }
            },
        )

        // Sonora TV on a paired Samsung TV finds this computer here, to be listed under Output.
        com.music.ondelo.desktop.playback.dlna.SonoraTvBridge.start()
        DesktopDlnaController.setDelegate(
            object : DesktopDlnaController.PlaybackDelegate {
                override fun playbackSnapshot(): DesktopDlnaController.PlaybackSnapshot? {
                    if (_currentSong.value == null) return null
                    return DesktopDlnaController.PlaybackSnapshot(
                        positionMs = _positionMs.value.coerceAtLeast(0L),
                        isPlaying = _isPlaying.value,
                        durationMs = _durationMs.value.takeIf { it > 0L },
                    )
                }

                // The TV's buttons and remote drive this player.
                override fun onRemoteCommand(action: String, positionMs: Long?) {
                    when (action) {
                        "play" -> if (!_isPlaying.value) togglePlayPause()
                        "pause" -> if (_isPlaying.value) togglePlayPause()
                        "toggle" -> togglePlayPause()
                        "next" -> next()
                        "previous" -> if (_positionMs.value > 3_000L) seekTo(0f) else previous()
                        "seek" -> {
                            val length = _durationMs.value
                            if (positionMs != null && length > 0L) seekTo((positionMs.toFloat() / length).coerceIn(0f, 1f))
                        }
                    }
                }

                override fun onDlnaConnected() {
                    val song = _currentSong.value ?: return
                    val posSec = (_positionMs.value / 1000.0).coerceAtLeast(0.0)
                    _isPlaying.value = true
                    startPcmFeeder(song, posSec)
                }

                override fun onDlnaRouteChanged() {
                    if (!DesktopAirPlayController.isStreaming && !DesktopDlnaController.isStreaming) {
                        stopPcmFeeder()
                    }
                }

                override fun onDlnaVolumeChanged() {
                    _volume.value = (DesktopDlnaController.volume.value * 100f).roundToInt().coerceIn(0, 100)
                }

                override fun currentTrackMetadata(): DesktopDlnaController.TrackMetadata? {
                    return _currentSong.value?.toDlnaMeta(_positionMs.value)
                }
            },
        )

        DesktopCastController.setDelegate(
            object : DesktopCastController.PlaybackDelegate {
                override fun onCastConnected() = Unit
                override fun onCastDisconnected() = Unit
                override fun onCastMediaStatus(isPlaying: Boolean, positionMs: Long, durationMs: Long) {
                    _isPlaying.value = isPlaying
                    _positionMs.value = positionMs
                    if (durationMs > 0L) _durationMs.value = durationMs
                }

                override fun onCastTrackFinished() {
                    next()
                }

                override fun onCastVolumeChanged(volume: Float) {
                    _volume.value = (volume * 100f).roundToInt().coerceIn(0, 100)
                }
            },
        )
    }

    private fun startPcmFeeder(song: Song, startSec: Double) {
        stopPcmFeeder()
        // While casting, mpv sits paused and reports no length: without one the lyrics are never
        // looked up and the scrubber reads 0:00. The song's listed length stands in until ffmpeg
        // has opened the audio and says how long it really is.
        if (_durationMs.value <= 0L) song.durationMillis().takeIf { it > 0L }?.let { _durationMs.value = it }
        pcmFeederJob = scope.launch {
            val source = streamSourceFor(song)
            // YouTube cuts or stalls a long download now and then. ffmpeg picks it back up where
            // it was (the proxy passes the byte range on) rather than ending the song early, and
            // gives up on a read that hangs instead of waiting on it forever.
            val reconnect = if (source.startsWith("http")) {
                listOf(
                    "-reconnect", "1", "-reconnect_streamed", "1", "-reconnect_on_network_error", "1",
                    "-reconnect_delay_max", "4", "-rw_timeout", "15000000",
                )
            } else {
                emptyList()
            }
            val proc = ProcessBuilder(
                listOf(DesktopBinaries.ffmpeg, "-hide_banner", "-nostats", "-v", "info") + reconnect + listOf(
                    "-ss", String.format(Locale.US, "%.3f", startSec.coerceAtLeast(0.0)),
                    "-i", source,
                    "-ac", "2", "-ar", "44100", "-f", "s16le", "pipe:1",
                ),
            ).start()
            pcmProcess = proc
            // The last moment audio came out of ffmpeg, for the watchdog below.
            val lastAudioNs = java.util.concurrent.atomic.AtomicLong(System.nanoTime())
            val heardAny = java.util.concurrent.atomic.AtomicBoolean(false)
            var stalled = false
            // A read can still hang past all of that. Nothing for [FEEDER_STALL_MS] while playing:
            // start again from where the song had got to, rather than leave the speakers silent.
            val watchdog = launch {
                while (isActive) {
                    delay(1_000L)
                    val quietMs = (System.nanoTime() - lastAudioNs.get()) / 1_000_000L
                    // Opening a song can take a while; only a song already playing is held to the short limit.
                    val limitMs = if (heardAny.get()) FEEDER_STALL_MS else FEEDER_START_MS
                    if (_isPlaying.value && quietMs >= limitMs) {
                        System.err.println("[DesktopAudioPlayer] Cast audio stalled for ${quietMs}ms; starting again at ${_positionMs.value}ms")
                        stalled = true
                        runCatching { proc.destroyForcibly() }
                        break
                    }
                    if (!_isPlaying.value) lastAudioNs.set(System.nanoTime())
                }
            }
            // ffmpeg names the input's length on opening it ("Duration: 00:03:43.70, ..."); read it,
            // and drain the rest so a full pipe never stalls the audio.
            Thread {
                runCatching {
                    proc.errorStream.bufferedReader().forEachLine { line ->
                        val m = FFMPEG_DURATION.find(line) ?: return@forEachLine
                        val (h, min, sec) = m.destructured
                        val ms = ((h.toLong() * 3600 + min.toLong() * 60) * 1000.0 + sec.toDouble() * 1000.0).toLong()
                        if (ms > 0L && pcmProcess === proc && _currentSong.value?.videoId == song.videoId) _durationMs.value = ms
                    }
                }
            }.apply { isDaemon = true }.start()
            val input = proc.inputStream
            val framesPerChunk = 352
            val chunkBytes = framesPerChunk * 4 // 16-bit stereo = 4 bytes/frame
            val chunkNs = (1_000_000_000L * framesPerChunk) / 44100L
            val buf = ByteArray(chunkBytes)
            var nextTickNs = System.nanoTime()
            var fedFrames = 0L
            var lastProgressPushMs = 0L
            var eofReached = false

            try {
                while (isActive && (DesktopAirPlayController.isStreaming || DesktopDlnaController.isStreaming)) {
                    if (!_isPlaying.value) {
                        delay(25L)
                        nextTickNs = System.nanoTime()
                        continue
                    }
                    var off = 0
                    while (off < chunkBytes) {
                        val n = input.read(buf, off, chunkBytes - off)
                        if (n <= 0) {
                            eofReached = true
                            break
                        }
                        off += n
                    }
                    if (off > 0) {
                        lastAudioNs.set(System.nanoTime())
                        heardAny.set(true)
                        val pcm = if (off == chunkBytes) buf.copyOf() else buf.copyOf(off)
                        if (DesktopAirPlayController.isStreaming) DesktopAirPlayController.writePcm(pcm)
                        if (DesktopDlnaController.isStreaming) DesktopDlnaController.writePcm(pcm)
                        fedFrames += (off / 4)
                        val posMs = (startSec * 1000.0).toLong() + (fedFrames * 1000L) / 44100L
                        _positionMs.value = posMs
                        val durMs = _durationMs.value
                        if (DesktopAirPlayController.isStreaming && posMs - lastProgressPushMs >= 1000L && durMs > 0L) {
                            lastProgressPushMs = posMs
                            DesktopAirPlayController.onProgressTick(posMs, durMs)
                        }
                    }
                    if (eofReached) break

                    nextTickNs += chunkNs
                    val sleepNs = nextTickNs - System.nanoTime()
                    if (sleepNs > 1_000_000L) {
                        delay(sleepNs / 1_000_000L)
                    } else if (sleepNs < -100_000_000L) {
                        nextTickNs = System.nanoTime()
                    }
                }
            } finally {
                watchdog.cancel()
                runCatching { proc.destroyForcibly() }
                if (pcmProcess === proc) pcmProcess = null
            }
            if (!isActive || !(DesktopAirPlayController.isStreaming || DesktopDlnaController.isStreaming)) return@launch
            // Ended well before the song's length: the download was cut, not the song finished.
            // Carry on from where it got to instead of skipping to the next one.
            val durMs = _durationMs.value
            val atMs = _positionMs.value
            val cutShort = durMs > 0L && atMs < durMs - FEEDER_END_SLACK_MS
            if (stalled || (eofReached && cutShort)) {
                if (!stalled) System.err.println("[DesktopAudioPlayer] Cast audio ended at ${atMs}ms of ${durMs}ms; picking up from there")
                if (_currentSong.value?.videoId == song.videoId) startPcmFeeder(song, startSec = atMs / 1000.0)
            } else if (eofReached) {
                next()
            }
        }
    }

    private fun stopPcmFeeder() {
        pcmFeederJob?.cancel()
        pcmFeederJob = null
        runCatching { pcmProcess?.destroyForcibly() }
        pcmProcess = null
    }

    private fun serveLocalFile(exchange: com.sun.net.httpserver.HttpExchange, file: File) {
        val totalLen = file.length()
        val ext = file.extension.lowercase()
        val mime = when (ext) {
            "mp3" -> "audio/mpeg"
            "flac" -> "audio/flac"
            "ogg", "opus" -> "audio/ogg"
            "wav" -> "audio/wav"
            else -> "audio/mp4"
        }
        val rangeHeader = exchange.requestHeaders.getFirst("Range")
        var start = 0L
        var end = totalLen - 1
        var status = 200
        if (rangeHeader != null && rangeHeader.startsWith("bytes=")) {
            val parts = rangeHeader.removePrefix("bytes=").split("-")
            start = parts.getOrNull(0)?.toLongOrNull() ?: 0L
            end = parts.getOrNull(1)?.toLongOrNull() ?: (totalLen - 1)
            start = start.coerceIn(0L, (totalLen - 1).coerceAtLeast(0L))
            end = end.coerceIn(start, (totalLen - 1).coerceAtLeast(start))
            status = 206
            exchange.responseHeaders.add("Content-Range", "bytes $start-$end/$totalLen")
        }
        val contentLen = (end - start + 1).coerceAtLeast(0L)
        exchange.responseHeaders.add("Content-Type", mime)
        exchange.responseHeaders.add("Accept-Ranges", "bytes")
        if (exchange.requestMethod.equals("HEAD", ignoreCase = true)) {
            exchange.sendResponseHeaders(status, -1)
            exchange.close()
            return
        }
        exchange.sendResponseHeaders(status, contentLen)
        RandomAccessFile(file, "r").use { raf ->
            raf.seek(start)
            exchange.responseBody.use { out ->
                val buf = ByteArray(32 * 1024)
                var remaining = contentLen
                while (remaining > 0) {
                    val toRead = minOf(buf.size.toLong(), remaining).toInt()
                    val n = raf.read(buf, 0, toRead)
                    if (n <= 0) break
                    out.write(buf, 0, n)
                    remaining -= n
                }
            }
        }
    }

    /**
     * What the Cast device is told it will get: from YouTube's own URL when it fetches one,
     * otherwise from the file on this computer. The receiver picks its decoder by it.
     */
    private fun castContentType(song: Song, directUrl: String?): String {
        if (directUrl != null) {
            val mp4 = directUrl.contains("audio%2Fmp4") || directUrl.contains("audio/mp4") || directUrl.contains("itag=140")
            return if (mp4) "audio/mp4" else "audio/webm"
        }
        return when (fileFor(song)?.extension?.lowercase()) {
            "mp3" -> "audio/mpeg"
            "flac" -> "audio/flac"
            "ogg", "opus" -> "audio/ogg"
            "wav" -> "audio/wav"
            "webm" -> "audio/webm"
            else -> "audio/mp4"
        }
    }

    /**
     * A URL the Cast device at [peerHost] can fetch [song] from on this computer, for what it can't
     * fetch from the internet itself. The proxy stays on 127.0.0.1; [CastLanServer] relays from it.
     */
    private fun lanStreamUrlFor(song: Song, peerHost: String?): String? {
        if (proxyPort <= 0 || peerHost.isNullOrBlank()) return null
        val ip = LocalAddress.forPeer(peerHost)?.hostAddress ?: return null
        val encoded = URLEncoder.encode(song.videoId, "UTF-8")
        return CastLanServer.urlFor("http://127.0.0.1:$proxyPort/stream?id=$encoded", ip, peerHost)
    }

    private fun Song.toAirPlayMeta(posMs: Long) = DesktopAirPlayController.TrackMetadata(
        videoId = videoId,
        title = title,
        artist = artist,
        album = albumName,
        durationMs = _durationMs.value.takeIf { it > 0L },
        positionMs = posMs,
        artworkUrl = thumbnailUrl,
    )

    private fun Song.toDlnaMeta(posMs: Long) = DesktopDlnaController.TrackMetadata(
        videoId = videoId,
        title = title,
        artist = artist,
        album = albumName,
        durationMs = _durationMs.value.takeIf { it > 0L },
        positionMs = posMs,
        artworkUrl = thumbnailUrl,
    )

    private fun parseDoubleData(resp: String?): Double? {
        resp ?: return null
        val match = Regex(""""data"\s*:\s*([0-9.+-]+)""").find(resp) ?: return null
        return match.groupValues[1].toDoubleOrNull()
    }

    private fun parseBooleanData(resp: String?): Boolean? {
        resp ?: return null
        val match = Regex(""""data"\s*:\s*(true|false)""").find(resp) ?: return null
        return match.groupValues[1].toBooleanStrictOrNull()
    }
}

/** ffmpeg's report of an input's length. */
private val FFMPEG_DURATION = Regex("""Duration: (\d+):(\d+):(\d+(?:\.\d+)?)""")

/** How long cast audio may stay silent while playing before its feeder is started again. */
private const val FEEDER_STALL_MS = 6_000L

/** The same, for a song that hasn't produced any audio yet: opening one can take a while. */
private const val FEEDER_START_MS = 20_000L

/** Ending further than this before the song's length means the download was cut. */
private const val FEEDER_END_SLACK_MS = 5_000L
