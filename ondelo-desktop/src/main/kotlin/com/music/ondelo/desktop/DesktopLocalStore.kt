package com.music.ondelo.desktop

import com.music.ondelo.data.Http
import com.music.ondelo.data.innertube.Innertube
import com.music.ondelo.data.innertube.PlayerClient
import com.music.ondelo.data.innertube.StreamResolver
import com.music.ondelo.data.model.Song
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.Request
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import java.io.File
import java.util.UUID

data class LocalPlaylist(
    val id: String,
    val name: String,
    val songs: List<Song> = emptyList(),
)

/** A song and when it started, in milliseconds since 1970. */
data class PlayedSong(val song: Song, val playedAt: Long)

/**
 * Persistent desktop store for:
 * 1. User-created local playlists (create, rename, reorder tracks/playlists, delete)
 * 2. Local music folders & scanned audio files
 * 3. Offline song downloads
 */
object DesktopLocalStore {
    private const val HISTORY_LIMIT = 500

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    private val configDir: File
        get() = File(System.getProperty("user.home"), ".config/sonora").apply { mkdirs() }

    private val downloadsDir: File
        get() = File(System.getProperty("user.home"), ".local/share/sonora/downloads").apply { mkdirs() }

    private val vaultDir: File
        get() = File(System.getProperty("user.home"), ".local/share/sonora/offline_vault").apply { mkdirs() }

    private val playlistsFile: File get() = File(configDir, "playlists.tsv")
    private val foldersFile: File get() = File(configDir, "local_folders.txt")
    private val downloadsMetaFile: File get() = File(configDir, "downloads.tsv")
    private val vaultMetaFile: File get() = File(configDir, "offline_vault.tsv")
    private val vaultLimitFile: File get() = File(configDir, "offline_vault_limit.txt")

    const val VAULT_LIMIT_OFF = 0L
    const val VAULT_LIMIT_UNLIMITED = -1L
    const val DEFAULT_VAULT_LIMIT_BYTES = 1024L * 1024L * 1024L // 1 GB

    private val likedFile: File get() = File(configDir, "liked.tsv")
    private val historyFile: File get() = File(configDir, "history.tsv")

    private val audioExtensions = setOf("mp3", "flac", "m4a", "ogg", "opus", "wav", "aac", "wma")

    private val _playlists = MutableStateFlow<List<LocalPlaylist>>(emptyList())
    val playlists: StateFlow<List<LocalPlaylist>> = _playlists.asStateFlow()

    private val _liked = MutableStateFlow<List<Song>>(emptyList())
    val liked: StateFlow<List<Song>> = _liked.asStateFlow()

    private val _history = MutableStateFlow<List<PlayedSong>>(emptyList())

    /** What this computer has played, newest first. */
    val history: StateFlow<List<PlayedSong>> = _history.asStateFlow()

    private val _folders = MutableStateFlow<List<String>>(emptyList())
    val folders: StateFlow<List<String>> = _folders.asStateFlow()

    private val _localSongs = MutableStateFlow<List<Song>>(emptyList())
    val localSongs: StateFlow<List<Song>> = _localSongs.asStateFlow()

    private val _downloads = MutableStateFlow<List<Song>>(emptyList())
    val downloads: StateFlow<List<Song>> = _downloads.asStateFlow()

    private val _downloadingIds = MutableStateFlow<Set<String>>(emptySet())
    val downloadingIds: StateFlow<Set<String>> = _downloadingIds.asStateFlow()

    private val _vaultSongs = MutableStateFlow<List<Song>>(emptyList())
    val vaultSongs: StateFlow<List<Song>> = _vaultSongs.asStateFlow()

    private val _vaultLimitBytes = MutableStateFlow(DEFAULT_VAULT_LIMIT_BYTES)
    val vaultLimitBytes: StateFlow<Long> = _vaultLimitBytes.asStateFlow()

    private val _vaultUsedBytes = MutableStateFlow(0L)
    val vaultUsedBytes: StateFlow<Long> = _vaultUsedBytes.asStateFlow()

    private val cachingVaultIds = java.util.Collections.synchronizedSet(mutableSetOf<String>())

    init {
        loadPlaylists()
        loadFolders()
        loadDownloads()
        loadVault()
        _liked.value = readLines(likedFile).mapNotNull(::parseSongLine)
        _history.value = readLines(historyFile).mapNotNull { line ->
            val at = line.substringBefore('\t').toLongOrNull() ?: return@mapNotNull null
            parseSongLine(line.substringAfter('\t'))?.let { PlayedSong(it, at) }
        }
        rescanFolders()
    }

    // ── Liked songs and history ──────────────────────────────────────────────

    fun setLiked(song: Song, liked: Boolean) {
        val others = _liked.value.filterNot { it.videoId == song.videoId }
        _liked.value = if (liked) listOf(song) + others else others
        save(likedFile) { _liked.value.joinToString("\n", transform = ::encodeSongLine) }
    }

    /** A song moves to the top rather than appearing twice in a row. */
    fun recordPlay(song: Song) {
        val rest = _history.value.let { if (it.firstOrNull()?.song?.videoId == song.videoId) it.drop(1) else it }
        _history.value = (listOf(PlayedSong(song, System.currentTimeMillis())) + rest).take(HISTORY_LIMIT)
        saveHistory()
    }

    fun clearHistory() {
        _history.value = emptyList()
        saveHistory()
    }

    private fun saveHistory() =
        save(historyFile) { _history.value.joinToString("\n") { "${it.playedAt}\t${encodeSongLine(it.song)}" } }

    private fun readLines(file: File): List<String> = runCatching { if (file.exists()) file.readLines() else emptyList() }.getOrDefault(emptyList())

    private val writes = Any()

    /** [text] is read once the write's turn comes, so the last write always holds the latest list. */
    private fun save(file: File, text: () -> String) {
        scope.launch { synchronized(writes) { runCatching { file.writeText(text()) } } }
    }

    // ── Playlists CRUD & Reorder ─────────────────────────────────────────────

    fun createPlaylist(name: String, initialSongs: List<Song> = emptyList()): LocalPlaylist {
        val trimmed = name.trim().ifBlank { "Untitled Playlist" }
        val created = LocalPlaylist(
            id = "local_pl_${UUID.randomUUID().toString().take(8)}",
            name = trimmed,
            songs = initialSongs,
        )
        _playlists.value = _playlists.value + created
        savePlaylists()
        return created
    }

    fun renamePlaylist(id: String, newName: String) {
        val trimmed = newName.trim()
        if (trimmed.isBlank()) return
        _playlists.value = _playlists.value.map { pl ->
            if (pl.id == id) pl.copy(name = trimmed) else pl
        }
        savePlaylists()
    }

    fun deletePlaylist(id: String) {
        _playlists.value = _playlists.value.filterNot { it.id == id }
        savePlaylists()
    }

    fun addSongToPlaylist(playlistId: String, song: Song) {
        _playlists.value = _playlists.value.map { pl ->
            if (pl.id == playlistId && pl.songs.none { it.videoId == song.videoId }) {
                pl.copy(songs = pl.songs + song)
            } else {
                pl
            }
        }
        savePlaylists()
    }

    fun removeSongFromPlaylist(playlistId: String, index: Int) {
        _playlists.value = _playlists.value.map { pl ->
            if (pl.id == playlistId && index in pl.songs.indices) {
                pl.copy(songs = pl.songs.toMutableList().apply { removeAt(index) })
            } else {
                pl
            }
        }
        savePlaylists()
    }

    fun reorderSongInPlaylist(playlistId: String, fromIndex: Int, toIndex: Int) {
        _playlists.value = _playlists.value.map { pl ->
            if (pl.id == playlistId && fromIndex in pl.songs.indices && toIndex in pl.songs.indices && fromIndex != toIndex) {
                val mutable = pl.songs.toMutableList()
                val item = mutable.removeAt(fromIndex)
                mutable.add(toIndex, item)
                pl.copy(songs = mutable)
            } else {
                pl
            }
        }
        savePlaylists()
    }

    fun reorderPlaylists(fromIndex: Int, toIndex: Int) {
        val list = _playlists.value
        if (fromIndex !in list.indices || toIndex !in list.indices || fromIndex == toIndex) return
        val mutable = list.toMutableList()
        val item = mutable.removeAt(fromIndex)
        mutable.add(toIndex, item)
        _playlists.value = mutable
        savePlaylists()
    }

    fun getPlaylist(id: String): LocalPlaylist? = _playlists.value.firstOrNull { it.id == id }

    private fun loadPlaylists() {
        runCatching {
            if (!playlistsFile.exists()) return
            val result = mutableListOf<LocalPlaylist>()
            var currentId: String? = null
            var currentName: String? = null
            var currentSongs = mutableListOf<Song>()

            fun flush() {
                val id = currentId ?: return
                val name = currentName ?: return
                result.add(LocalPlaylist(id = id, name = name, songs = currentSongs.toList()))
                currentId = null
                currentName = null
                currentSongs = mutableListOf()
            }

            playlistsFile.readLines().forEach { line ->
                when {
                    line.startsWith("PL\t") -> {
                        flush()
                        val parts = line.split("\t")
                        if (parts.size >= 3) {
                            currentId = unescape(parts[1])
                            currentName = unescape(parts[2])
                        }
                    }
                    line.startsWith("SONG\t") -> {
                        parseSongLine(line.removePrefix("SONG\t"))?.let { currentSongs.add(it) }
                    }
                }
            }
            flush()
            _playlists.value = result
        }
    }

    private fun savePlaylists() {
        runCatching {
            val sb = StringBuilder()
            _playlists.value.forEach { pl ->
                sb.append("PL\t").append(escape(pl.id)).append("\t").append(escape(pl.name)).append('\n')
                pl.songs.forEach { song ->
                    sb.append("SONG\t").append(encodeSongLine(song)).append('\n')
                }
            }
            playlistsFile.writeText(sb.toString())
        }
    }

    // ── Local Music Folders ──────────────────────────────────────────────────

    fun addFolder(path: String) {
        val dir = File(path.trim())
        if (!dir.exists() || !dir.isDirectory) return
        val canonical = dir.canonicalPath
        if (canonical in _folders.value) return
        _folders.value = _folders.value + canonical
        saveFolders()
        rescanFolders()
    }

    fun removeFolder(path: String) {
        _folders.value = _folders.value.filterNot { it == path }
        saveFolders()
        rescanFolders()
    }

    fun rescanFolders() {
        val dirs = _folders.value
        scope.launch {
            val found = mutableListOf<Song>()
            dirs.forEach { dirPath ->
                val root = File(dirPath)
                if (root.exists() && root.isDirectory) {
                    root.walkTopDown()
                        .filter { it.isFile && it.extension.lowercase() in audioExtensions }
                        .forEach { file ->
                            val rawName = file.nameWithoutExtension
                            val dashSplit = rawName.split(" - ", limit = 2)
                            val (artist, title) = if (dashSplit.size == 2) {
                                dashSplit[0].trim() to dashSplit[1].trim()
                            } else {
                                (file.parentFile?.name ?: "Local Music") to rawName
                            }
                            found.add(
                                Song(
                                    videoId = "local:${file.absolutePath}",
                                    title = title.ifBlank { file.name },
                                    artist = artist.ifBlank { "Local Music" },
                                    thumbnailUrl = null,
                                    albumName = file.parentFile?.name,
                                )
                            )
                        }
                }
            }
            _localSongs.value = found.sortedBy { it.title.lowercase() }
        }
    }

    private fun loadFolders() {
        runCatching {
            if (!foldersFile.exists()) return
            _folders.value = foldersFile.readLines().map { it.trim() }.filter { it.isNotBlank() }.distinct()
        }
    }

    private fun saveFolders() {
        runCatching {
            foldersFile.writeText(_folders.value.joinToString("\n"))
        }
    }

    // ── Offline Downloads ────────────────────────────────────────────────────

    fun downloadedFileFor(videoId: String): File? {
        if (videoId.startsWith("local:")) {
            val f = File(videoId.removePrefix("local:"))
            return if (f.exists()) f else null
        }
        val safeId = sanitizeId(videoId)
        return downloadsDir.listFiles()?.firstOrNull { file ->
            file.isFile && file.nameWithoutExtension == safeId && file.length() > 0L
        }
    }

    fun isDownloaded(videoId: String): Boolean = downloadedFileFor(videoId) != null

    fun downloadSong(song: Song, onComplete: (Boolean, String) -> Unit = { _, _ -> }) {
        if (song.videoId.startsWith("local:")) {
            onComplete(true, "Already a local file")
            return
        }
        if (isDownloaded(song.videoId)) {
            onComplete(true, "Already downloaded")
            return
        }
        if (song.videoId in _downloadingIds.value) return

        _downloadingIds.value = _downloadingIds.value + song.videoId
        scope.launch {
            val safeId = sanitizeId(song.videoId)
            val ok = runCatching {
                BetterCopies.fetch(song, forDownload = true)?.let { copy ->
                    val part = File(downloadsDir, "$safeId.${copy.extension}.part")
                    copy.copyTo(part, overwrite = true)
                    return@runCatching part.renameTo(File(downloadsDir, "$safeId.${copy.extension}"))
                }
                val resolved = DesktopSourceResolver.resolve(song.videoId, forDownload = true)
                downloadStreamToFile(resolved, downloadsDir, safeId)
            }.getOrDefault(false)

            _downloadingIds.value = _downloadingIds.value - song.videoId
            if (ok) {
                if (_downloads.value.none { it.videoId == song.videoId }) {
                    _downloads.value = listOf(song) + _downloads.value
                    saveDownloads()
                }
                onComplete(true, "Downloaded \"${song.title}\"")
            } else {
                onComplete(false, "Download failed for \"${song.title}\"")
            }
        }
    }

    fun deleteDownload(videoId: String) {
        downloadedFileFor(videoId)?.delete()
        _downloads.value = _downloads.value.filterNot { it.videoId == videoId }
        saveDownloads()
    }

    private fun loadDownloads() {
        runCatching {
            if (!downloadsMetaFile.exists()) return
            val loaded = downloadsMetaFile.readLines()
                .mapNotNull { parseSongLine(it) }
                .filter { downloadedFileFor(it.videoId) != null }
            _downloads.value = loaded
        }
    }

    private fun saveDownloads() {
        runCatching {
            downloadsMetaFile.writeText(_downloads.value.joinToString("\n") { encodeSongLine(it) })
        }
    }

    // ── Offline Vault (automatic song cache) ─────────────────────────────────

    fun vaultFileFor(videoId: String): File? {
        if (videoId.startsWith("local:")) return null
        val safeId = sanitizeId(videoId)
        val found = vaultDir.listFiles()?.firstOrNull { file ->
            file.isFile && !file.name.endsWith(".part") && file.nameWithoutExtension == safeId && file.length() > 0L
        }
        found?.setLastModified(System.currentTimeMillis())
        return found
    }

    fun setVaultLimitBytes(bytes: Long) {
        _vaultLimitBytes.value = bytes
        runCatching { vaultLimitFile.writeText(bytes.toString()) }
        scope.launch {
            if (bytes == VAULT_LIMIT_OFF) {
                clearVaultInternal()
            } else {
                evictVaultIfNeeded()
            }
        }
    }

    fun cacheSongInVault(song: Song) {
        val limit = _vaultLimitBytes.value
        if (limit == VAULT_LIMIT_OFF) return
        if (song.videoId.isBlank() || song.videoId.startsWith("local:")) return
        if (isDownloaded(song.videoId) || vaultFileFor(song.videoId) != null) return
        if (!cachingVaultIds.add(song.videoId)) return

        scope.launch {
            try {
                val safeId = sanitizeId(song.videoId)
                val ok = runCatching {
                    val resolved = DesktopSourceResolver.resolve(song.videoId, forDownload = false)
                    downloadStreamToFile(resolved, vaultDir, safeId)
                }.getOrDefault(false)

                if (ok) {
                    val updated = listOf(song) + _vaultSongs.value.filterNot { it.videoId == song.videoId }
                    _vaultSongs.value = updated
                    saveVault()
                    evictVaultIfNeeded()
                }
            } finally {
                cachingVaultIds.remove(song.videoId)
            }
        }
    }

    fun removeFromVault(videoId: String) {
        val safeId = sanitizeId(videoId)
        vaultDir.listFiles()?.filter { it.isFile && it.nameWithoutExtension == safeId }?.forEach { it.delete() }
        _vaultSongs.value = _vaultSongs.value.filterNot { it.videoId == videoId }
        saveVault()
        refreshVaultUsage()
    }

    fun clearVault() {
        scope.launch { clearVaultInternal() }
    }

    private fun clearVaultInternal() {
        runCatching {
            vaultDir.listFiles()?.forEach { it.delete() }
        }
        _vaultSongs.value = emptyList()
        _vaultUsedBytes.value = 0L
        saveVault()
    }

    private fun evictVaultIfNeeded() {
        val limit = _vaultLimitBytes.value
        val files = vaultDir.listFiles()?.filter { it.isFile && !it.name.endsWith(".part") }.orEmpty()
        var total = files.sumOf { it.length() }
        if (limit > 0L && total > limit) {
            val evictedSafeIds = mutableSetOf<String>()
            for (file in files.sortedBy { it.lastModified() }) {
                if (total <= limit) break
                val len = file.length()
                if (file.delete()) {
                    total -= len
                    evictedSafeIds += file.nameWithoutExtension
                }
            }
            if (evictedSafeIds.isNotEmpty()) {
                _vaultSongs.value = _vaultSongs.value.filterNot { sanitizeId(it.videoId) in evictedSafeIds }
                saveVault()
            }
        }
        _vaultUsedBytes.value = total.coerceAtLeast(0L)
    }

    private fun refreshVaultUsage() {
        val total = vaultDir.listFiles()?.filter { it.isFile && !it.name.endsWith(".part") }?.sumOf { it.length() } ?: 0L
        _vaultUsedBytes.value = total
    }

    private fun loadVault() {
        runCatching {
            if (vaultLimitFile.exists()) {
                vaultLimitFile.readText().trim().toLongOrNull()?.let { _vaultLimitBytes.value = it }
            }
            if (vaultMetaFile.exists()) {
                val loaded = vaultMetaFile.readLines()
                    .mapNotNull { parseSongLine(it) }
                    .filter { vaultFileFor(it.videoId) != null }
                _vaultSongs.value = loaded
            }
            refreshVaultUsage()
        }
    }

    private fun saveVault() {
        runCatching {
            vaultMetaFile.writeText(_vaultSongs.value.joinToString("\n") { encodeSongLine(it) })
        }
    }

    // ── Helpers ──────────────────────────────────────────────────────────────

    private fun downloadStreamToFile(resolved: DesktopResolvedStream, destDir: File, safeId: String): Boolean {
        val isYouTube = resolved.sourceLabel == "YouTube Music"
        val headers = resolved.headers.ifEmpty {
            if (isYouTube) StreamResolver.mediaHeadersFor(resolved.url) else emptyMap()
        }
        fun buildRequest(range: String?): Request {
            val reqBuilder = Request.Builder().url(resolved.url)
            headers.forEach { (k, v) -> reqBuilder.header(k, v) }
            range?.let { reqBuilder.header("Range", it) }
            return reqBuilder.build()
        }
        fun extensionFor(contentType: String): String {
            val codec = resolved.format.codec.orEmpty().lowercase()
            return when {
                codec == "flac" || contentType.contains("flac") -> "flac"
                codec == "alac" || codec == "aac" || contentType.contains("mp4") || contentType.contains("m4a") -> "m4a"
                codec == "mp3" || contentType.contains("mpeg") -> "mp3"
                codec == "wav" || contentType.contains("wav") -> "wav"
                codec == "ogg" || contentType.contains("ogg") -> "ogg"
                else -> "webm"
            }
        }

        val clen = resolved.url.toHttpUrlOrNull()?.queryParameter("clen")?.toLongOrNull()
        if (clen != null && clen > 0L) {
            val chunkSize = minOf(512L * 1024L, PlayerClient.rangeBytesFor(resolved.url))
            var cursor = 0L
            var partFile: File? = null
            var finalFile: File? = null
            var out: java.io.OutputStream? = null
            val buf = ByteArray(64 * 1024)
            try {
                while (cursor < clen) {
                    val end = minOf(clen - 1L, cursor + chunkSize - 1L)
                    var chunkDone = false
                    for (attempt in 1..3) {
                        val before = cursor
                        try {
                            Http.client.newCall(buildRequest("bytes=$cursor-$end")).execute().use { resp ->
                                if (isYouTube && resp.code in setOf(403, 404, 410)) {
                                    StreamResolver.onPlaybackRefused(resolved.url, resp.code)
                                    return false
                                }
                                if (!resp.isSuccessful) {
                                    throw java.io.IOException("HTTP ${resp.code}")
                                }
                                if (out == null) {
                                    val ext = extensionFor(resp.header("Content-Type").orEmpty().lowercase())
                                    partFile = File(destDir, "$safeId.$ext.part")
                                    finalFile = File(destDir, "$safeId.$ext")
                                    out = partFile!!.outputStream()
                                }
                                resp.body.byteStream().use { input ->
                                    while (cursor <= end) {
                                        val n = input.read(buf)
                                        if (n <= 0) break
                                        val toWrite = minOf(n.toLong(), end - cursor + 1L).toInt()
                                        out!!.write(buf, 0, toWrite)
                                        cursor += toWrite
                                    }
                                }
                            }
                            if (cursor > end) {
                                chunkDone = true
                                break
                            }
                            if (cursor == before) {
                                throw java.io.IOException("Empty range at $cursor")
                            }
                        } catch (_: Exception) {
                            if (attempt < 3) Thread.sleep(200L * attempt)
                        }
                    }
                    if (!chunkDone) break
                }
                out?.close()
                out = null
                val pf = partFile
                val ff = finalFile
                if (pf != null && ff != null && cursor == clen && pf.length() == clen) {
                    if (ff.exists()) ff.delete()
                    return pf.renameTo(ff)
                }
                pf?.delete()
                return false
            } catch (_: Exception) {
                runCatching { out?.close() }
                partFile?.delete()
                return false
            }
        }

        return Http.client.newCall(buildRequest(null)).execute().use { resp ->
            if (isYouTube && resp.code in setOf(403, 404, 410)) {
                StreamResolver.onPlaybackRefused(resolved.url, resp.code)
                return@use false
            }
            if (!resp.isSuccessful) return@use false
            val body = resp.body
            val ext = extensionFor(resp.header("Content-Type").orEmpty().lowercase())
            val partFile = File(destDir, "$safeId.$ext.part")
            val finalFile = File(destDir, "$safeId.$ext")
            body.byteStream().use { input ->
                partFile.outputStream().use { output ->
                    input.copyTo(output, bufferSize = 64 * 1024)
                }
            }
            if (partFile.length() > 0L) {
                if (finalFile.exists()) finalFile.delete()
                partFile.renameTo(finalFile)
                true
            } else {
                partFile.delete()
                false
            }
        }
    }

    private fun sanitizeId(id: String): String = id.replace(Regex("[^a-zA-Z0-9_-]"), "_")

    private fun escape(s: String): String = s.replace("\\", "\\\\").replace("\t", "\\t").replace("\n", "\\n")

    private fun unescape(s: String): String = s.replace("\\n", "\n").replace("\\t", "\t").replace("\\\\", "\\")

    private fun encodeSongLine(song: Song): String = listOf(
        escape(song.videoId),
        escape(song.title),
        escape(song.artist),
        escape(song.thumbnailUrl.orEmpty()),
        escape(song.durationText.orEmpty()),
        escape(song.artistId.orEmpty()),
        escape(song.albumId.orEmpty()),
        escape(song.albumName.orEmpty()),
    ).joinToString("\t")

    private fun parseSongLine(line: String): Song? {
        val parts = line.split("\t")
        if (parts.size < 3) return null
        return Song(
            videoId = unescape(parts[0]),
            title = unescape(parts[1]),
            artist = unescape(parts[2]),
            thumbnailUrl = parts.getOrNull(3)?.let { unescape(it) }?.ifBlank { null },
            durationText = parts.getOrNull(4)?.let { unescape(it) }?.ifBlank { null },
            artistId = parts.getOrNull(5)?.let { unescape(it) }?.ifBlank { null },
            albumId = parts.getOrNull(6)?.let { unescape(it) }?.ifBlank { null },
            albumName = parts.getOrNull(7)?.let { unescape(it) }?.ifBlank { null },
        )
    }
}
