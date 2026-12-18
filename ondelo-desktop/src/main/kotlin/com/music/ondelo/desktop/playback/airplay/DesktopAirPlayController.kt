package com.music.ondelo.desktop.playback.airplay

import com.music.ondelo.data.Http
import com.music.ondelo.desktop.LocalAddress
import com.music.ondelo.desktop.MDNS_HOST_NAME
import com.music.ondelo.desktop.playback.airplay.airplay2.AirPlay2Client
import com.music.ondelo.desktop.playback.airplay.airplay2.HapCredentials
import com.music.ondelo.desktop.playback.airplay.raop.RaopClient
import com.music.ondelo.desktop.playback.airplay.raop.RaopUtils
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import okhttp3.Request
import java.net.InetAddress
import java.security.SecureRandom
import java.util.UUID
import java.util.concurrent.Executors
import java.util.prefs.Preferences
import javax.jmdns.JmDNS
import javax.jmdns.ServiceInfo
import kotlin.math.pow
import kotlin.math.roundToInt

/**
 * Desktop AirPlay 1 (RAOP) & AirPlay 2 controller managing HAP/legacy pairing,
 * metadata/artwork/progress push, DACP remote control, receiver volume sync,
 * and RTP audio transport.
 */
object DesktopAirPlayController {
    private const val TAG = "DesktopAirPlayController"

    data class State(
        val connectedName: String? = null,
        val connectedHost: String? = null,
        val connectingHost: String? = null,
        val supportsAirPlay2: Boolean = false,
        val error: String? = null,
    ) {
        val connected: Boolean get() = connectedHost != null
        val connecting: Boolean get() = connectingHost != null
    }

    data class PairingPrompt(
        val host: String,
        val name: String,
        val kind: AirPlayAuthRequiredException.Kind,
    )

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
        fun onAirPlayConnected()
        fun onAirPlayRouteChanged()
        fun onAirPlayVolumeChanged()
        fun onAirPlayRemoteCommand(command: String)
        fun currentTrackMetadata(): TrackMetadata?
    }

    private val _state = MutableStateFlow(State())
    val state: StateFlow<State> = _state.asStateFlow()

    private val _volume = MutableStateFlow(DEFAULT_VOLUME)
    val volume: StateFlow<Float> = _volume.asStateFlow()

    private val _pairingPrompt = MutableStateFlow<PairingPrompt?>(null)
    val pairingPrompt: StateFlow<PairingPrompt?> = _pairingPrompt.asStateFlow()

    @Volatile
    var isStreaming: Boolean = false
        private set

    @Volatile private var delegate: PlaybackDelegate? = null
    @Volatile private var activeStreamer: AirPlayStreamer? = null
    @Volatile private var ptpMaster: PtpMaster? = null

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val rtspExecutor = Executors.newSingleThreadExecutor { r ->
        Thread(r, "sonora-desktop-airplay-rtsp").apply { isDaemon = true }
    }
    private val prefs: Preferences = Preferences.userNodeForPackage(DesktopAirPlayController::class.java)

    private var connectJob: Job? = null
    private var artworkJob: Job? = null
    private var dacpServer: DacpServer? = null
    private var dacpJmDns: JmDNS? = null
    private var dacpServiceInfo: ServiceInfo? = null
    private var lastSentMetaKey: String? = null
    private var lastSentArtworkUrl: String? = null
    private var lastSentArtworkBytes: ByteArray? = null
    private var lastVolumeBeforeMute = DEFAULT_VOLUME

    private val promptMutex = Mutex()
    @Volatile private var pendingSecretDeferred: CompletableDeferred<String?>? = null

    private val senderIdentity: AirPlaySenderIdentity by lazy {
        loadOrCreateIdentity()
    }

    init {
        _volume.value = prefs.getFloat(KEY_RECEIVER_VOLUME, DEFAULT_VOLUME).coerceIn(0f, 1f)
    }

    fun setDelegate(playbackDelegate: PlaybackDelegate?) {
        delegate = playbackDelegate
    }

    fun connect(device: AirPlayDevice) {
        if (!device.supportsAirPlay2 && !device.supportsRaop) {
            _state.update { it.copy(error = "${device.name} has no reachable AirPlay port") }
            return
        }
        if (_state.value.connectedHost == device.host || _state.value.connectingHost == device.host) {
            return
        }

        connectJob?.cancel()
        connectJob = scope.launch {
            teardownActiveSession()
            _state.update {
                it.copy(
                    connectingHost = device.host,
                    connectedHost = null,
                    connectedName = null,
                    supportsAirPlay2 = device.supportsAirPlay2,
                    error = null,
                )
            }
            startDacpServer(device.host)
            if (device.supportsAirPlay2 && ptpMaster == null) {
                ptpMaster = PtpMaster.tryCreate()
            }

            var failures = 0
            var quickDrops = 0
            var forceRaop = false
            while (isActive) {
                val ended = CompletableDeferred<String>()
                val listener = object : AirPlaySessionListener {
                    override fun onRemoteVolume(db: Double) {
                        val pct = AirPlayVolume.dbToPercent(db).coerceIn(0, 100) / 100f
                        if (kotlin.math.abs(pct - _volume.value) >= 0.01f) {
                            _volume.value = pct
                            prefs.putFloat(KEY_RECEIVER_VOLUME, pct)
                            delegate?.onAirPlayVolumeChanged()
                        }
                    }

                    override fun onRemoteCommand(command: String) {
                        delegate?.onAirPlayRemoteCommand(command)
                    }

                    override fun onDisconnected(reason: String) {
                        ended.complete(reason)
                    }
                }

                val streamer = try {
                    val (s, fellBackToRaop) = openSession(device, listener, forceRaop)
                    if (fellBackToRaop) forceRaop = true
                    s
                } catch (e: CancellationException) {
                    throw e
                } catch (e: AirPlayBusyException) {
                    System.err.println("[DesktopAirPlayController] ${device.name} busy: ${e.message}")
                    _state.update { it.copy(connectingHost = null, error = "Speaker is busy with another sender") }
                    stopDacpServer()
                    return@launch
                } catch (e: AirPlayAuthRequiredException) {
                    System.err.println("[DesktopAirPlayController] ${device.name} auth error: ${e.message}")
                    _state.update { it.copy(connectingHost = null, error = e.message) }
                    stopDacpServer()
                    return@launch
                } catch (e: Exception) {
                    System.err.println("[DesktopAirPlayController] ${device.name} connection failed (${failures + 1}/2): ${e.message}")
                    if (++failures >= 2) {
                        _state.update {
                            it.copy(
                                connectingHost = null,
                                error = e.message ?: "Unable to connect to ${device.name}",
                            )
                        }
                        stopDacpServer()
                        return@launch
                    }
                    delay(1500L)
                    continue
                }

                if (streamer == null) {
                    _state.update { it.copy(connectingHost = null) }
                    stopDacpServer()
                    return@launch
                }

                failures = 0
                val connectedAtMs = System.currentTimeMillis()
                activeStreamer = streamer
                isStreaming = true
                lastSentMetaKey = null
                _state.update {
                    it.copy(
                        connectingHost = null,
                        connectedHost = device.host,
                        connectedName = device.name,
                        supportsAirPlay2 = streamer is AirPlay2Client,
                        error = null,
                    )
                }
                delegate?.onAirPlayConnected()
                delegate?.onAirPlayRouteChanged()
                delegate?.currentTrackMetadata()?.let { onTrackChanged(it) }

                val dropReason = try {
                    coroutineScope { ended.await() }
                } finally {
                    isStreaming = false
                    if (activeStreamer === streamer) activeStreamer = null
                    withContext(NonCancellable) {
                        runCatching { streamer.teardown() }
                        runCatching { streamer.close() }
                    }
                }

                val sessionDurationMs = System.currentTimeMillis() - connectedAtMs
                System.err.println("[DesktopAirPlayController] ${device.name} dropped after ${sessionDurationMs}ms: $dropReason")
                if (sessionDurationMs < 10_000L) {
                    quickDrops++
                } else {
                    quickDrops = 0
                }
                if (quickDrops >= 2) {
                    _state.update {
                        it.copy(
                            connectedHost = null,
                            connectedName = null,
                            connectingHost = null,
                            error = "AirPlay disconnected: $dropReason",
                        )
                    }
                    delegate?.onAirPlayRouteChanged()
                    stopDacpServer()
                    return@launch
                }
                _state.update {
                    it.copy(
                        connectedHost = null,
                        connectedName = null,
                        connectingHost = device.host,
                    )
                }
                delegate?.onAirPlayRouteChanged()
                delay(1500)
            }
        }
    }

    fun disconnect() {
        val wasConnected = _state.value.connected || _state.value.connecting
        isStreaming = false
        connectJob?.cancel()
        connectJob = null
        cancelPairingPrompt()
        val streamer = activeStreamer
        activeStreamer = null
        lastSentMetaKey = null

        _state.update {
            it.copy(
                connectedName = null,
                connectedHost = null,
                connectingHost = null,
                error = null,
            )
        }
        if (wasConnected) {
            delegate?.onAirPlayRouteChanged()
        }

        rtspExecutor.execute {
            runCatching { streamer?.teardown() }
            runCatching { streamer?.close() }
            stopDacpServer()
            ptpMaster?.stop()
            ptpMaster = null
        }
    }

    fun submitPairingSecret(secret: String) {
        pendingSecretDeferred?.complete(secret.trim())
    }

    fun cancelPairingPrompt() {
        pendingSecretDeferred?.complete(null)
        _pairingPrompt.value = null
    }

    fun setVolume(level: Float) {
        val clamped = level.coerceIn(0f, 1f)
        if (clamped > 0f) lastVolumeBeforeMute = clamped
        _volume.value = clamped
        prefs.putFloat(KEY_RECEIVER_VOLUME, clamped)
        delegate?.onAirPlayVolumeChanged()
        val streamer = activeStreamer ?: return
        val db = AirPlayVolume.percentToDb((clamped * 100f).roundToInt())
        rtspExecutor.execute {
            runCatching { streamer.setVolume(db) }
        }
    }

    fun writePcm(pcm: ByteArray) {
        activeStreamer?.writePcm(pcm)
    }

    fun flushAudio() {
        val streamer = activeStreamer ?: return
        streamer.flushFifoOnly()
        rtspExecutor.execute {
            runCatching { streamer.flush() }
        }
    }

    fun onTrackChanged(metadata: TrackMetadata) {
        val streamer = activeStreamer ?: return
        if (!isStreaming) return
        val key = listOf(metadata.videoId, metadata.title, metadata.artist, metadata.album).joinToString("|")
        if (key != lastSentMetaKey) {
            lastSentMetaKey = key
            rtspExecutor.execute {
                runCatching {
                    streamer.setMetadata(
                        title = metadata.title ?: "Ondelo",
                        artist = metadata.artist,
                        album = metadata.album,
                        durationMs = metadata.durationMs,
                    )
                }
            }
            val url = metadata.artworkUrl
            if (url.isNullOrBlank()) {
                lastSentArtworkUrl = null
                lastSentArtworkBytes = null
            } else {
                val cached = lastSentArtworkBytes
                if (url == lastSentArtworkUrl && cached != null) {
                    rtspExecutor.execute {
                        runCatching { streamer.setArtwork(cached, sniffMime(cached)) }
                    }
                } else {
                    artworkJob?.cancel()
                    artworkJob = scope.launch {
                        val bytes = fetchArtworkBytes(url)
                        if (bytes != null && bytes.isNotEmpty()) {
                            lastSentArtworkUrl = url
                            lastSentArtworkBytes = bytes
                            if (activeStreamer === streamer) {
                                rtspExecutor.execute {
                                    runCatching { streamer.setArtwork(bytes, sniffMime(bytes)) }
                                }
                            }
                        }
                    }
                }
            }
        }
        val duration = metadata.durationMs ?: return
        val pos = metadata.positionMs ?: return
        if (duration > 0) {
            rtspExecutor.execute {
                runCatching { streamer.setProgress(pos, duration) }
            }
        }
    }

    fun onProgressTick(positionMs: Long, durationMs: Long) {
        val streamer = activeStreamer ?: return
        if (!isStreaming || durationMs <= 0L) return
        rtspExecutor.execute {
            runCatching { streamer.setProgress(positionMs, durationMs) }
        }
    }

    private suspend fun openSession(
        device: AirPlayDevice,
        listener: AirPlaySessionListener,
        forceRaop: Boolean = false,
    ): Pair<AirPlayStreamer?, Boolean> {
        val volDb = AirPlayVolume.percentToDb((_volume.value * 100f).roundToInt())
        val identity = senderIdentity
        val pairingKey = KEY_HAP_PAIRING_PREFIX + (device.mac ?: device.host)
        val pwKey = KEY_PASSWORD_PREFIX + device.host
        val legacyKey = KEY_RAOP_LEGACY_PREFIX + device.host

        var password = prefs.get(pwKey, null)
        var pin: String? = null
        var tryAirPlay2 = !forceRaop && device.airplay2Port > 0
        var fellBackToRaop = forceRaop

        repeat(4) {
            try {
                if (tryAirPlay2) {
                    val client = AirPlay2Client(
                        host = device.host,
                        port = device.airplay2Port,
                        identity = identity,
                        txt = device.airplay2Txt,
                        credentials = HapCredentials.deserialize(prefs.get(pairingKey, null)),
                        pin = pin,
                        password = password,
                        initialVolumeDb = volDb,
                        ptpMaster = ptpMaster,
                        listener = listener,
                        onPaired = { creds -> prefs.put(pairingKey, creds.serialize()) },
                        onCredentialsRejected = { prefs.remove(pairingKey) },
                    )
                    try {
                        client.connect()
                        return client to fellBackToRaop
                    } catch (e: AirPlayAuthRequiredException) {
                        throw e
                    } catch (e: AirPlayBusyException) {
                        throw e
                    } catch (e: Exception) {
                        if (device.raopPort > 0) {
                            System.err.println("[DesktopAirPlayController] ${device.name}: AirPlay 2 failed (${e.message}); falling back to RAOP on port ${device.raopPort}")
                            tryAirPlay2 = false
                            fellBackToRaop = true
                            val raop = RaopClient(
                                host = device.host,
                                port = device.raopPort,
                                identity = identity,
                                txt = device.raopTxt.ifEmpty { FALLBACK_RAOP_TXT },
                                receiverMac = device.mac,
                                password = password,
                                legacyPaired = prefs.getBoolean(legacyKey, false),
                                initialVolumeDb = volDb,
                                listener = listener,
                            )
                            raop.connect()
                            return raop to true
                        }
                        throw e
                    }
                } else {
                    val raop = RaopClient(
                        host = device.host,
                        port = device.raopPort.takeIf { it > 0 } ?: device.airplay2Port,
                        identity = identity,
                        txt = device.raopTxt.ifEmpty { FALLBACK_RAOP_TXT },
                        receiverMac = device.mac,
                        password = password,
                        legacyPaired = prefs.getBoolean(legacyKey, false),
                        initialVolumeDb = volDb,
                        listener = listener,
                    )
                    raop.connect()
                    return raop to fellBackToRaop
                }
            } catch (e: AirPlayAuthRequiredException) {
                AirPlayLog.i(TAG, "${device.name} requires ${e.kind}: ${e.message}")
                if (e.kind == AirPlayAuthRequiredException.Kind.PIN && !tryAirPlay2) {
                    prefs.remove(legacyKey)
                    runCatching {
                        RaopClient(
                            device.host,
                            device.raopPort.takeIf { it > 0 } ?: device.airplay2Port,
                            identity,
                        ).requestPinDisplay()
                    }
                }
                val secret = requestSecret(device, e.kind) ?: return null to fellBackToRaop
                when (e.kind) {
                    AirPlayAuthRequiredException.Kind.PASSWORD -> {
                        password = secret
                        prefs.put(pwKey, secret)
                    }
                    AirPlayAuthRequiredException.Kind.PIN -> {
                        if (tryAirPlay2) {
                            pin = secret
                        } else {
                            RaopClient(
                                device.host,
                                device.raopPort.takeIf { it > 0 } ?: device.airplay2Port,
                                identity,
                            ).pairWithPin(secret)
                            prefs.putBoolean(legacyKey, true)
                        }
                    }
                }
            }
        }
        throw AirPlayAuthRequiredException(
            AirPlayAuthRequiredException.Kind.PASSWORD,
            device.host,
            "Authentication failed after multiple attempts",
        )
    }

    private suspend fun requestSecret(
        device: AirPlayDevice,
        kind: AirPlayAuthRequiredException.Kind,
    ): String? = promptMutex.withLock {
        val deferred = CompletableDeferred<String?>()
        pendingSecretDeferred = deferred
        _pairingPrompt.value = PairingPrompt(device.host, device.name, kind)
        try {
            withTimeoutOrNull(120_000L) { deferred.await() }
        } finally {
            if (pendingSecretDeferred === deferred) pendingSecretDeferred = null
            _pairingPrompt.value = null
        }
    }

    private suspend fun teardownActiveSession() {
        isStreaming = false
        val streamer = activeStreamer
        activeStreamer = null
        if (streamer != null) {
            withContext(NonCancellable) {
                runCatching { streamer.teardown() }
                runCatching { streamer.close() }
            }
        }
    }

    /** Lets the speaker's own buttons reach back to us; [peerHost] picks the adapter to announce it on. */
    private fun startDacpServer(peerHost: String) {
        if (dacpServer != null) return
        val identity = senderIdentity
        val server = DacpServer(identity.activeRemote) { cmd ->
            val mapped = when (cmd) {
                is DacpServer.Command.Play -> "play"
                is DacpServer.Command.Pause -> "pause"
                is DacpServer.Command.PlayPause -> "playpause"
                is DacpServer.Command.Stop -> "pause"
                is DacpServer.Command.Next -> "nextitem"
                is DacpServer.Command.Previous -> "previtem"
                is DacpServer.Command.VolumeUp -> "volumeup"
                is DacpServer.Command.VolumeDown -> "volumedown"
                is DacpServer.Command.MuteToggle -> "mutetoggle"
                is DacpServer.Command.SetVolume -> {
                    val pct = if (cmd.isPercent) (cmd.value / 100.0).toFloat() else AirPlayVolume.dbToPercent(cmd.value) / 100f
                    _volume.value = pct.coerceIn(0f, 1f)
                    prefs.putFloat(KEY_RECEIVER_VOLUME, _volume.value)
                    delegate?.onAirPlayVolumeChanged()
                    return@DacpServer
                }
                is DacpServer.Command.ShuffleToggle, is DacpServer.Command.RepeatAdvance -> return@DacpServer
            }
            delegate?.onAirPlayRemoteCommand(mapped)
        }
        val port = server.start()
        if (port <= 0) return
        dacpServer = server

        scope.launch {
            runCatching {
                // Announced on the adapter the speaker is reached through: the first one found was often
                // a virtual or link-local one on Windows, which the speaker can't answer.
                val localAddr = LocalAddress.forPeer(peerHost) ?: RaopUtils.getLocalIpAddress() ?: InetAddress.getLocalHost()
                // Named, so JmDNS skips a reverse DNS lookup that can take seconds per adapter.
                val dns = JmDNS.create(localAddr, MDNS_HOST_NAME)
                dacpJmDns = dns
                val info = ServiceInfo.create(
                    "_dacp._tcp.local.",
                    "iTunes_Ctrl_${identity.dacpId}",
                    port,
                    0,
                    0,
                    mapOf("txtvers" to "1", "Ver" to "131073", "DbId" to "63B5E5C0C201542E", "OSsi" to "0x1F5"),
                )
                dacpServiceInfo = info
                dns.registerService(info)
            }
        }
    }

    private fun stopDacpServer() {
        dacpServiceInfo?.let { info -> runCatching { dacpJmDns?.unregisterService(info) } }
        dacpServiceInfo = null
        runCatching { dacpJmDns?.close() }
        dacpJmDns = null
        dacpServer?.stop()
        dacpServer = null
    }

    private fun loadOrCreateIdentity(): AirPlaySenderIdentity {
        val deviceId = prefs.get(KEY_DEVICE_ID, null) ?: run {
            val mac = ByteArray(6).also { SecureRandom().nextBytes(it) }
            mac[0] = (mac[0].toInt() and 0xFE or 0x02).toByte()
            val formatted = mac.joinToString(":") { "%02X".format(it) }
            prefs.put(KEY_DEVICE_ID, formatted)
            formatted
        }
        val dacpId = prefs.get(KEY_DACP_ID, null) ?: run {
            val bytes = ByteArray(8).also { SecureRandom().nextBytes(it) }
            val hex = bytes.joinToString("") { "%02X".format(it) }
            prefs.put(KEY_DACP_ID, hex)
            hex
        }
        val activeRemote = prefs.get(KEY_ACTIVE_REMOTE, null)?.takeIf { it.isNotBlank() } ?: run {
            val id = "%08X".format(SecureRandom().nextInt())
            prefs.put(KEY_ACTIVE_REMOTE, id)
            id
        }
        val pairingSeed = prefs.get(KEY_PAIRING_SEED, null)?.let { hex ->
            runCatching { hex.chunked(2).map { it.toInt(16).toByte() }.toByteArray() }.getOrNull()
        } ?: run {
            val seed = ByteArray(32).also { SecureRandom().nextBytes(it) }
            prefs.put(KEY_PAIRING_SEED, seed.joinToString("") { "%02x".format(it) })
            seed
        }
        val pairingId = prefs.get(KEY_PAIRING_ID, null) ?: run {
            val uuid = UUID.randomUUID().toString().uppercase()
            prefs.put(KEY_PAIRING_ID, uuid)
            uuid
        }
        val hostname = runCatching { InetAddress.getLocalHost().hostName }.getOrDefault("Ondelo Desktop")
        return AirPlaySenderIdentity(
            deviceId = deviceId,
            dacpId = dacpId,
            activeRemote = activeRemote,
            name = hostname,
            model = "Desktop",
            pairingSeed = pairingSeed,
            pairingId = pairingId,
        )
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

    private fun sniffMime(bytes: ByteArray): String =
        if (bytes.size > 3 && bytes[0] == 0x89.toByte() && bytes[1] == 'P'.code.toByte()) {
            "image/png"
        } else {
            "image/jpeg"
        }

    private const val KEY_DEVICE_ID = "airplay_device_id"
    private const val KEY_DACP_ID = "airplay_dacp_id"
    private const val KEY_ACTIVE_REMOTE = "airplay_active_remote"
    private const val KEY_PAIRING_SEED = "airplay_pairing_seed"
    private const val KEY_PAIRING_ID = "airplay_pairing_id"
    private const val KEY_HAP_PAIRING_PREFIX = "airplay_hap_"
    private const val KEY_PASSWORD_PREFIX = "airplay_pw_"
    private const val KEY_RAOP_LEGACY_PREFIX = "airplay_raop_legacy_"
    private const val KEY_RECEIVER_VOLUME = "airplay_volume"
    private const val DEFAULT_VOLUME = 0.75f

    private val FALLBACK_RAOP_TXT = mapOf(
        "cn" to "0,1",
        "et" to "0,1",
        "tp" to "UDP",
        "sr" to "44100",
        "ss" to "16",
        "ch" to "2",
    )
}
