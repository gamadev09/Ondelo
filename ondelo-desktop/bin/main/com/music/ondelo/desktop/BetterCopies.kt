package com.music.ondelo.desktop

import com.music.ondelo.data.Http
import com.music.ondelo.data.model.Song
import com.music.ondelo.data.sources.TrackMatcher
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.Request
import java.io.File
import java.io.IOException
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit

/**
 * Lossless copies of YouTube's songs, from the addons in Files & Sources.
 *
 * A copy is fetched whole before it's played: most addons answer with a list of pieces rather than a file, and only a
 * whole one shows whether it's really the song and really lossless. The YouTube stream plays until then.
 */
object BetterCopies {
    private const val LIMIT_BYTES = 2_000_000_000L
    private const val AT_ONCE = 6

    private val folder = File(System.getProperty("user.home"), ".cache/sonora/songs")
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val fetching = ConcurrentHashMap<String, Deferred<File?>>()
    /** Looked for and not there, or there and wrong. */
    private val missing = ConcurrentHashMap.newKeySet<String>()

    /** The copy of [song] already fetched, if the addons and their quality are still the same. */
    fun existing(song: Song): File? = name(song, forDownload = false)?.let(::saved)

    private fun saved(name: String): File? {
        if (!folder.isDirectory) return null
        return folder.listFiles()?.firstOrNull { it.nameWithoutExtension == name && it.length() > 0L }
    }

    /** Looks for a better copy of [song] and fetches it. Null when no addon has one. */
    suspend fun fetch(song: Song, seconds: Int? = null, forDownload: Boolean = false): File? {
        val name = name(song, forDownload) ?: return null
        if (name in missing) return null
        saved(name)?.let { return it.apply { setLastModified(System.currentTimeMillis()) } }
        // Its own name, so that skipping a song can't stop its download.
        val task = fetching.computeIfAbsent(if (forDownload) "$name-download" else name) { key ->
            scope.async {
                try {
                    withTimeoutOrNull(180_000L) { find(song, seconds, name, forDownload) }
                } finally {
                    fetching.remove(key)
                }
            }
        }
        return try {
            task.await()
        } catch (cancelled: CancellationException) {
            currentCoroutineContext().ensureActive()
            null
        }
    }

    /** Stops fetching every song but these. */
    fun keepOnly(songs: List<Song>) {
        val names = songs.mapNotNull { name(it, forDownload = false) }
        fetching.forEach { (name, task) -> if (name !in names && !name.endsWith("-download")) task.cancel() }
    }

    private fun addons(forDownload: Boolean) = DesktopSourceRegistry.activeAddons().filter { !forDownload || it.allowDownloads }

    /** Changes with the addons and the quality picked, so that a copy from before isn't taken for one from now. */
    private fun name(song: Song, forDownload: Boolean): String? {
        if (song.videoId.startsWith("local:")) return null
        val addons = addons(forDownload).ifEmpty { return null }
        val asked = addons.joinToString { "${it.id} ${it.activeQuality?.value}" }.hashCode().toUInt().toString(16)
        return song.videoId.replace(Regex("[^a-zA-Z0-9_-]"), "_").take(120) + "-" + asked
    }

    private suspend fun find(song: Song, seconds: Int?, name: String, forDownload: Boolean): File? {
        // A song picked from an addon's own search is that addon's, whatever the others have.
        DesktopSourceRegistry.parseTrackUri(song.videoId)?.let { (addonId, trackId) ->
            val addon = addons(forDownload).firstOrNull { it.id == addonId } ?: return null
            val stream = DesktopAddonClient.stream(addon, trackId) ?: return null
            return attempt(song, addon) { download(stream, name, wanted = null) }
        }
        val length = seconds ?: TrackMatcher.secondsOf(song.durationText) ?: return null
        val target = TrackMatcher.targetOf(song).copy(durationSec = length)
        val query = TrackMatcher.queries(target).firstOrNull() ?: return null
        var failed = false
        for (addon in addons(forDownload)) {
            val found = DesktopAddonClient.search(addon, query, limit = 10, title = song.title, artist = song.artist)
            if (found.isEmpty()) failed = true
            // The best quality; between equals, the closest match.
            val match = TrackMatcher.ranked(found.filter { TrackMatcher.withinSeconds(it, target, 3) }, target)
                .maxByOrNull { if (it.sourceHiRes) 2 else if (it.sourceQuality == "LOSSLESS") 1 else 0 } ?: continue
            val (_, trackId) = DesktopSourceRegistry.parseTrackUri(match.videoId) ?: continue
            val stream = DesktopAddonClient.stream(addon, trackId)
            val file = stream?.let { attempt(song, addon) { download(it, name, length) } }
            if (file != null) return file
            failed = true
        }
        // An addon that didn't answer may do so next time.
        if (!failed) missing += name
        return null
    }

    private suspend fun attempt(song: Song, addon: DesktopSourceConfig, download: suspend () -> File): File? = try {
        download()
    } catch (cancelled: CancellationException) {
        throw cancelled
    } catch (error: Exception) {
        // Without the message when it's a network one: those name the address, and an addon's often holds its key.
        println("[BetterCopies] ${addon.displayName} has no usable copy of '${song.title}': ${if (error is Refused) error.message else error::class.simpleName}")
        null
    }

    private class Refused(message: String) : IOException(message)

    private suspend fun download(stream: DesktopResolvedStream, name: String, wanted: Int?): File = withContext(Dispatchers.IO) {
        folder.mkdirs()
        val raw = File(folder, "${UUID.randomUUID()}.part")
        val clean = File(folder, "${raw.name}.clean")
        try {
            val pieces = when (stream.manifest) {
                "dash" -> StreamPieces.dash(text(stream, stream.url), stream.url)
                "hls" -> hls(stream, stream.url)
                else -> listOf(stream.url)
            }
            raw.outputStream().buffered(1 shl 16).use { out ->
                if (pieces.size == 1) {
                    open(stream, pieces.single()) { it.copyTo(out, 1 shl 16) }
                } else {
                    for (batch in pieces.chunked(AT_ONCE)) {
                        ensureActive()
                        coroutineScope { batch.map { async { open(stream, it) { input -> input.readBytes() } } }.awaitAll() }.forEach(out::write)
                    }
                }
            }
            ensureActive()
            val format = AudioFormat.of(raw) ?: throw Refused("not audio")
            // Into an ordinary file, without touching the audio: joined pieces are slow to seek in.
            val muxer = when (format.extension) { "m4a" -> "mp4"; "mka" -> "matroska"; else -> format.extension }
            val ffmpeg = ProcessBuilder(
                DesktopBinaries.ffmpeg, "-v", "error", "-nostdin", "-y", "-i", raw.absolutePath,
                "-map", "0:a:0", "-c", "copy", "-f", muxer, clean.absolutePath,
            ).redirectErrorStream(true).start()
            ffmpeg.inputStream.use { it.readBytes() }
            if (!ffmpeg.waitFor(60, TimeUnit.SECONDS) || ffmpeg.exitValue() != 0) throw Refused("couldn't be rewritten")
            val length = AudioFormat.of(clean)
            if (length == null || (wanted != null && !length.lasts(wanted))) throw Refused("lasts ${length?.seconds?.toInt()}s, not ${wanted}s")
            val file = File(folder, "$name.${format.extension}")
            file.delete()
            if (!clean.renameTo(file)) throw Refused("couldn't be saved")
            trim(file)
            file
        } finally {
            raw.delete()
            clean.delete()
        }
    }

    private suspend fun hls(stream: DesktopResolvedStream, address: String): List<String> {
        val list = when (val first = StreamPieces.hls(text(stream, address), address)) {
            is StreamPieces.Hls.Version -> StreamPieces.hls(text(stream, first.address), first.address)
            else -> first
        }
        return (list as? StreamPieces.Hls.Pieces)?.addresses ?: throw Refused("no audio listed")
    }

    private suspend fun text(stream: DesktopResolvedStream, address: String): String = open(stream, address) { it.readBytes().decodeToString() }

    private suspend fun <T> open(stream: DesktopResolvedStream, address: String, read: (java.io.InputStream) -> T): T = withContext(Dispatchers.IO) {
        val url = address.toHttpUrlOrNull() ?: throw Refused("unreadable address")
        val request = Request.Builder().url(url)
        // The headers may hold a key, which is only for the server they were given for.
        if (url.host == stream.url.toHttpUrlOrNull()?.host) stream.headers.forEach { (name, value) -> request.header(name, value) }
        Http.client.newCall(request.build()).execute().use { response ->
            if (!response.isSuccessful) throw Refused("HTTP ${response.code}")
            response.body.byteStream().use(read)
        }
    }

    /** Forgets the copies played longest ago, once they take up too much. */
    private fun trim(keep: File) {
        var total = 0L
        folder.listFiles().orEmpty().filter { !it.name.contains(".part") }.sortedByDescending { it.lastModified() }.forEach {
            total += it.length()
            if (total > LIMIT_BYTES && it != keep) it.delete()
        }
    }
}
