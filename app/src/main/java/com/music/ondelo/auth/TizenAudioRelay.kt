package com.music.ondelo.auth

import com.music.ondelo.data.DebugLog as Log
import com.music.ondelo.data.Http
import com.music.ondelo.data.innertube.PlayerClient
import com.music.ondelo.data.innertube.StreamResolver
import kotlinx.coroutines.runBlocking
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.Request
import okhttp3.Response
import java.io.IOException
import java.io.OutputStream
import java.net.Socket

/**
 * A song's audio for the Samsung TV, fetched by this phone and passed on as one
 * ordinary file the TV's `<audio>` element can play and seek in.
 *
 * The TV can't fetch it from YouTube itself. Without the proof-of-origin token
 * the shared core mints here, googlevideo serves a URL's first MiB and answers
 * 403 to every byte after it; and it refuses a single open-ended range, which
 * is how a media element asks. So this phone resolves the track, then fetches
 * exactly the range the TV asked for in the slices googlevideo allows
 * ([PlayerClient.rangeBytesFor]), dressed as the client that minted the URL
 * ([StreamResolver.mediaHeadersFor]): the same loop the downloader runs.
 */
internal object TizenAudioRelay {
    private const val TAG = "TizenAudioRelay"
    private const val MAX_KBPS = 256
    private const val CHUNK_BYTES = 1024L * 1024
    private const val BUFFER_BYTES = 64 * 1024

    /** googlevideo URLs live about six hours; re-resolve well before that. */
    private const val FRESH_MS = 2 * 60 * 60 * 1000L
    private val REFUSAL_CODES = setOf(403, 404, 410)

    private class Resolved(val url: String, val total: Long, val mimeType: String, val atMs: Long)

    /** The last few songs, so a seek or the next range doesn't resolve the track again. */
    private val cache = object : LinkedHashMap<String, Resolved>(8, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, Resolved>) = size > 6
    }

    fun serve(socket: Socket, videoId: String, rangeHeader: String?, headOnly: Boolean) {
        val out = socket.getOutputStream()
        val track = resolve(videoId, fresh = false)
        if (track == null) {
            writeHead(out, "404 Not Found", emptyList())
            return
        }

        // "bytes=start-" or "bytes=start-end"; no header means the whole file.
        val spec = rangeHeader?.substringAfter("bytes=", "")?.substringBefore(',')
        val start = spec?.substringBefore('-')?.trim()?.toLongOrNull() ?: 0L
        val end = (spec?.substringAfter('-', "")?.trim()?.toLongOrNull() ?: (track.total - 1))
            .coerceAtMost(track.total - 1)
        if (start > end) {
            writeHead(out, "416 Range Not Satisfiable", listOf("Content-Range" to "bytes */${track.total}"))
            return
        }

        val partial = rangeHeader != null
        val headers = buildList {
            add("Content-Type" to track.mimeType.substringBefore(';').ifBlank { "audio/mp4" })
            add("Content-Length" to (end - start + 1).toString())
            add("Accept-Ranges" to "bytes")
            if (partial) add("Content-Range" to "bytes $start-$end/${track.total}")
        }
        writeHead(out, if (partial) "206 Partial Content" else "200 OK", headers)
        if (headOnly) return

        try {
            pump(videoId, track, start, end, out)
        } catch (_: IOException) {
            // The TV hung up: a seek, a skip, or the player closing. Nothing to report.
        }
    }

    private fun pump(videoId: String, first: Resolved, start: Long, end: Long, out: OutputStream) {
        var track = first
        var position = start
        var reresolved = false
        val buffer = ByteArray(BUFFER_BYTES)
        while (position <= end) {
            val length = minOf(CHUNK_BYTES, PlayerClient.rangeBytesFor(track.url), end - position + 1)
            val response = open(track.url, position, length)
            if (response.code in REFUSAL_CODES) {
                response.close()
                // The identity behind the URL was stood down mid-song: one fresh
                // resolve, and only if it is the same file, or the bytes would not line up.
                StreamResolver.onPlaybackRefused(track.url, response.code)
                if (reresolved) return
                reresolved = true
                val again = resolve(videoId, fresh = true) ?: return
                if (again.total != track.total) return
                track = again
                continue
            }
            response.use {
                if (it.code !in 200..299) return
                val source = it.body?.byteStream() ?: return
                var readForChunk = 0L
                while (readForChunk < length) {
                    val read = source.read(buffer, 0, minOf(buffer.size.toLong(), length - readForChunk).toInt())
                    if (read == -1) break
                    out.write(buffer, 0, read)
                    readForChunk += read
                    position += read
                }
                if (readForChunk == 0L) return
            }
        }
        out.flush()
    }

    private fun resolve(videoId: String, fresh: Boolean): Resolved? {
        if (!fresh) {
            synchronized(cache) { cache[videoId] }
                ?.takeIf { System.currentTimeMillis() - it.atMs < FRESH_MS }
                ?.let { return it }
        }
        val stream = runCatching {
            runBlocking { StreamResolver.resolveForDownload(videoId, MAX_KBPS, requireM4a = false) }
        }.onFailure { Log.w(TAG, "could not resolve $videoId: ${it.message}") }.getOrNull() ?: return null
        val total = contentLength(stream.url) ?: return null
        return Resolved(stream.url, total, stream.mimeType, System.currentTimeMillis())
            .also { synchronized(cache) { cache[videoId] = it } }
    }

    private fun open(url: String, position: Long, length: Long): Response = Http.client
        .newCall(
            Request.Builder()
                .url(url)
                .header("Range", "bytes=$position-${position + length - 1}")
                .apply { StreamResolver.mediaHeadersFor(url).forEach { (name, value) -> header(name, value) } }
                .build(),
        )
        .execute()

    /** `clen` on the URL when it has one, else the total from a one-byte probe's Content-Range. */
    private fun contentLength(url: String): Long? {
        url.toHttpUrlOrNull()?.queryParameter("clen")?.toLongOrNull()?.takeIf { it > 0 }?.let { return it }
        return runCatching {
            open(url, 0, 1).use { it.header("Content-Range")?.substringAfter('/', "")?.toLongOrNull() }
        }.getOrNull()?.takeIf { it > 0 }
    }

    private fun writeHead(out: OutputStream, status: String, headers: List<Pair<String, String>>) {
        val head = buildString {
            append("HTTP/1.1 ").append(status).append("\r\n")
            headers.forEach { (name, value) -> append(name).append(": ").append(value).append("\r\n") }
            append("Access-Control-Allow-Origin: *\r\n")
            append("Connection: close\r\n\r\n")
        }
        out.write(head.toByteArray(Charsets.US_ASCII))
        out.flush()
    }
}
