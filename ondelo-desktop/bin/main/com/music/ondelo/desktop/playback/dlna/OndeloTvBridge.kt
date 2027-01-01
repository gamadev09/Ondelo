package com.music.ondelo.desktop.playback.dlna

import com.music.ondelo.data.innertube.Innertube
import com.music.ondelo.desktop.DesktopAnimatedArtworkResolver
import com.music.ondelo.desktop.LocalAddress
import com.music.ondelo.desktop.storedClip
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.longOrNull
import kotlinx.serialization.json.put
import java.io.BufferedReader
import java.io.File
import java.io.RandomAccessFile
import java.net.URLEncoder
import java.io.InputStreamReader
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.URLDecoder
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/**
 * The computer's side of Sonora TV on Samsung Tizen TVs: the same LAN bridge (port 8767)
 * the Android app runs, so a TV pairs with this computer exactly as with a phone.
 *
 * A paired TV keeps a request open on `/remote/poll`. That is how this computer knows the
 * TV is there, to list it under Output ([tvs]), and how commands reach it the moment they
 * are sent. The playback session itself is [DesktopDlnaController]'s.
 *
 * Routes: `/status` and `/pair` (pairing), `/remote/poll` and `/remote/command` (the session),
 * `/canvas` (animated artwork for the song on the TV).
 */
object SonoraTvBridge {
    const val PORT = 8767

    /** A Sonora TV that has checked in with this computer. */
    data class OnlineTv(val host: String, val name: String, val lastSeenMs: Long) {
        /** A TV holds a poll open for [POLL_HOLD_MS]; missing two of those, it's gone. */
        val online: Boolean get() = System.currentTimeMillis() - lastSeenMs < POLL_HOLD_MS * 2 + 5_000
    }

    private val _tvs = MutableStateFlow<List<OnlineTv>>(emptyList())

    /** Sonora TVs seen on this network. Filter on [OnlineTv.online]. */
    val tvs: StateFlow<List<OnlineTv>> = _tvs.asStateFlow()

    /** What the TV's own buttons ask of this computer's player: play, pause, toggle, next, previous, seek. */
    @Volatile var onTvCommand: ((action: String, positionMs: Long?) -> Unit)? = null

    private val running = AtomicBoolean(false)
    private val pendingByHost = ConcurrentHashMap<String, LinkedBlockingQueue<JsonObject>>()
    private val json = Json { ignoreUnknownKeys = true }

    private fun queueFor(host: String): LinkedBlockingQueue<JsonObject> =
        pendingByHost.computeIfAbsent(host) { LinkedBlockingQueue() }

    /** Listens for TVs. Safe to call more than once. */
    fun start() {
        if (running.getAndSet(true)) return
        Thread({
            try {
                ServerSocket(PORT).use { server ->
                    server.reuseAddress = true
                    while (running.get()) {
                        val client = runCatching { server.accept() }.getOrNull() ?: break
                        Thread({ handle(client) }, "SonoraTvBridgeClient").apply { isDaemon = true }.start()
                    }
                }
            } catch (e: Exception) {
                System.err.println("[SonoraTvBridge] Can't listen on $PORT: ${e.message}")
                running.set(false)
            }
        }, "SonoraTvBridge").apply { isDaemon = true }.start()
    }

    /**
     * Sends [action] to the TV at [host] with its next poll.
     *
     * @param replace drops any [action] still waiting first, for state that only matters as it
     *   is now (a sync point, the volume), which would otherwise queue up behind a slow TV.
     */
    fun enqueue(host: String, action: String, extras: Map<String, Any?> = emptyMap(), replace: Boolean = false) {
        val obj = buildJsonObject {
            put("action", action)
            extras.forEach { (k, v) ->
                when (v) {
                    null -> Unit
                    is JsonElement -> put(k, v)
                    is Number -> put(k, v)
                    is Boolean -> put(k, v)
                    else -> put(k, v.toString())
                }
            }
        }
        val queue = queueFor(host)
        if (replace) queue.removeIf { it["action"]?.jsonPrimitive?.contentOrNull == action }
        queue.add(obj)
    }

    /** Drops whatever hasn't been collected yet for [host], so a new session doesn't start with the last one's. */
    fun clear(host: String) {
        pendingByHost[host]?.clear()
    }

    private fun handle(socket: Socket) {
        socket.use { s ->
            try {
                s.soTimeout = 10_000
                val reader = BufferedReader(InputStreamReader(s.getInputStream(), Charsets.UTF_8))
                val requestLine = reader.readLine() ?: return
                val parts = requestLine.split(" ")
                if (parts.size < 2) return
                val method = parts[0]
                val target = parts[1]
                var contentLength = 0
                var rangeHeader: String? = null
                while (true) {
                    val line = reader.readLine() ?: break
                    if (line.isEmpty()) break
                    val colon = line.indexOf(':')
                    if (colon <= 0) continue
                    val name = line.substring(0, colon).trim()
                    val value = line.substring(colon + 1).trim()
                    if (name.equals("Content-Length", ignoreCase = true)) contentLength = value.toIntOrNull() ?: 0
                    if (name.equals("Range", ignoreCase = true)) rangeHeader = value
                }
                val body = if (contentLength > 0) {
                    val buf = CharArray(contentLength)
                    var read = 0
                    while (read < contentLength) {
                        val n = reader.read(buf, read, contentLength - read)
                        if (n < 0) break
                        read += n
                    }
                    String(buf, 0, read)
                } else {
                    ""
                }
                val path = target.substringBefore('?')
                val query = parseQuery(target.substringAfter('?', ""))
                val host = s.inetAddress?.hostAddress

                when {
                    method == "OPTIONS" -> respond(s, 204, "")
                    method == "GET" && path == "/status" -> respond(
                        s, 200,
                        buildJsonObject {
                            put("ok", true)
                            put("deviceName", computerName())
                            put("hasCookie", !Innertube.cookie.isNullOrBlank())
                        }.toString(),
                    )
                    // The TV keeps a cookie only for browsing, which Sonora TV no longer does;
                    // it still expects one to call the pairing done.
                    method == "POST" && path == "/pair" -> respond(
                        s, 200,
                        buildJsonObject {
                            put("ok", true)
                            put("cookie", Innertube.cookie?.takeIf { it.isNotBlank() } ?: "sonora-desktop")
                            put("deviceName", computerName())
                        }.toString(),
                    )
                    // Held open until there's something to send (or POLL_HOLD_MS passes), so a
                    // command reaches the TV at once; the TV asks again straight away.
                    method == "GET" && path == "/remote/poll" -> {
                        s.soTimeout = 0
                        if (host != null) sawTv(host, query["name"])
                        val commands = mutableListOf<JsonElement>()
                        if (host != null) {
                            val queue = queueFor(host)
                            queue.poll(POLL_HOLD_MS, TimeUnit.MILLISECONDS)?.let { commands += it }
                            while (true) commands += queue.poll() ?: break
                            sawTv(host, query["name"])
                        }
                        respond(s, 200, JsonObject(mapOf("commands" to JsonArray(commands))).toString())
                    }
                    method == "POST" && path == "/remote/command" -> {
                        val cmd = runCatching { json.parseToJsonElement(body).jsonObject }.getOrNull()
                        val action = cmd?.get("action")?.jsonPrimitive?.contentOrNull.orEmpty()
                        val position = cmd?.get("positionMs")?.jsonPrimitive?.longOrNull
                        if (action.isNotBlank()) onTvCommand?.invoke(action, position)
                        respond(s, 200, """{"ok":true}""")
                    }
                    // A TV still on an older build reports its own player here; nothing to do.
                    method == "POST" && path == "/remote/state" -> respond(s, 200, """{"ok":true}""")
                    method == "GET" && path == "/canvas" -> {
                        val title = query["title"].orEmpty()
                        val artist = query["artist"].orEmpty()
                        val url = if (title.isBlank() || artist.isBlank()) null else runCatching {
                            runBlocking {
                                DesktopAnimatedArtworkResolver.resolve(
                                    query["videoId"].orEmpty(), title, artist, query["album"]?.takeIf { it.isNotBlank() },
                                )
                            }
                        }.getOrNull()
                        if (url.isNullOrBlank()) {
                            respond(s, 404, """{"error":"No animated artwork"}""")
                        } else {
                            // The TV gets this computer's MP4 of the clip (/clip), and Apple's own
                            // link only to fall back on.
                            val here = host?.let { LocalAddress.forPeer(it)?.hostAddress }
                            val clip = here?.let { "http://$it:$PORT/clip.mp4?u=${URLEncoder.encode(url, Charsets.UTF_8)}" }
                            respond(
                                s, 200,
                                buildJsonObject {
                                    put("ok", true)
                                    put("url", clip ?: url)
                                    if (clip != null) put("fallbackUrl", url)
                                }.toString(),
                            )
                        }
                    }
                    method == "GET" && path == "/clip.mp4" -> serveClip(s, query["u"].orEmpty(), rangeHeader)
                    else -> respond(s, 404, """{"error":"Not found"}""")
                }
            } catch (_: Exception) {
            }
        }
    }

    /**
     * The animated cover as an MP4 file, made once by ffmpeg and kept (storedClip). Answers
     * byte ranges, which a TV's video player asks for.
     */
    private fun serveClip(socket: Socket, url: String, range: String?) {
        // Only Apple's clip CDN: this isn't a way to have the computer fetch anything for anyone.
        val host = runCatching { java.net.URI(url).host }.getOrNull().orEmpty()
        if (!url.startsWith("https://") || !host.endsWith(".apple.com")) {
            respond(socket, 404, """{"error":"Not found"}""")
            return
        }
        val file = storedClip(url)?.let(::File)?.takeIf { it.length() > 0L }
        if (file == null) {
            respond(socket, 404, """{"error":"No clip"}""")
            return
        }
        val total = file.length()
        val match = range?.let { Regex("""bytes=(\d*)-(\d*)""").find(it) }
        var start = 0L
        var end = total - 1
        if (match != null) {
            val (a, b) = match.destructured
            if (a.isNotEmpty()) {
                start = a.toLong()
                if (b.isNotEmpty()) end = minOf(b.toLong(), total - 1)
            } else if (b.isNotEmpty()) {
                start = maxOf(0L, total - b.toLong())
            }
        }
        if (start > end || start >= total) {
            socket.getOutputStream().apply {
                write("HTTP/1.1 416 Range Not Satisfiable\r\nContent-Range: bytes */$total\r\nConnection: close\r\n\r\n".toByteArray(Charsets.US_ASCII))
                flush()
            }
            return
        }
        val length = end - start + 1
        val head = buildString {
            append(if (match != null) "HTTP/1.1 206 Partial Content\r\n" else "HTTP/1.1 200 OK\r\n")
            append("Content-Type: video/mp4\r\n")
            append("Content-Length: $length\r\n")
            if (match != null) append("Content-Range: bytes $start-$end/$total\r\n")
            append("Accept-Ranges: bytes\r\n")
            append("Cache-Control: max-age=86400\r\n")
            append("Access-Control-Allow-Origin: *\r\n")
            append("Connection: close\r\n\r\n")
        }
        val out = socket.getOutputStream()
        out.write(head.toByteArray(Charsets.US_ASCII))
        RandomAccessFile(file, "r").use { raf ->
            raf.seek(start)
            val buf = ByteArray(64 * 1024)
            var left = length
            while (left > 0) {
                val n = raf.read(buf, 0, minOf(buf.size.toLong(), left).toInt())
                if (n < 0) break
                out.write(buf, 0, n)
                left -= n
            }
        }
        out.flush()
    }

    private fun sawTv(host: String, name: String?) {
        val now = System.currentTimeMillis()
        _tvs.update { list ->
            val label = name?.takeIf { it.isNotBlank() }
                ?: list.firstOrNull { it.host == host }?.name
                ?: "Ondelo TV"
            list.filter { it.host != host && it.online } + OnlineTv(host, label, now)
        }
    }

    private fun respond(socket: Socket, status: Int, body: String) {
        val bytes = body.toByteArray(Charsets.UTF_8)
        val reason = when (status) {
            200 -> "OK"
            204 -> "No Content"
            404 -> "Not Found"
            else -> "Error"
        }
        val head = buildString {
            append("HTTP/1.1 $status $reason\r\n")
            append("Content-Type: application/json; charset=utf-8\r\n")
            append("Content-Length: ${bytes.size}\r\n")
            append("Access-Control-Allow-Origin: *\r\n")
            append("Access-Control-Allow-Methods: GET, POST, OPTIONS\r\n")
            append("Access-Control-Allow-Headers: Content-Type\r\n")
            append("Connection: close\r\n\r\n")
        }
        val out = socket.getOutputStream()
        out.write(head.toByteArray(Charsets.US_ASCII))
        out.write(bytes)
        out.flush()
    }

    private fun parseQuery(raw: String): Map<String, String> =
        raw.split('&').filter { it.isNotEmpty() }.associate { pair ->
            val key = URLDecoder.decode(pair.substringBefore('='), Charsets.UTF_8)
            val value = URLDecoder.decode(pair.substringAfter('=', ""), Charsets.UTF_8)
            key to value
        }

    private fun computerName(): String =
        System.getenv("COMPUTERNAME")?.takeIf { it.isNotBlank() }
            ?: runCatching { InetAddress.getLocalHost().hostName }.getOrNull()?.takeIf { it.isNotBlank() }
            ?: "Computer"

    private const val POLL_HOLD_MS = 15_000L
}
