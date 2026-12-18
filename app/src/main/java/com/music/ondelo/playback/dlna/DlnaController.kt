/*
 * Copyright (C) 2026 BitChord Project
 * Ported from AriaCast (GPL-3.0, https://github.com/AriaCast/AriaCast-app)
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 */
package com.music.ondelo.playback.dlna

import android.content.Context
import android.content.SharedPreferences
import android.graphics.Bitmap
import android.os.SystemClock
import android.util.Log
import coil3.SingletonImageLoader
import coil3.request.ImageRequest
import coil3.request.SuccessResult
import coil3.request.allowHardware
import coil3.toBitmap
import com.music.ondelo.auth.EncryptedPrefs
import com.music.ondelo.auth.PhoneTizenBridgeServer
import com.music.ondelo.data.Http
import com.music.ondelo.data.lyrics.LyricLine
import org.json.JSONArray
import org.json.JSONObject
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
import java.io.ByteArrayOutputStream
import java.net.Inet4Address
import java.net.NetworkInterface
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.roundToInt

/**
 * Manages UPnP / DLNA MediaRenderer discovery, local HTTP WAV streaming,
 * SOAP AVTransport playback control, DIDL-Lite track metadata/artwork updates,
 * and RenderingControl volume sync.
 */
object DlnaController {
    private const val TAG = "DlnaController"
    private val SOAP_XML_MEDIA_TYPE = "text/xml; charset=utf-8".toMediaType()

    /** Fast LAN-tuned OkHttp client sharing the app's connection pool for SOAP keep-alive reuse. */
    private val soapClient by lazy {
        Http.client.newBuilder()
            .connectTimeout(2500, TimeUnit.MILLISECONDS)
            .readTimeout(2500, TimeUnit.MILLISECONDS)
            .writeTimeout(2500, TimeUnit.MILLISECONDS)
            .retryOnConnectionFailure(true)
            .build()
    }

    data class State(
        val devices: List<DlnaDevice> = emptyList(),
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
        suspend fun playbackSnapshot(): PlaybackSnapshot? = null

        /** A Sonora TV's own buttons: play, pause, toggle, next, previous, seek. */
        fun onRemoteCommand(action: String, positionMs: Long?) {}
    }

    data class PlaybackSnapshot(val positionMs: Long, val isPlaying: Boolean, val durationMs: Long?)

    private val _state = MutableStateFlow(State())
    val state: StateFlow<State> = _state.asStateFlow()

    private val _volume = MutableStateFlow(DEFAULT_VOLUME)
    val volume: StateFlow<Float> = _volume.asStateFlow()

    /** Hot-path flag read directly by [AirPlayAudioSink] / PCM routing sink. */
    @Volatile
    var isStreaming: Boolean = false
        private set

    @Volatile private var appContext: Context? = null
    @Volatile private var started = false
    @Volatile private var delegate: PlaybackDelegate? = null
    @Volatile private var activeDevice: DlnaDevice? = null

    private val httpServer = DlnaHttpServer()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    private var discovery: DlnaDiscovery? = null
    private var discoveryForwardJob: Job? = null
    private var discoverySubscribers = 0

    private var connectJob: Job? = null
    private var sonoraSyncJob: Job? = null
    @Volatile private var sonoraTrack: TrackMetadata? = null
    @Volatile private var lastSubVideoId: String? = null
    @Volatile private var lastSubLines: List<LyricLine>? = null
    private var artworkJob: Job? = null
    private var lastSentMetaKey: String? = null
    private var lastSentArtKey: String? = null
    private var lastVolumeBeforeMute = DEFAULT_VOLUME

    private val pendingVolumeScheduled = AtomicBoolean(false)
    @Volatile private var pendingVolumePercent = (DEFAULT_VOLUME * 100f).roundToInt()

    private val prefs: SharedPreferences by lazy {
        val ctx = checkNotNull(appContext) { "DlnaController.ensureStarted() not called" }
        EncryptedPrefs.open(ctx, "bitchord_dlna_secure", "bitchord_dlna_plain")
    }

    fun ensureStarted(context: Context) {
        if (started) return
        synchronized(this) {
            if (started) return
            appContext = context.applicationContext
            val savedVol = prefs.getFloat(KEY_RECEIVER_VOLUME, DEFAULT_VOLUME).coerceIn(0f, 1f)
            _volume.value = savedVol
            started = true
        }
    }

    fun attach(target: PlaybackDelegate) {
        delegate = target
    }

    fun detach(target: PlaybackDelegate) {
        if (delegate === target) delegate = null
    }

    fun discover(context: Context): () -> Unit {
        ensureStarted(context)
        val app = context.applicationContext
        synchronized(this) {
            discoverySubscribers++
            if (discoverySubscribers == 1) {
                // Reuse a single DlnaDiscovery instance so its warm LAN cache surfaces
                // previously discovered renderers immediately on sheet reopen.
                val disc = discovery ?: DlnaDiscovery(app).also { discovery = it }
                disc.start()
                discoveryForwardJob?.cancel()
                discoveryForwardJob = scope.launch {
                    disc.devices.collect { list ->
                        _state.update { it.copy(devices = list) }
                    }
                }
            }
        }
        return {
            synchronized(this) {
                discoverySubscribers = (discoverySubscribers - 1).coerceAtLeast(0)
                if (discoverySubscribers == 0) {
                    discoveryForwardJob?.cancel()
                    discoveryForwardJob = null
                    discovery?.stop(keepCache = true)
                }
            }
        }
    }

    fun connect(device: DlnaDevice) {
        val ctx = appContext ?: return
        ensureStarted(ctx)

        connectJob?.cancel()
        connectJob = scope.launch {
            val connectStartMs = SystemClock.elapsedRealtime()
            teardownActiveSession(sendStop = activeDevice != null && activeDevice?.udn != device.udn)
            _state.update {
                it.copy(
                    connectingUdn = device.udn,
                    connectedUdn = null,
                    connectedName = null,
                    error = null,
                )
            }
            try {
                val localIp = getLocalIpAddress()
                    ?: error("No local Wi-Fi IPv4 address available for DLNA streaming")
                httpServer.start()
                val streamUrl = httpServer.streamUrl(localIp)
                val initialMeta = delegate?.currentTrackMetadata()
                // Do not block playback startup on artwork download/JPEG re-encoding:
                // pass the direct artwork URL immediately and cache local JPEG asynchronously.
                val fastMeta = initialMeta?.let {
                    DlnaProtocol.TrackMetadata(
                        title = it.title,
                        artist = it.artist,
                        album = it.album,
                        artworkUrl = it.artworkUrl?.takeIf { u ->
                            u.startsWith("http://", ignoreCase = true) ||
                                u.startsWith("https://", ignoreCase = true)
                        },
                    )
                }

                // Enable PCM streaming before Play so audio bytes are ready the moment
                // the renderer opens /stream.wav, cutting startup latency.
                activeDevice = device
                isStreaming = true

                val setUriStartMs = SystemClock.elapsedRealtime()
                val playStartMs: Long
                if (device.sonoraTv) {
                    playStartMs = setUriStartMs
                    startSonoraTv(device.host, streamUrl, initialMeta)
                } else {
                    postSoap(
                        controlUrl = device.avControlUrl,
                        service = DlnaProtocol.SERVICE_AV_TRANSPORT,
                        action = "SetAVTransportURI",
                        body = DlnaProtocol.setAvTransportUriEnvelope(streamUrl, fastMeta),
                    )
                    playStartMs = SystemClock.elapsedRealtime()
                    postSoap(
                        controlUrl = device.avControlUrl,
                        service = DlnaProtocol.SERVICE_AV_TRANSPORT,
                        action = "Play",
                        body = DlnaProtocol.playEnvelope(),
                    )
                }
                val playAckMs = SystemClock.elapsedRealtime() - playStartMs

                lastSentMetaKey = metaKey(initialMeta)
                lastSentArtKey = initialMeta?.artworkUrl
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
                Log.i(
                    TAG,
                    "Connected DLNA ${device.name} (${device.host}) in " +
                        "${SystemClock.elapsedRealtime() - connectStartMs}ms " +
                        "(SetURI=${playStartMs - setUriStartMs}ms, PlayAck=${playAckMs}ms) -> $streamUrl",
                )

                // Sync volume and warm local artwork cache asynchronously without delaying audio start.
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
                        httpServer.artworkBytes = loadArtworkJpeg(ctx, artUrl)
                    }
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                Log.e(TAG, "DLNA connection failed for ${device.name}: ${e.message}", e)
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

    fun disconnect(resumeHere: Boolean = true) {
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
        if (!resumeHere) {
            Log.d(TAG, "Disconnected DLNA silently for another output")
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
        if (started) {
            prefs.edit().putFloat(KEY_RECEIVER_VOLUME, clamped).apply()
        }
        delegate?.onDlnaVolumeChanged()

        val sonoraHost = activeDevice?.takeIf { it.sonoraTv }?.host
        if (sonoraHost != null) {
            PhoneTizenBridgeServer.enqueueCommand(sonoraHost, "volume", mapOf("level" to clamped.toDouble()), replace = true)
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

    fun adjustVolumeSteps(steps: Int) {
        if (steps == 0) return
        val step = 1f / 20f
        setVolume((_volume.value + steps * step).coerceIn(0f, 1f))
    }

    fun toggleMute() {
        if (_volume.value > 0f) {
            lastVolumeBeforeMute = _volume.value
            setVolume(0f)
        } else {
            setVolume(lastVolumeBeforeMute.takeIf { it > 0f } ?: DEFAULT_VOLUME)
        }
    }

    /**
     * Updates cached artwork on track change WITHOUT tearing down and re-issuing
     * `SetAVTransportURI` + `Play` over the continuous live `/stream.wav` stream,
     * eliminating the 2–5 second renderer reconnect/rebuffer stall on every track skip.
     */
    fun onTrackChanged(metadata: TrackMetadata) {
        if (!isStreaming || activeDevice == null) return
        val key = metaKey(metadata)
        if (key == lastSentMetaKey && metadata.artworkUrl == lastSentArtKey) return
        lastSentMetaKey = key
        lastSentArtKey = metadata.artworkUrl

        val sonoraHost = activeDevice?.takeIf { it.sonoraTv }?.host
        if (sonoraHost != null) {
            sonoraTrack = metadata
            // Where in the stream the new song starts: the TV swaps title and lyrics when
            // its speakers get there, not when the phone moves on, seconds of buffer earlier.
            PhoneTizenBridgeServer.enqueueCommand(
                sonoraHost,
                "track",
                trackExtras(metadata) + ("streamSec" to httpServer.sentSeconds),
            )
            return
        }

        val ctx = appContext ?: return
        val artUrl = metadata.artworkUrl
        artworkJob?.cancel()
        if (artUrl.isNullOrBlank()) {
            httpServer.artworkBytes = null
            return
        }
        artworkJob = scope.launch {
            httpServer.artworkBytes = loadArtworkJpeg(ctx, artUrl)
        }
    }

    private suspend fun loadArtworkJpeg(context: Context, artworkUrl: String): ByteArray? =
        withContext(Dispatchers.IO) {
            runCatching {
                val loader = SingletonImageLoader.get(context)
                val req = ImageRequest.Builder(context)
                    .data(artworkUrl)
                    .allowHardware(false)
                    .size(640, 640)
                    .build()
                val res = loader.execute(req) as? SuccessResult ?: return@runCatching null
                val bmp = res.image.toBitmap()
                val baos = ByteArrayOutputStream()
                bmp.compress(Bitmap.CompressFormat.JPEG, 85, baos)
                baos.toByteArray()
            }.getOrNull()
        }

    private fun postSoap(
        controlUrl: String,
        service: String,
        action: String,
        body: String,
    ) {
        val request = Request.Builder()
            .url(controlUrl)
            .header("User-Agent", "Sonora/1.0 UPnP/1.0 DLNADOC/1.50")
            .header("SOAPACTION", "\"$service#$action\"")
            .post(body.toRequestBody(SOAP_XML_MEDIA_TYPE))
            .build()
        soapClient.newCall(request).execute().use { response ->
            if (!response.isSuccessful) {
                val errText = runCatching { response.body?.string() }.getOrNull()
                error("SOAP $action HTTP ${response.code}: ${errText.orEmpty().take(200)}")
            }
            // Drain body so OkHttp returns the keep-alive socket to the pool immediately.
            response.body?.bytes()
            Log.d(TAG, "SOAP $action -> HTTP ${response.code} ($controlUrl)")
        }
    }

    private fun teardownActiveSession(sendStop: Boolean) {
        artworkJob?.cancel()
        artworkJob = null
        val prev = activeDevice
        if (prev?.sonoraTv == true) stopSonoraTv(prev.host)
        isStreaming = false
        activeDevice = null
        lastSentMetaKey = null
        lastSentArtKey = null
        httpServer.artworkBytes = null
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

    private fun getLocalIpAddress(): String? = runCatching {
        val list = mutableListOf<Inet4Address>()
        val interfaces = NetworkInterface.getNetworkInterfaces()
        while (interfaces.hasMoreElements()) {
            val iface = interfaces.nextElement()
            if (iface.isLoopback || !iface.isUp) continue
            val name = iface.name.lowercase()
            if (name.contains("tun") || name.contains("ppp") || name.contains("tap") || name.contains("docker")) {
                continue
            }
            val addrs = iface.inetAddresses
            while (addrs.hasMoreElements()) {
                val addr = addrs.nextElement()
                if (addr is Inet4Address) list.add(addr)
            }
        }
        list.firstOrNull { it.hostAddress?.startsWith("192.168.") == true }?.hostAddress
            ?: list.firstOrNull { it.hostAddress?.startsWith("10.") == true }?.hostAddress
            ?: list.firstOrNull { it.hostAddress?.startsWith("172.") == true }?.hostAddress
            ?: list.firstOrNull()?.hostAddress
    }.getOrNull()

    /**
     * A Sonora TV session: the same live stream a DLNA renderer gets, plus what a plain
     * renderer can't use: the song, and where in the stream each moment of it is.
     *
     * The TV buffers the stream by however much it likes, so a song position alone can't
     * place its lyrics. Each sync instead pairs the player's position with how far into
     * the stream the TV has been sent; the TV counts back from its own playback clock.
     */
    /** Mirrors active translation / romanization lines to a connected Ondelo TV. */
    fun onLyricsSubLinesChanged(videoId: String, subLines: List<LyricLine>?) {
        lastSubVideoId = videoId
        lastSubLines = subLines
        val sonoraHost = activeDevice?.takeIf { it.sonoraTv }?.host ?: return
        enqueueLyricsSub(sonoraHost, videoId, subLines)
    }

    private fun enqueueLyricsSub(host: String, videoId: String, subLines: List<LyricLine>?) {
        val arr = JSONArray()
        subLines.orEmpty().forEach { line ->
            val wordsArr = JSONArray()
            line.words.forEach { w ->
                wordsArr.put(
                    JSONObject().apply {
                        put("startMs", w.startMs)
                        put("endMs", w.endMs)
                        put("text", w.text)
                    },
                )
            }
            arr.put(
                JSONObject().apply {
                    put("timeMs", line.timeMs)
                    put("text", line.text)
                    put("words", wordsArr)
                },
            )
        }
        PhoneTizenBridgeServer.enqueueCommand(
            host,
            "lyrics_sub",
            mapOf("videoId" to videoId, "lines" to arr),
            replace = true,
        )
    }

    private fun startSonoraTv(host: String, streamUrl: String, meta: TrackMetadata?) {
        sonoraTrack = meta
        PhoneTizenBridgeServer.clearCommands(host)
        PhoneTizenBridgeServer.onTvCommand = { action, positionMs -> delegate?.onRemoteCommand(action, positionMs) }
        PhoneTizenBridgeServer.enqueueCommand(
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
            var lastHeardMs = SystemClock.elapsedRealtime()
            while (true) {
                val snapshot = runCatching { delegate?.playbackSnapshot() }.getOrNull()
                val now = SystemClock.elapsedRealtime()
                // Nobody has listened for a while: the TV's app restarted, or lost the stream and
                // forgot it. Ask it to start again rather than leave it waiting for a new cast.
                if (httpServer.hasListener) {
                    lastHeardMs = now
                } else if (now - lastHeardMs >= SONORA_RESTART_AFTER_MS) {
                    PhoneTizenBridgeServer.enqueueCommand(
                        host,
                        "receiver_start",
                        trackExtras(sonoraTrack) + mapOf("streamUrl" to streamUrl, "volume" to _volume.value.toDouble()),
                        replace = true,
                    )
                    lastHeardMs = now
                }
                if (snapshot != null && (snapshot.isPlaying != lastPlaying || now - lastSentMs >= SONORA_SYNC_EVERY_MS)) {
                    PhoneTizenBridgeServer.enqueueCommand(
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
        PhoneTizenBridgeServer.onTvCommand = null
        PhoneTizenBridgeServer.clearCommands(host)
        PhoneTizenBridgeServer.enqueueCommand(host, "receiver_stop")
    }

    private fun trackExtras(meta: TrackMetadata?): Map<String, Any?> = mapOf(
        "videoId" to meta?.videoId,
        "title" to meta?.title,
        "artist" to meta?.artist,
        "album" to meta?.album,
        "durationMs" to meta?.durationMs,
        "artworkUrl" to meta?.artworkUrl,
    )

    private fun metaKey(meta: TrackMetadata?): String =
        if (meta == null) "" else "${meta.videoId}|${meta.title}|${meta.artist}|${meta.album}"

    private const val KEY_RECEIVER_VOLUME = "dlna_receiver_volume"
    private const val SONORA_SYNC_EVERY_MS = 1_000L
    private const val SONORA_SYNC_POLL_MS = 250L

    /** How long the stream may go unheard before the TV is asked to start it again. */
    private const val SONORA_RESTART_AFTER_MS = 6_000L
    private const val DEFAULT_VOLUME = 0.7f
}
