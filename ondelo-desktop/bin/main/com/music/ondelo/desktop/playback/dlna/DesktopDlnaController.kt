package com.music.ondelo.desktop.playback.dlna

import com.music.ondelo.data.Http
import com.music.ondelo.data.lyrics.LyricLine
import com.music.ondelo.desktop.LocalAddress
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.prefs.Preferences
import kotlin.math.roundToInt

/**
 * Desktop UPnP / DLNA MediaRenderer controller managing local HTTP WAV streaming,
 * SOAP AVTransport playback control, DIDL-Lite track metadata/artwork updates,
 * and RenderingControl volume sync.
 */
object DesktopDlnaController {
    private val SOAP_XML_MEDIA_TYPE = "text/xml; charset=utf-8".toMediaType()

    private val soapClient by lazy {
        Http.client.newBuilder()
            .connectTimeout(2500, TimeUnit.MILLISECONDS)
            .readTimeout(2500, TimeUnit.MILLISECONDS)
            .writeTimeout(2500, TimeUnit.MILLISECONDS)
            .retryOnConnectionFailure(true)
            .build()
    }

    data class State(
        val connectedName: String? = null,
        val connectedUdn: String? = null,
        val connectingUdn: String? = null,
        val error: String? = null,
    ) {
        val connected: Boolean get() = connectedUdn != null
        val connecting: Boolean get() = connectingUdn != null
    }

    data class TrackMetadata(
        val videoId: String?,
        val title: String?,
        val artist: String?,
        val album: String?,
        val durationMs: Long?,
        val positionMs: Long?,
        val artworkUrl: String?,
    )

    interface PlaybackDelegate {
        fun onDlnaConnected()
        fun onDlnaRouteChanged()
        fun onDlnaVolumeChanged()
        fun currentTrackMetadata(): TrackMetadata?

        /** Where the player is now, for a Sonora TV's lyrics; null when nothing is loaded. */
        fun playbackSnapshot(): PlaybackSnapshot? = null

        /** A Sonora TV's own buttons: play, pause, toggle, next, previous, seek. */
        fun onRemoteCommand(action: String, positionMs: Long?) {}
    }

    data class PlaybackSnapshot(val positionMs: Long, val isPlaying: Boolean, val durationMs: Long?)

    private val _state = MutableStateFlow(State())
    val state: StateFlow<State> = _state.asStateFlow()

    private val _volume = MutableStateFlow(DEFAULT_VOLUME)
    val volume: StateFlow<Float> = _volume.asStateFlow()

    @Volatile
    var isStreaming: Boolean = false
        private set

    @Volatile private var delegate: PlaybackDelegate? = null
    @Volatile private var activeDevice: DlnaDevice? = null

    private val httpServer = DlnaHttpServer()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val prefs: Preferences = Preferences.userNodeForPackage(DesktopDlnaController::class.java)

    private var connectJob: Job? = null
    private var sonoraSyncJob: Job? = null
    @Volatile private var sonoraTrack: TrackMetadata? = null
    @Volatile private var lastSubVideoId: String? = null
    @Volatile private var lastSubLines: List<LyricLine>? = null
    private var artworkJob: Job? = null
    private var lastSentMetaKey: String? = null
    private var lastSentArtKey: String? = null
    private var lastVolumeBeforeMute = DEFAULT_VOLUME

    @Volatile private var pendingVolumePercent = -1
    private val pendingVolumeScheduled = AtomicBoolean(false)

    init {
        _volume.value = prefs.getFloat(KEY_RECEIVER_VOLUME, DEFAULT_VOLUME).coerceIn(0f, 1f)
    }

    fun setDelegate(playbackDelegate: PlaybackDelegate?) {
        delegate = playbackDelegate
    }

    fun connect(device: DlnaDevice) {
        if (_state.value.connectedUdn == device.udn || _state.value.connectingUdn == device.udn) {
            return
        }
        connectJob?.cancel()
        connectJob = scope.launch {
            teardownActiveSession(sendStop = true)
            _state.update {
                it.copy(
                    connectingUdn = device.udn,
                    connectedUdn = null,
                    connectedName = null,
                    error = null,
                )
            }

            try {
                val localIp = localIpForPeer(device.host)
                    ?: throw IllegalStateException("No local LAN IPv4 address reachable by ${device.host}")
                httpServer.start()
                val streamUrl = httpServer.streamUrl(localIp)

                val initialMeta = delegate?.currentTrackMetadata()
                lastSentMetaKey = initialMeta?.let(::metaKey)
                lastSentArtKey = initialMeta?.artworkUrl

                if (device.sonoraTv) {
                    startSonoraTv(device.host, streamUrl, initialMeta)
                } else {
                    postSoap(
                        controlUrl = device.avControlUrl,
                        service = DlnaProtocol.SERVICE_AV_TRANSPORT,
                        action = "SetAVTransportURI",
                        body = DlnaProtocol.setAvTransportUriEnvelope(streamUrl, initialMeta?.toProtocolMetadata()),
                    )
                    postSoap(
                        controlUrl = device.avControlUrl,
                        service = DlnaProtocol.SERVICE_AV_TRANSPORT,
                        action = "Play",
                        body = DlnaProtocol.playEnvelope(),
                    )
                }

                activeDevice = device
                isStreaming = true
                _state.update {
                    it.copy(
                        connectingUdn = null,
                        connectedUdn = device.udn,
                        connectedName = device.name,
                        error = null,
                    )
                }
                delegate?.onDlnaConnected()
                delegate?.onDlnaRouteChanged()

                val rcUrl = device.rcControlUrl
                if (rcUrl != null) {
                    scope.launch {
                        runCatching {
                            val volPercent = (_volume.value * 100f).roundToInt().coerceIn(0, 100)
                            postSoap(
                                controlUrl = rcUrl,
                                service = DlnaProtocol.SERVICE_RENDERING_CONTROL,
                                action = "SetVolume",
                                body = DlnaProtocol.setVolumeEnvelope(volPercent),
                            )
                        }
                    }
                }
                val artUrl = initialMeta?.artworkUrl
                if (!artUrl.isNullOrBlank()) {
                    artworkJob?.cancel()
                    artworkJob = scope.launch {
                        httpServer.artworkBytes = fetchArtworkBytes(artUrl)
                    }
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                System.err.println("[DesktopDlnaController] Connection failed for ${device.name}: ${e.message}")
                teardownActiveSession(sendStop = false)
                _state.update {
                    it.copy(
                        connectingUdn = null,
                        connectedUdn = null,
                        connectedName = null,
                        error = e.message ?: "DLNA connection failed",
                    )
                }
                delegate?.onDlnaRouteChanged()
            }
        }
    }

    fun disconnect() {
        val wasConnected = _state.value.connected || _state.value.connecting
        val prevDevice = activeDevice
        if (prevDevice?.sonoraTv == true) stopSonoraTv(prevDevice.host)
        isStreaming = false
        activeDevice = null
        lastSentMetaKey = null
        lastSentArtKey = null
        artworkJob?.cancel()
        artworkJob = null
        connectJob?.cancel()
        connectJob = null
        httpServer.artworkBytes = null

        _state.update {
            it.copy(
                connectingUdn = null,
                connectedUdn = null,
                connectedName = null,
                error = null,
            )
        }
        if (wasConnected) {
            delegate?.onDlnaRouteChanged()
        }

        scope.launch {
            withContext(NonCancellable) {
                httpServer.stop()
                if (prevDevice != null && !prevDevice.sonoraTv) {
                    runCatching {
                        postSoap(
                            controlUrl = prevDevice.avControlUrl,
                            service = DlnaProtocol.SERVICE_AV_TRANSPORT,
                            action = "Stop",
                            body = DlnaProtocol.stopEnvelope(),
                        )
                    }
                }
            }
        }
    }

    fun writePcm(pcm44k16Stereo: ByteArray) {
        if (!isStreaming) return
        httpServer.pushPcm(pcm44k16Stereo)
    }

    fun flush() {
        httpServer.flush()
    }

    fun setVolume(fraction: Float) {
        val clamped = fraction.coerceIn(0f, 1f)
        if (clamped > 0f) lastVolumeBeforeMute = clamped
        _volume.value = clamped
        prefs.putFloat(KEY_RECEIVER_VOLUME, clamped)
        delegate?.onDlnaVolumeChanged()

        val sonoraHost = activeDevice?.takeIf { it.sonoraTv }?.host
        if (sonoraHost != null) {
            SonoraTvBridge.enqueue(sonoraHost, "volume", mapOf("level" to clamped.toDouble()), replace = true)
            return
        }

        pendingVolumePercent = (clamped * 100f).roundToInt().coerceIn(0, 100)
        if (pendingVolumeScheduled.compareAndSet(false, true)) {
            scope.launch {
                try {
                    var lastSent = -1
                    while (true) {
                        val target = pendingVolumePercent
                        if (target == lastSent) break
                        val dev = activeDevice
                        val rcUrl = dev?.rcControlUrl
                        if (!isStreaming || rcUrl == null) break
                        lastSent = target
                        runCatching {
                            postSoap(
                                controlUrl = rcUrl,
                                service = DlnaProtocol.SERVICE_RENDERING_CONTROL,
                                action = "SetVolume",
                                body = DlnaProtocol.setVolumeEnvelope(target),
                            )
                        }
                    }
                } finally {
                    pendingVolumeScheduled.set(false)
                }
            }
        }
    }

    fun onTrackChanged(metadata: TrackMetadata) {
        if (!isStreaming || activeDevice == null) return
        val key = metaKey(metadata)
        if (key == lastSentMetaKey && metadata.artworkUrl == lastSentArtKey) return
        lastSentMetaKey = key
        lastSentArtKey = metadata.artworkUrl

        val sonoraHost = activeDevice?.takeIf { it.sonoraTv }?.host
        if (sonoraHost != null) {
            sonoraTrack = metadata
            // Where in the stream the new song starts: the TV swaps title and lyrics when its
            // speakers get there, not when this computer moves on, seconds of buffer earlier.
            SonoraTvBridge.enqueue(sonoraHost, "track", trackExtras(metadata) + ("streamSec" to httpServer.sentSeconds))
            return
        }

        val artUrl = metadata.artworkUrl
        artworkJob?.cancel()
        if (artUrl.isNullOrBlank()) {
            httpServer.artworkBytes = null
            return
        }
        artworkJob = scope.launch {
            httpServer.artworkBytes = fetchArtworkBytes(artUrl)
        }
    }

    private suspend fun teardownActiveSession(sendStop: Boolean) {
        val prev = activeDevice
        if (prev?.sonoraTv == true) stopSonoraTv(prev.host)
        isStreaming = false
        activeDevice = null
        artworkJob?.cancel()
        artworkJob = null
        httpServer.artworkBytes = null
        withContext(NonCancellable) {
            httpServer.stop()
            if (sendStop && prev != null && !prev.sonoraTv) {
                runCatching {
                    postSoap(
                        controlUrl = prev.avControlUrl,
                        service = DlnaProtocol.SERVICE_AV_TRANSPORT,
                        action = "Stop",
                        body = DlnaProtocol.stopEnvelope(),
                    )
                }
            }
        }
    }

    private fun postSoap(controlUrl: String, service: String, action: String, body: String) {
        val req = Request.Builder()
            .url(controlUrl)
            .header("SOAPACTION", "\"$service#$action\"")
            .post(body.toRequestBody(SOAP_XML_MEDIA_TYPE))
            .build()
        soapClient.newCall(req).execute().use { resp ->
            if (!resp.isSuccessful) {
                throw IllegalStateException("DLNA $action failed with HTTP ${resp.code}")
            }
        }
    }

    private fun fetchArtworkBytes(url: String): ByteArray? {
        return runCatching {
            val req = Request.Builder().url(url).build()
            Http.client.newCall(req).execute().use { resp ->
                if (!resp.isSuccessful) return@use null
                resp.body?.bytes()?.takeIf { it.isNotEmpty() }
            }
        }.getOrNull()
    }

    private fun localIpForPeer(peerHost: String): String? = LocalAddress.forPeer(peerHost)?.hostAddress

    /**
     * A Sonora TV session: the same live stream a DLNA renderer gets, plus the song and where
     * in the stream each moment of it is. The TV buffers the stream by however much it likes,
     * so each sync pairs the player's position with how far into the stream the TV has been
     * sent; the TV counts on from its own playback clock.
     */
    /** Mirrors active translation / romanization lines to a connected Ondelo TV. */
    fun onLyricsSubLinesChanged(videoId: String, subLines: List<LyricLine>?) {
        lastSubVideoId = videoId
        lastSubLines = subLines
        val sonoraHost = activeDevice?.takeIf { it.sonoraTv }?.host ?: return
        enqueueLyricsSub(sonoraHost, videoId, subLines)
    }

    private fun enqueueLyricsSub(host: String, videoId: String, subLines: List<LyricLine>?) {
        val arr = JsonArray(
            subLines.orEmpty().map { line ->
                buildJsonObject {
                    put("timeMs", line.timeMs)
                    put("text", line.text)
                    put(
                        "words",
                        JsonArray(
                            line.words.map { w ->
                                buildJsonObject {
                                    put("startMs", w.startMs)
                                    put("endMs", w.endMs)
                                    put("text", w.text)
                                }
                            },
                        ),
                    )
                }
            },
        )
        SonoraTvBridge.enqueue(
            host,
            "lyrics_sub",
            mapOf("videoId" to videoId, "lines" to arr),
            replace = true,
        )
    }

    private fun startSonoraTv(host: String, streamUrl: String, meta: TrackMetadata?) {
        sonoraTrack = meta
        SonoraTvBridge.clear(host)
        SonoraTvBridge.onTvCommand = { action, positionMs -> delegate?.onRemoteCommand(action, positionMs) }
        SonoraTvBridge.enqueue(
            host,
            "receiver_start",
            trackExtras(meta) + mapOf("streamUrl" to streamUrl, "volume" to _volume.value.toDouble()),
        )
        val subId = lastSubVideoId
        val sub = lastSubLines
        if (meta?.videoId != null && meta.videoId == subId && !sub.isNullOrEmpty()) {
            enqueueLyricsSub(host, subId, sub)
        }
        sonoraSyncJob?.cancel()
        sonoraSyncJob = scope.launch {
            var lastPlaying: Boolean? = null
            var lastSentMs = 0L
            var lastHeardMs = System.currentTimeMillis()
            while (true) {
                val snapshot = runCatching { delegate?.playbackSnapshot() }.getOrNull()
                val now = System.currentTimeMillis()
                // Nobody has listened for a while: the TV's app restarted, or lost the stream and
                // forgot it. Ask it to start again rather than leave it waiting for a new cast.
                if (httpServer.hasListener) {
                    lastHeardMs = now
                } else if (now - lastHeardMs >= SONORA_RESTART_AFTER_MS) {
                    SonoraTvBridge.enqueue(
                        host,
                        "receiver_start",
                        trackExtras(sonoraTrack) + mapOf("streamUrl" to streamUrl, "volume" to _volume.value.toDouble()),
                        replace = true,
                    )
                    lastHeardMs = now
                }
                if (snapshot != null && (snapshot.isPlaying != lastPlaying || now - lastSentMs >= SONORA_SYNC_EVERY_MS)) {
                    SonoraTvBridge.enqueue(
                        host,
                        "sync",
                        mapOf(
                            "videoId" to sonoraTrack?.videoId,
                            "positionMs" to snapshot.positionMs,
                            "durationMs" to snapshot.durationMs,
                            "playing" to snapshot.isPlaying,
                            "streamSec" to httpServer.sentSeconds,
                        ),
                        replace = true,
                    )
                    lastPlaying = snapshot.isPlaying
                    lastSentMs = now
                }
                delay(SONORA_SYNC_POLL_MS)
            }
        }
    }

    private fun stopSonoraTv(host: String) {
        sonoraSyncJob?.cancel()
        sonoraSyncJob = null
        sonoraTrack = null
        SonoraTvBridge.onTvCommand = null
        SonoraTvBridge.clear(host)
        SonoraTvBridge.enqueue(host, "receiver_stop")
    }

    private fun trackExtras(meta: TrackMetadata?): Map<String, Any?> = mapOf(
        "videoId" to meta?.videoId,
        "title" to meta?.title,
        "artist" to meta?.artist,
        "album" to meta?.album,
        "durationMs" to meta?.durationMs,
        "artworkUrl" to meta?.artworkUrl,
    )

    private fun metaKey(meta: TrackMetadata): String =
        listOf(meta.videoId, meta.title, meta.artist, meta.album).joinToString("|")

    private fun TrackMetadata.toProtocolMetadata() = DlnaProtocol.TrackMetadata(
        title = title,
        artist = artist,
        album = album,
        artworkUrl = artworkUrl,
    )

    private const val KEY_RECEIVER_VOLUME = "dlna_volume"
    private const val SONORA_SYNC_EVERY_MS = 1_000L
    private const val SONORA_SYNC_POLL_MS = 250L
    /** How long the stream may go unheard before the TV is asked to start it again. */
    private const val SONORA_RESTART_AFTER_MS = 6_000L
    private const val DEFAULT_VOLUME = 0.75f
}
