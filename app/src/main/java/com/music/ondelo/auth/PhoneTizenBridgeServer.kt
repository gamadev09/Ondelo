package com.music.ondelo.auth

import android.content.Context
import android.os.Build
import android.provider.Settings
import com.music.ondelo.data.canvas.CanvasRepository
import com.music.ondelo.data.innertube.Innertube
import com.music.ondelo.data.innertube.StreamResolver
import com.music.ondelo.data.model.Song
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject

import org.json.JSONArray
import org.json.JSONObject
import java.io.BufferedReader
import java.io.InputStreamReader
import java.io.OutputStreamWriter
import java.net.Inet4Address
import java.net.NetworkInterface
import java.net.ServerSocket
import java.net.Socket
import java.net.URLDecoder
import android.os.SystemClock
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Local Wi-Fi HTTP bridge for Sonora TV on Samsung Tizen TVs (port 8767).
 *
 * Started by pairing, and from then on whenever the app starts ([resumeIfPaired]).
 * A paired TV keeps a request open on `/remote/poll`, which is how this phone knows
 * the TV is there to list in the AirPlay picker ([tvs]) and how commands reach it
 * the moment they are sent; see [com.music.ondelo.playback.dlna.DlnaController] for
 * the playback session itself.
 */
object PhoneTizenBridgeServer {
    const val PORT = 8767

    private val running = AtomicBoolean(false)
    @Volatile private var serverSocket: ServerSocket? = null
    @Volatile private var acceptThread: Thread? = null
    @Volatile private var appContext: Context? = null
    @Volatile private var onPairedCallback: (() -> Unit)? = null

    private val pendingByHost = ConcurrentHashMap<String, LinkedBlockingQueue<JSONObject>>()
    @Volatile var lastTvState: JSONObject? = null
        private set

    private fun queueFor(host: String): LinkedBlockingQueue<JSONObject> =
        pendingByHost.computeIfAbsent(host) { LinkedBlockingQueue() }

    /** A Sonora TV that has checked in with this phone. */
    data class OnlineTv(val host: String, val name: String, val lastSeenMs: Long) {
        /** A TV holds a poll open for [POLL_HOLD_MS]; missing two of those, it's gone. */
        val online: Boolean get() = SystemClock.elapsedRealtime() - lastSeenMs < POLL_HOLD_MS * 2 + 5_000
    }

    private val _tvs = MutableStateFlow<List<OnlineTv>>(emptyList())

    /** Sonora TVs seen on this network, for the AirPlay picker. Filter on [OnlineTv.online]. */
    val tvs: StateFlow<List<OnlineTv>> = _tvs.asStateFlow()

    /** What the TV's own buttons ask of this phone's player: play, pause, next, previous, seek. */
    @Volatile var onTvCommand: ((action: String, positionMs: Long?) -> Unit)? = null

    private const val POLL_HOLD_MS = 15_000L

    fun start(context: Context, onPaired: (() -> Unit)? = null) {
        appContext = context.applicationContext
        onPairedCallback = onPaired
        if (running.getAndSet(true)) return

        val thread = Thread({
            try {
                val ss = ServerSocket(PORT).apply { reuseAddress = true }
                serverSocket = ss
                while (running.get() && !ss.isClosed) {
                    val client = try {
                        ss.accept()
                    } catch (_: Exception) {
                        break
                    }
                    Thread({ handleClient(client) }, "TizenBridgeClient").start()
                }
            } catch (_: Exception) {
                running.set(false)
            }
        }, "PhoneTizenBridgeServer")
        thread.isDaemon = true
        acceptThread = thread
        thread.start()
    }

    /**
     * Starts the bridge if a TV has ever been paired with this phone, so the TV keeps
     * working after an app update, a reboot or the process being killed: it needs this
     * phone for its tokens on every song.
     */
    fun resumeIfPaired(context: Context) {
        if (prefs(context).getBoolean(KEY_TV_PAIRED, false)) start(context)
    }

    /** Remembers that a TV is paired, for [resumeIfPaired]. */
    fun markPaired(context: Context) {
        prefs(context).edit().putBoolean(KEY_TV_PAIRED, true).apply()
    }

    private fun prefs(context: Context) =
        context.applicationContext.getSharedPreferences("tizen_bridge", Context.MODE_PRIVATE)

    private const val KEY_TV_PAIRED = "tv_paired"

    fun stop() {
        running.set(false)
        onPairedCallback = null
        try {
            serverSocket?.close()
        } catch (_: Exception) {
        }
        serverSocket = null
        acceptThread = null
    }

    /**
     * Sends [action] to the TV at [host] with its next poll.
     *
     * @param replace drops any [action] still waiting first: for state that only matters
     *   as it is now, like a sync point or the volume, which would otherwise queue up
     *   behind a TV that is slow to collect them.
     */
    fun enqueueCommand(host: String, action: String, extras: Map<String, Any?> = emptyMap(), replace: Boolean = false) {
        val obj = JSONObject().apply {
            put("action", action)
            extras.forEach { (k, v) -> if (v != null) put(k, v) }
        }
        val queue = queueFor(host)
        if (replace) queue.removeIf { it.optString("action") == action }
        queue.add(obj)
    }

    /** Drops whatever hasn't been collected yet for [host], so a new session doesn't start with the last one's. */
    fun clearCommands(host: String) {
        pendingByHost[host]?.clear()
    }

    fun getLocalIpv4(): String? {
        return try {
            val interfaces = NetworkInterface.getNetworkInterfaces() ?: return null
            for (iface in interfaces) {
                if (!iface.isUp || iface.isLoopback) continue
                for (addr in iface.inetAddresses) {
                    if (addr is Inet4Address && !addr.isLoopbackAddress) {
                        val ip = addr.hostAddress ?: continue
                        if (TvPairingCrypto.isPrivateLanIpv4(ip)) return ip
                    }
                }
            }
            null
        } catch (_: Exception) {
            null
        }
    }

    private fun getDeviceName(ctx: Context): String {
        val globalName = runCatching {
            Settings.Global.getString(ctx.contentResolver, "device_name")
        }.getOrNull()?.takeIf { it.isNotBlank() }
        return globalName ?: "${Build.MANUFACTURER} ${Build.MODEL}".trim()
    }

    private fun handleClient(socket: Socket) {
        socket.use { s ->
            s.soTimeout = 5_000
            val reader = BufferedReader(InputStreamReader(s.getInputStream(), Charsets.UTF_8))
            val requestLine = reader.readLine() ?: return
            val parts = requestLine.split(" ")
            if (parts.size < 2) return
            val method = parts[0].uppercase()
            val path = parts[1].substringBefore('?')
            val query = parts[1].substringAfter('?', "").split('&').mapNotNull { pair ->
                val key = pair.substringBefore('=').takeIf { it.isNotEmpty() } ?: return@mapNotNull null
                runCatching {
                    URLDecoder.decode(key, "UTF-8") to URLDecoder.decode(pair.substringAfter('=', ""), "UTF-8")
                }.getOrNull()
            }.toMap()

            var contentLength = 0
            var range: String? = null

            while (true) {
                val line = reader.readLine() ?: break
                if (line.isEmpty()) break
                if (line.startsWith("Content-Length:", ignoreCase = true)) {
                    contentLength = line.substringAfter(':').trim().toIntOrNull() ?: 0
                } else if (line.startsWith("Range:", ignoreCase = true)) {
                    range = line.substringAfter(':').trim()
                }

            }

            val body = if (contentLength > 0 && contentLength < 65_536) {
                val buf = CharArray(contentLength)
                var read = 0
                while (read < contentLength) {
                    val n = reader.read(buf, read, contentLength - read)
                    if (n <= 0) break
                    read += n
                }
                String(buf, 0, read)
            } else {
                ""
            }

            if (method == "OPTIONS") {
                writeResponse(s, 204, "")
                return
            }

            val ctx = appContext
            when {
                method == "GET" && path == "/status" -> {
                    val store = ctx?.let { AuthStore(it) }
                    val hasCookie = !store?.activeSession?.cookie.isNullOrBlank()
                    val json = JSONObject().apply {
                        put("ok", true)
                        put("deviceName", ctx?.let { getDeviceName(it) } ?: "Ondelo Phone")
                        put("hasCookie", hasCookie)
                    }
                    writeResponse(s, 200, json.toString())
                }
                method == "POST" && path == "/pair" -> {
                    val store = ctx?.let { AuthStore(it) }
                    val cookie = store?.activeSession?.cookie.orEmpty()
                    if (cookie.isBlank()) {
                        writeResponse(s, 401, JSONObject().put("error", "Phone is not signed in").toString())
                    } else {
                        val json = JSONObject().apply {
                            put("ok", true)
                            put("cookie", cookie)
                            put("deviceName", ctx?.let { getDeviceName(it) } ?: "Ondelo Phone")
                        }
                        writeResponse(s, 200, json.toString())
                        ctx?.let { markPaired(it) }
                        onPairedCallback?.invoke()
                    }
                }
                // Held open until there's something to send (or POLL_HOLD_MS passes), so a
                // command reaches the TV the moment it's queued; the TV asks again at once.
                method == "GET" && path == "/remote/poll" -> {
                    val host = s.inetAddress?.hostAddress
                    if (host != null) sawTv(host, query["name"])
                    val arr = JSONArray()
                    if (host != null) {
                        val queue = queueFor(host)
                        queue.poll(POLL_HOLD_MS, TimeUnit.MILLISECONDS)?.let { arr.put(it) }
                        while (true) {
                            val cmd = queue.poll() ?: break
                            arr.put(cmd)
                        }
                        sawTv(host, query["name"])
                    }
                    writeResponse(s, 200, JSONObject().put("commands", arr).toString())
                }
                // The TV's own transport buttons and remote, for this phone's player.
                method == "POST" && path == "/remote/command" -> {
                    val cmd = runCatching { JSONObject(body) }.getOrNull()
                    val action = cmd?.optString("action").orEmpty()
                    val position = cmd?.takeIf { it.has("positionMs") }?.optLong("positionMs")
                    onTvCommand?.takeIf { action.isNotBlank() }?.invoke(action, position)
                    writeResponse(s, 200, JSONObject().put("ok", true).toString())
                }
                method == "POST" && path == "/remote/state" -> {
                    runCatching { lastTvState = JSONObject(body) }
                    writeResponse(s, 200, JSONObject().put("ok", true).toString())
                }
                // The song's audio itself, relayed: googlevideo stops a TV's own requests at
                // 1 MiB, and no token the TV can get changes that. See [TizenAudioRelay].
                (method == "GET" || method == "HEAD") && path.startsWith("/audio/") -> {
                    // A TV that asks for audio is a paired TV, also one paired before this was remembered.
                    ctx?.let { markPaired(it) }
                    val videoId = path.removePrefix("/audio/").trim()
                    if (videoId.isBlank()) {
                        writeResponse(s, 404, JSONObject().put("error", "Missing videoId").toString())
                    } else {
                        s.soTimeout = 30_000
                        TizenAudioRelay.serve(s, videoId, range, headOnly = method == "HEAD")
                    }
                }
                method == "GET" && path.startsWith("/stream/") -> {
                    val videoId = path.removePrefix("/stream/").trim()
                    if (videoId.isBlank()) {
                        writeResponse(s, 404, JSONObject().put("error", "Missing videoId").toString())
                    } else {
                        val resolved = runCatching {
                            runBlocking {
                                StreamResolver.resolveForDownload(videoId, maxKbps = 256, requireM4a = true).url
                            }
                        }.getOrElse {
                            runCatching { runBlocking { StreamResolver.resolve(videoId) } }.getOrNull()
                        }
                        if (resolved.isNullOrBlank()) {
                            writeResponse(s, 404, JSONObject().put("error", "Stream unavailable").toString())
                        } else {
                            writeResponse(
                                s,
                                200,
                                JSONObject().put("ok", true).put("url", resolved).toString(),
                            )
                        }
                    }
                }
                // A YouTube Music read made through this phone's signed-in session (see
                // [Innertube.relayForTv]): the TV can't attach the cookie itself.
                method == "POST" && path.startsWith("/yt/") -> {
                    val endpoint = path.removePrefix("/yt/")
                    val response = runCatching {
                        val request = Json.parseToJsonElement(body.ifBlank { "{}" }).jsonObject
                        runBlocking { Innertube.relayForTv(endpoint, request) }
                    }
                    response.onSuccess { writeResponse(s, 200, it.toString()) }
                        .onFailure {
                            writeResponse(s, 502, JSONObject().put("error", it.message ?: "Relay failed").toString())
                        }
                }                // The song's animated artwork, looked up the same way the phone's player does
                // (Apple, Tidal, the community index, Spotify). The TV can't make these calls
                // itself: Apple wants an Origin header and Spotify a session a TV doesn't have.
                // The clip's own URL is a public CDN link the TV plays directly.
                method == "GET" && path == "/canvas" -> {
                    val title = query["title"].orEmpty()
                    val artist = query["artist"].orEmpty()
                    val clip = if (title.isBlank() || artist.isBlank()) null else runCatching {
                        runBlocking {
                            CanvasRepository.canvasFor(
                                Song(
                                    videoId = query["videoId"].orEmpty(),
                                    title = title,
                                    artist = artist,
                                    thumbnailUrl = null,
                                    albumName = query["album"]?.takeIf { it.isNotBlank() },
                                ),
                            )
                        }
                    }.getOrNull()
                    if (clip == null) {
                        writeResponse(s, 404, JSONObject().put("error", "No animated artwork").toString())
                    } else {
                        val json = JSONObject().apply {
                            put("ok", true)
                            put("url", clip.url)
                            clip.fallbackUrl?.let { put("fallbackUrl", it) }
                            put("source", clip.source.name)
                        }
                        writeResponse(s, 200, json.toString())
                    }
                }
                else -> {
                    writeResponse(s, 404, JSONObject().put("error", "Not found").toString())
                }
            }
        }
    }

    private fun sawTv(host: String, name: String?) {
        val now = SystemClock.elapsedRealtime()
        _tvs.update { list ->
            val label = name?.takeIf { it.isNotBlank() }
                ?: list.firstOrNull { it.host == host }?.name
                ?: "Ondelo TV"
            list.filter { it.host != host && it.online } + OnlineTv(host, label, now)
        }
    }

    private fun writeResponse(socket: Socket, status: Int, body: String) {
        val statusText = when (status) {
            200 -> "OK"
            204 -> "No Content"
            401 -> "Unauthorized"
            502 -> "Bad Gateway"
            else -> "Not Found"
        }
        val bytes = body.toByteArray(Charsets.UTF_8)
        val writer = OutputStreamWriter(socket.getOutputStream(), Charsets.UTF_8)
        writer.write("HTTP/1.1 $status $statusText\r\n")
        writer.write("Access-Control-Allow-Origin: *\r\n")
        writer.write("Access-Control-Allow-Methods: GET, POST, OPTIONS\r\n")
        writer.write("Access-Control-Allow-Headers: Content-Type\r\n")
        writer.write("Content-Type: application/json; charset=utf-8\r\n")
        writer.write("Content-Length: ${bytes.size}\r\n")
        writer.write("Connection: close\r\n\r\n")
        writer.flush()
        if (bytes.isNotEmpty()) {
            socket.getOutputStream().write(bytes)
            socket.getOutputStream().flush()
        }
    }
}
