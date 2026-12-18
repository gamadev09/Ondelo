package com.music.ondelo.tv

import com.music.ondelo.data.Http
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONObject
import java.net.Inet4Address
import java.net.NetworkInterface
import java.net.URLEncoder
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit

/**
 * Discovers every phone and computer running Ondelo on this Wi-Fi (port 8767) and keeps a
 * long-poll open on `/remote/poll?name=<tvName>` — the exact same protocol as Tizen & webOS.
 */
class LanCastBridge(
    private val scope: CoroutineScope,
    private val tvNameProvider: () -> String,
    private val isReceiving: () -> Boolean,
    private val activeHostProvider: () -> String?,
    private val onDevicesChanged: (List<String>) -> Unit,
    private val onCommand: (host: String, cmd: JSONObject) -> Unit,
) {
    private data class Source(
        val host: String,
        @Volatile var name: String,
        @Volatile var online: Boolean = false,
        @Volatile var failures: Int = 0,
        var job: Job? = null,
    )

    private val sources = ConcurrentHashMap<String, Source>()
    private var scanJob: Job? = null

    private val probeClient by lazy {
        Http.client.newBuilder()
            .connectTimeout(280, TimeUnit.MILLISECONDS)
            .readTimeout(280, TimeUnit.MILLISECONDS)
            .build()
    }

    private val pollClient by lazy {
        Http.client.newBuilder()
            .connectTimeout(5, TimeUnit.SECONDS)
            .readTimeout(25, TimeUnit.SECONDS)
            .build()
    }

    fun start() {
        stop()
        scanJob = scope.launch(Dispatchers.IO) {
            while (isActive) {
                if (!isReceiving()) {
                    scanSubnet()
                }
                val hasOnline = sources.values.any { it.online }
                delay(if (hasOnline) 15_000L else 3_000L)
            }
        }
    }

    fun stop() {
        scanJob?.cancel()
        scanJob = null
        sources.values.forEach { it.job?.cancel() }
        sources.clear()
    }

    fun sendRemoteCommand(host: String, action: String, positionMs: Long? = null) {
        scope.launch(Dispatchers.IO) {
            runCatching {
                val payload = JSONObject().apply {
                    put("action", action)
                    if (positionMs != null) put("positionMs", positionMs)
                }
                val req = Request.Builder()
                    .url("http://$host:$BRIDGE_PORT/remote/command")
                    .post(payload.toString().toRequestBody(JSON_MEDIA))
                    .build()
                probeClient.newCall(req).execute().close()
            }
        }
    }

    suspend fun fetchCanvasUrl(host: String, track: CastTrack): Pair<String, String?>? {
        if (track.title.isBlank() || track.artist.isBlank()) return null
        return runCatching {
            val q = listOf(
                "videoId" to track.videoId,
                "title" to track.title,
                "artist" to track.artist,
                "album" to (track.album ?: ""),
            ).joinToString("&") { (k, v) -> "$k=${URLEncoder.encode(v, "UTF-8")}" }
            val req = Request.Builder()
                .url("http://$host:$BRIDGE_PORT/canvas?$q")
                .build()
            Http.client.newCall(req).execute().use { resp ->
                if (!resp.isSuccessful) return@use null
                val obj = JSONObject(resp.body?.string().orEmpty())
                val url = obj.optString("url").takeIf { it.isNotBlank() } ?: return@use null
                val fallback = obj.optString("fallbackUrl").takeIf { it.isNotBlank() }
                url to fallback
            }
        }.getOrNull()
    }

    private suspend fun scanSubnet() = coroutineScope {
        val prefix = localSubnetPrefix()
        val batchSize = 64
        var start = 1
        while (start <= 254) {
            val end = minOf(start + batchSize - 1, 254)
            val hits = (start..end).map { i ->
                async(Dispatchers.IO) { probeHost("$prefix.$i") }
            }.awaitAll().filterNotNull()
            for ((ip, name) in hits) {
                val existing = sources[ip]
                if (existing != null) {
                    existing.name = name
                    existing.online = true
                } else {
                    listen(ip, name)
                }
            }
            if (hits.isNotEmpty()) reportOnline()
            start += batchSize
        }
    }

    private fun probeHost(ip: String): Pair<String, String>? = runCatching {
        val req = Request.Builder().url("http://$ip:$BRIDGE_PORT/status").build()
        probeClient.newCall(req).execute().use { resp ->
            if (!resp.isSuccessful) return@use null
            val obj = JSONObject(resp.body?.string().orEmpty())
            if (!obj.optBoolean("ok")) return@use null
            ip to obj.optString("deviceName").ifBlank { "Ondelo Device" }
        }
    }.getOrNull()

    private fun listen(host: String, name: String) {
        val src = Source(host = host, name = name, online = true)
        if (sources.putIfAbsent(host, src) != null) return
        src.job = scope.launch(Dispatchers.IO) {
            while (isActive) {
                val ok = runCatching {
                    val tvName = URLEncoder.encode(tvNameProvider(), "UTF-8")
                    val req = Request.Builder()
                        .url("http://$host:$BRIDGE_PORT/remote/poll?name=$tvName")
                        .build()
                    pollClient.newCall(req).execute().use { resp ->
                        if (!resp.isSuccessful) return@use false
                        val obj = JSONObject(resp.body?.string().orEmpty())
                        val arr = obj.optJSONArray("commands")
                        if (arr != null) {
                            for (i in 0 until arr.length()) {
                                arr.optJSONObject(i)?.let { onCommand(host, it) }
                            }
                        }
                        true
                    }
                }.getOrDefault(false)

                if (ok != src.online) {
                    src.online = ok
                    reportOnline()
                }
                src.failures = if (ok) 0 else src.failures + 1
                if (src.failures >= 20 && activeHostProvider() != host) {
                    sources.remove(host)
                    reportOnline()
                    break
                }
                if (!ok) delay(3_000L)
            }
        }
    }

    private fun reportOnline() {
        onDevicesChanged(sources.values.filter { it.online }.map { it.name })
    }

    private fun localSubnetPrefix(): String = runCatching {
        val interfaces = NetworkInterface.getNetworkInterfaces()
        val ips = mutableListOf<String>()
        while (interfaces.hasMoreElements()) {
            val iface = interfaces.nextElement()
            if (!iface.isUp || iface.isLoopback) continue
            val addrs = iface.inetAddresses
            while (addrs.hasMoreElements()) {
                val addr = addrs.nextElement()
                if (addr is Inet4Address && !addr.isLoopbackAddress) {
                    addr.hostAddress?.let { ips += it }
                }
            }
        }
        val pick = ips.firstOrNull { it.startsWith("192.168.") }
            ?: ips.firstOrNull { it.startsWith("10.") }
            ?: ips.firstOrNull { it.startsWith("172.") }
            ?: ips.firstOrNull()
        pick?.split('.')?.take(3)?.joinToString(".") ?: "192.168.1"
    }.getOrDefault("192.168.1")

    companion object {
        const val BRIDGE_PORT = 8767
        private val JSON_MEDIA = "application/json; charset=utf-8".toMediaType()
    }
}
