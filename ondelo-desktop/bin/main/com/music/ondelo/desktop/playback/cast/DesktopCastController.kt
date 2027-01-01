package com.music.ondelo.desktop.playback.cast

import kotlinx.coroutines.CompletableDeferred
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
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import java.io.ByteArrayOutputStream
import java.io.DataInputStream
import java.io.DataOutputStream
import java.net.InetSocketAddress
import java.security.SecureRandom
import java.security.cert.X509Certificate
import java.util.concurrent.atomic.AtomicInteger
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLSocket
import javax.net.ssl.X509TrustManager

data class CastDevice(
    val id: String,
    val name: String,
    val host: String,
    val port: Int = 8009,
    val model: String? = null,
)

/**
 * Pure-JVM CastV2 (TLS + Protobuf CastMessage + Default Media Receiver CC1AD845)
 * controller for casting audio URLs to Chromecast / Google Cast devices.
 */
object DesktopCastController {
    private const val APP_ID_DEFAULT_MEDIA_RECEIVER = "CC1AD845"
    private const val SOURCE_ID = "sender-0"
    private const val RECEIVER_ID = "receiver-0"

    private const val NS_CONNECTION = "urn:x-cast:com.google.cast.tp.connection"
    private const val NS_HEARTBEAT = "urn:x-cast:com.google.cast.tp.heartbeat"
    private const val NS_RECEIVER = "urn:x-cast:com.google.cast.receiver"
    private const val NS_MEDIA = "urn:x-cast:com.google.cast.media"

    data class State(
        val connectedId: String? = null,
        val connectedName: String? = null,
        val connectingId: String? = null,
        val isPlaying: Boolean = false,
        val positionMs: Long = 0L,
        val durationMs: Long = 0L,
        val error: String? = null,
    ) {
        val connected: Boolean get() = connectedId != null
        val connecting: Boolean get() = connectingId != null
    }

    data class MediaItem(
        val streamUrl: String,
        val contentType: String = "audio/mp4",
        val title: String,
        val artist: String,
        val artworkUrl: String? = null,
        val startPositionSec: Double = 0.0,
    )

    interface PlaybackDelegate {
        fun onCastConnected()
        fun onCastDisconnected()
        fun onCastMediaStatus(isPlaying: Boolean, positionMs: Long, durationMs: Long)
        fun onCastTrackFinished()
        fun onCastVolumeChanged(volume: Float)
    }

    private val _state = MutableStateFlow(State())
    val state: StateFlow<State> = _state.asStateFlow()

    private val _volume = MutableStateFlow(0.75f)
    val volume: StateFlow<Float> = _volume.asStateFlow()

    @Volatile
    var isCasting: Boolean = false
        private set

    /** The device being cast to, so each song can be sent to it without looking for it on the network again. */
    @Volatile
    var connectedDevice: CastDevice? = null
        private set

    @Volatile private var delegate: PlaybackDelegate? = null
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val json = Json { ignoreUnknownKeys = true }
    private val requestIdGen = AtomicInteger(1)
    private val writeLock = Any()

    @Volatile private var socket: SSLSocket? = null
    @Volatile private var input: DataInputStream? = null
    @Volatile private var output: DataOutputStream? = null
    @Volatile private var transportId: String? = null
    @Volatile private var sessionId: String? = null
    @Volatile private var mediaSessionId: Int? = null
    @Volatile private var pendingTransportReady: CompletableDeferred<String?>? = null
    @Volatile private var lastKnownPlayerState: String? = null

    private var connectJob: Job? = null
    private var readerJob: Job? = null
    private var heartbeatJob: Job? = null
    private var statusPollJob: Job? = null

    private val trustAllSslContext: SSLContext by lazy {
        val tm = object : X509TrustManager {
            override fun checkClientTrusted(chain: Array<X509Certificate>, authType: String) = Unit
            override fun checkServerTrusted(chain: Array<X509Certificate>, authType: String) = Unit
            override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
        }
        SSLContext.getInstance("TLS").apply {
            init(null, arrayOf(tm), SecureRandom())
        }
    }

    fun setDelegate(playbackDelegate: PlaybackDelegate?) {
        delegate = playbackDelegate
    }

    fun connectAndLoad(device: CastDevice, initialMedia: MediaItem?) {
        connectJob?.cancel()
        connectJob = scope.launch {
            teardownSocket(sendStop = false)
            _state.update {
                it.copy(
                    connectingId = device.id,
                    connectedId = null,
                    connectedName = null,
                    error = null,
                )
            }
            try {
                val sslSock = (trustAllSslContext.socketFactory.createSocket() as SSLSocket).apply {
                    soTimeout = 15_000
                    connect(InetSocketAddress(device.host, device.port), 5_000)
                    startHandshake()
                }
                socket = sslSock
                input = DataInputStream(sslSock.inputStream)
                output = DataOutputStream(sslSock.outputStream)

                startReaderLoop()
                startHeartbeatLoop()

                sendJson(SOURCE_ID, RECEIVER_ID, NS_CONNECTION, buildJsonObject {
                    put("type", "CONNECT")
                    put("origin", buildJsonObject {})
                })

                val ready = CompletableDeferred<String?>()
                pendingTransportReady = ready
                sendJson(SOURCE_ID, RECEIVER_ID, NS_RECEIVER, buildJsonObject {
                    put("type", "LAUNCH")
                    put("appId", APP_ID_DEFAULT_MEDIA_RECEIVER)
                    put("requestId", requestIdGen.getAndIncrement())
                })

                val tid = withTimeoutOrNull(10_000L) { ready.await() }
                    ?: throw IllegalStateException("Timed out launching Default Media Receiver on ${device.name}")
                transportId = tid

                sendJson(SOURCE_ID, tid, NS_CONNECTION, buildJsonObject {
                    put("type", "CONNECT")
                    put("origin", buildJsonObject {})
                })

                isCasting = true
                connectedDevice = device
                _state.update {
                    it.copy(
                        connectingId = null,
                        connectedId = device.id,
                        connectedName = device.name,
                        error = null,
                    )
                }
                delegate?.onCastConnected()
                startStatusPolling()

                if (initialMedia != null) {
                    loadMedia(initialMedia)
                }
            } catch (e: Exception) {
                System.err.println("[DesktopCastController] Connect failed for ${device.name}: ${e.message}")
                teardownSocket(sendStop = false)
                isCasting = false
                connectedDevice = null
                _state.update {
                    it.copy(
                        connectingId = null,
                        connectedId = null,
                        connectedName = null,
                        error = e.message ?: "Cast connection failed",
                    )
                }
                delegate?.onCastDisconnected()
            }
        }
    }

    fun loadMedia(item: MediaItem) {
        val tid = transportId ?: return
        scope.launch {
            mediaSessionId = null
            lastKnownPlayerState = null
            val mediaObj = buildJsonObject {
                put("contentId", item.streamUrl)
                put("streamType", "BUFFERED")
                put("contentType", item.contentType)
                put("metadata", buildJsonObject {
                    put("metadataType", 3) // MusicTrackMediaMetadata
                    put("title", item.title)
                    put("artist", item.artist)
                    if (!item.artworkUrl.isNullOrBlank()) {
                        put("images", buildJsonArray {
                            add(buildJsonObject { put("url", item.artworkUrl) })
                        })
                    }
                })
            }
            sendJson(SOURCE_ID, tid, NS_MEDIA, buildJsonObject {
                put("type", "LOAD")
                put("requestId", requestIdGen.getAndIncrement())
                put("autoplay", true)
                put("currentTime", item.startPositionSec)
                put("media", mediaObj)
            })
        }
    }

    fun play() {
        val tid = transportId ?: return
        val msid = mediaSessionId ?: return
        scope.launch {
            sendJson(SOURCE_ID, tid, NS_MEDIA, buildJsonObject {
                put("type", "PLAY")
                put("requestId", requestIdGen.getAndIncrement())
                put("mediaSessionId", msid)
            })
        }
    }

    fun pause() {
        val tid = transportId ?: return
        val msid = mediaSessionId ?: return
        scope.launch {
            sendJson(SOURCE_ID, tid, NS_MEDIA, buildJsonObject {
                put("type", "PAUSE")
                put("requestId", requestIdGen.getAndIncrement())
                put("mediaSessionId", msid)
            })
        }
    }

    fun seek(positionSec: Double) {
        val tid = transportId ?: return
        val msid = mediaSessionId ?: return
        scope.launch {
            sendJson(SOURCE_ID, tid, NS_MEDIA, buildJsonObject {
                put("type", "SEEK")
                put("requestId", requestIdGen.getAndIncrement())
                put("mediaSessionId", msid)
                put("currentTime", positionSec.coerceAtLeast(0.0))
            })
        }
    }

    fun setVolume(fraction: Float) {
        val clamped = fraction.coerceIn(0f, 1f)
        _volume.value = clamped
        if (!isCasting) return
        scope.launch {
            sendJson(SOURCE_ID, RECEIVER_ID, NS_RECEIVER, buildJsonObject {
                put("type", "SET_VOLUME")
                put("requestId", requestIdGen.getAndIncrement())
                put("volume", buildJsonObject {
                    put("level", clamped.toDouble())
                })
            })
        }
    }

    fun disconnect() {
        val wasConnected = _state.value.connected || _state.value.connecting
        isCasting = false
        connectedDevice = null
        CastLanServer.clear()
        connectJob?.cancel()
        connectJob = null
        _state.update {
            it.copy(
                connectedId = null,
                connectedName = null,
                connectingId = null,
                isPlaying = false,
                error = null,
            )
        }
        if (wasConnected) {
            delegate?.onCastDisconnected()
        }
        scope.launch {
            withContext(NonCancellable) {
                teardownSocket(sendStop = true)
            }
        }
    }

    private fun startReaderLoop() {
        readerJob?.cancel()
        readerJob = scope.launch {
            val dis = input ?: return@launch
            try {
                while (isActive) {
                    val len = dis.readInt()
                    if (len <= 0 || len > 1_048_576) break
                    val buf = ByteArray(len)
                    dis.readFully(buf)
                    val msg = decodeCastMessage(buf) ?: continue
                    handleIncomingMessage(msg)
                }
            } catch (_: Exception) {
                if (isCasting) {
                    disconnect()
                }
            }
        }
    }

    private fun startHeartbeatLoop() {
        heartbeatJob?.cancel()
        heartbeatJob = scope.launch {
            while (isActive) {
                delay(5_000L)
                runCatching {
                    sendJson(SOURCE_ID, RECEIVER_ID, NS_HEARTBEAT, buildJsonObject {
                        put("type", "PING")
                    })
                }
            }
        }
    }

    private fun startStatusPolling() {
        statusPollJob?.cancel()
        statusPollJob = scope.launch {
            while (isActive && isCasting) {
                delay(1_000L)
                val tid = transportId ?: continue
                runCatching {
                    sendJson(SOURCE_ID, tid, NS_MEDIA, buildJsonObject {
                        put("type", "GET_STATUS")
                        put("requestId", requestIdGen.getAndIncrement())
                    })
                }
            }
        }
    }

    private fun handleIncomingMessage(msg: CastMessage) {
        val payload = msg.payloadUtf8 ?: return
        val obj = runCatching { json.parseToJsonElement(payload).jsonObject }.getOrNull() ?: return
        val type = obj["type"]?.jsonPrimitive?.content ?: return

        when (msg.namespace) {
            NS_HEARTBEAT -> {
                if (type == "PING") {
                    runCatching {
                        sendJson(SOURCE_ID, msg.sourceId, NS_HEARTBEAT, buildJsonObject { put("type", "PONG") })
                    }
                }
            }
            NS_RECEIVER -> {
                if (type == "RECEIVER_STATUS") {
                    val status = obj["status"]?.jsonObject ?: return
                    val volLevel = status["volume"]?.jsonObject?.get("level")?.jsonPrimitive?.doubleOrNull
                    if (volLevel != null) {
                        val f = volLevel.toFloat().coerceIn(0f, 1f)
                        if (kotlin.math.abs(f - _volume.value) >= 0.01f) {
                            _volume.value = f
                            delegate?.onCastVolumeChanged(f)
                        }
                    }
                    val apps = status["applications"] as? JsonArray ?: return
                    val app = apps.firstOrNull()?.jsonObject ?: return
                    val sid = app["sessionId"]?.jsonPrimitive?.content
                    val tid = app["transportId"]?.jsonPrimitive?.content
                    if (sid != null) sessionId = sid
                    if (tid != null) {
                        transportId = tid
                        pendingTransportReady?.complete(tid)
                    }
                }
            }
            NS_MEDIA -> {
                if (type == "MEDIA_STATUS") {
                    val statuses = obj["status"]?.jsonArray ?: return
                    val st = statuses.firstOrNull()?.jsonObject ?: return
                    st["mediaSessionId"]?.jsonPrimitive?.intOrNull?.let { mediaSessionId = it }
                    val playerState = st["playerState"]?.jsonPrimitive?.content
                    val idleReason = st["idleReason"]?.jsonPrimitive?.content
                    val currentTimeSec = st["currentTime"]?.jsonPrimitive?.doubleOrNull ?: 0.0
                    val durationSec = st["media"]?.jsonObject?.get("duration")?.jsonPrimitive?.doubleOrNull

                    val playing = playerState == "PLAYING" || playerState == "BUFFERING"
                    val posMs = (currentTimeSec * 1000.0).toLong().coerceAtLeast(0L)
                    val durMs = durationSec?.let { (it * 1000.0).toLong().coerceAtLeast(0L) } ?: _state.value.durationMs

                    _state.update {
                        it.copy(isPlaying = playing, positionMs = posMs, durationMs = durMs)
                    }
                    delegate?.onCastMediaStatus(playing, posMs, durMs)

                    if (playerState == "IDLE" && idleReason == "FINISHED" && lastKnownPlayerState != "IDLE") {
                        delegate?.onCastTrackFinished()
                    }
                    lastKnownPlayerState = playerState
                }
            }
        }
    }

    private fun teardownSocket(sendStop: Boolean) {
        readerJob?.cancel()
        readerJob = null
        heartbeatJob?.cancel()
        heartbeatJob = null
        statusPollJob?.cancel()
        statusPollJob = null
        pendingTransportReady?.complete(null)
        pendingTransportReady = null

        val sid = sessionId
        if (sendStop && sid != null) {
            runCatching {
                sendJson(SOURCE_ID, RECEIVER_ID, NS_RECEIVER, buildJsonObject {
                    put("type", "STOP")
                    put("sessionId", sid)
                    put("requestId", requestIdGen.getAndIncrement())
                })
            }
        }
        transportId = null
        sessionId = null
        mediaSessionId = null
        runCatching { socket?.close() }
        socket = null
        input = null
        output = null
    }

    private fun sendJson(sourceId: String, destinationId: String, namespace: String, obj: JsonObject) {
        val dos = output ?: return
        val encoded = encodeCastMessage(
            CastMessage(
                sourceId = sourceId,
                destinationId = destinationId,
                namespace = namespace,
                payloadUtf8 = obj.toString(),
            ),
        )
        synchronized(writeLock) {
            dos.writeInt(encoded.size)
            dos.write(encoded)
            dos.flush()
        }
    }

    private data class CastMessage(
        val sourceId: String,
        val destinationId: String,
        val namespace: String,
        val payloadUtf8: String?,
    )

    private fun encodeCastMessage(msg: CastMessage): ByteArray {
        val out = ByteArrayOutputStream()
        // 1: protocol_version = 0 (varint)
        out.write(0x08); out.write(0x00)
        // 2: source_id
        writeLengthDelimited(out, 0x12, msg.sourceId.toByteArray(Charsets.UTF_8))
        // 3: destination_id
        writeLengthDelimited(out, 0x1A, msg.destinationId.toByteArray(Charsets.UTF_8))
        // 4: namespace
        writeLengthDelimited(out, 0x22, msg.namespace.toByteArray(Charsets.UTF_8))
        // 5: payload_type = 0 (STRING)
        out.write(0x28); out.write(0x00)
        // 6: payload_utf8
        msg.payloadUtf8?.let {
            writeLengthDelimited(out, 0x32, it.toByteArray(Charsets.UTF_8))
        }
        return out.toByteArray()
    }

    private fun writeLengthDelimited(out: ByteArrayOutputStream, tag: Int, data: ByteArray) {
        out.write(tag)
        var v = data.size
        while ((v and 0x7F.inv()) != 0) {
            out.write((v and 0x7F) or 0x80)
            v = v ushr 7
        }
        out.write(v)
        out.write(data)
    }

    private fun decodeCastMessage(bytes: ByteArray): CastMessage? {
        var idx = 0
        var sourceId = ""
        var destId = ""
        var ns = ""
        var payloadUtf8: String? = null

        fun readVarint(): Int {
            var res = 0
            var shift = 0
            while (idx < bytes.size) {
                val b = bytes[idx++].toInt() and 0xFF
                res = res or ((b and 0x7F) shl shift)
                if ((b and 0x80) == 0) break
                shift += 7
            }
            return res
        }

        while (idx < bytes.size) {
            val tag = readVarint()
            val fieldNum = tag ushr 3
            val wireType = tag and 0x07
            when (wireType) {
                0 -> readVarint()
                2 -> {
                    val len = readVarint()
                    if (len < 0 || idx + len > bytes.size) return null
                    val str = String(bytes, idx, len, Charsets.UTF_8)
                    idx += len
                    when (fieldNum) {
                        2 -> sourceId = str
                        3 -> destId = str
                        4 -> ns = str
                        6 -> payloadUtf8 = str
                    }
                }
                else -> return null
            }
        }
        return CastMessage(sourceId, destId, ns, payloadUtf8)
    }
}
