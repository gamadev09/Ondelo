package com.music.ondelo.desktop.playback.cast

import com.music.ondelo.data.Http
import com.sun.net.httpserver.HttpExchange
import com.sun.net.httpserver.HttpServer
import okhttp3.Request
import java.net.InetAddress
import java.net.InetSocketAddress
import java.security.SecureRandom
import java.util.concurrent.Executors

/**
 * Serves the song being cast to the Cast device on the network, for songs it can't
 * fetch from the internet itself: downloads, files of yours and addon sources.
 *
 * The app's own stream proxy stays on 127.0.0.1: it sends the YouTube cookie
 * upstream and opens any file path it's given, which nothing else on the network
 * should be able to ask for. This one hands out only the songs it was told to, each
 * behind a random token, and answers only the device being cast to; it reads them
 * from that proxy.
 */
internal object CastLanServer {
    private class Grant(val localUrl: String, val peer: InetAddress)

    private val random = SecureRandom()
    private val grants = object : LinkedHashMap<String, Grant>() {
        // The song playing and a few before it, in case the device asks again.
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, Grant>?) = size > MAX_GRANTS
    }

    private var server: HttpServer? = null

    /**
     * A URL on [localIp] the device at [peerHost] can fetch [localUrl] from:
     * a stream URL of the app's local proxy. Null if the server can't start.
     */
    @Synchronized
    fun urlFor(localUrl: String, localIp: String, peerHost: String): String? {
        val peer = runCatching { InetAddress.getByName(peerHost) }.getOrNull() ?: return null
        val port = start() ?: return null
        val token = ByteArray(16).also(random::nextBytes).joinToString("") { "%02x".format(it) }
        grants[token] = Grant(localUrl, peer)
        return "http://$localIp:$port/cast/$token"
    }

    /** Forgets every song handed out, when casting ends. */
    @Synchronized
    fun clear() {
        grants.clear()
    }

    @Synchronized
    private fun grant(token: String): Grant? = grants[token]

    @Synchronized
    private fun start(): Int? {
        server?.let { return it.address.port }
        return runCatching {
            HttpServer.create(InetSocketAddress(0), 0).apply {
                executor = Executors.newCachedThreadPool { r -> Thread(r, "cast-lan").apply { isDaemon = true } }
                createContext("/cast/", ::handle)
                start()
            }
        }.onFailure {
            System.err.println("[CastLanServer] Could not start: ${it.message}")
        }.getOrNull()?.also { server = it }?.address?.port
    }

    private fun handle(exchange: HttpExchange) {
        try {
            val token = exchange.requestURI.path.removePrefix("/cast/")
            val grant = grant(token)
            if (grant == null || exchange.remoteAddress.address != grant.peer) {
                exchange.sendResponseHeaders(404, -1)
                return
            }
            val request = Request.Builder().url(grant.localUrl)
            exchange.requestHeaders.getFirst("Range")?.let { request.header("Range", it) }
            Http.client.newCall(request.build()).execute().use { response ->
                listOf("Content-Type", "Content-Range").forEach { name ->
                    response.header(name)?.let { exchange.responseHeaders.add(name, it) }
                }
                exchange.responseHeaders.add("Accept-Ranges", response.header("Accept-Ranges") ?: "bytes")
                val length = response.body.contentLength()
                if (exchange.requestMethod.equals("HEAD", ignoreCase = true)) {
                    if (length > 0) exchange.responseHeaders.add("Content-Length", length.toString())
                    exchange.sendResponseHeaders(response.code, -1)
                    return
                }
                exchange.sendResponseHeaders(response.code, if (length > 0) length else 0)
                response.body.byteStream().use { input ->
                    exchange.responseBody.use { output -> input.copyTo(output, 32 * 1024) }
                }
            }
        } catch (e: Exception) {
            System.err.println("[CastLanServer] ${e.message}")
        } finally {
            runCatching { exchange.close() }
        }
    }

    private const val MAX_GRANTS = 8
}
