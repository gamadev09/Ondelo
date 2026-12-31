package com.music.ondelo.desktop

import com.music.ondelo.data.Http
import com.music.ondelo.data.innertube.StreamResolver
import com.music.ondelo.data.model.Song
import com.music.ondelo.data.sources.StreamFormat
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.Request
import okhttp3.Response
import java.io.File
import java.net.URI
import java.net.URLDecoder
import java.net.URLEncoder
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap

enum class DesktopSourceKind(
    val label: String,
    val detail: String,
    val needsServer: Boolean,
    val canServeLossless: Boolean,
    val rank: Int,
) {
    ADDON(
        label = "Addon",
        detail = "An HTTP/JSON addon server (/manifest.json, /search, /stream). Supports FLAC / Lossless / Hi-Res.",
        needsServer = true,
        canServeLossless = true,
        rank = 0,
    ),
    YOUTUBE(
        label = "YouTube Music",
        detail = "Full catalogue fallback at Opus (~171 kbps).",
        needsServer = false,
        canServeLossless = false,
        rank = 1,
    ),
}

data class DesktopAddonQualityOption(
    val value: String,
    val label: String,
)

data class DesktopSourceConfig(
    val id: String = UUID.randomUUID().toString(),
    val kind: DesktopSourceKind,
    val label: String = "",
    val baseUrl: String = "",
    val enabled: Boolean = true,
    val allowDownloads: Boolean = true,
    val qualityOptions: List<DesktopAddonQualityOption> = emptyList(),
    val pickedQuality: String? = null,
) {
    val activeQuality: DesktopAddonQualityOption?
        get() = qualityOptions.firstOrNull { it.value == pickedQuality } ?: qualityOptions.firstOrNull()

    val displayName: String
        get() = label.ifBlank {
            baseUrl.takeIf { it.isNotBlank() }
                ?.let { runCatching { URI(it).host }.getOrNull() }
                ?: kind.label
        }

    val isComplete: Boolean
        get() = !kind.needsServer || baseUrl.isNotBlank()
}

sealed interface DesktopSourceHealth {
    data class Ok(val detail: String? = null) : DesktopSourceHealth
    data class Unreachable(val reason: String) : DesktopSourceHealth
}

data class DesktopResolvedStream(
    val url: String,
    val headers: Map<String, String> = emptyMap(),
    val sourceLabel: String = "YouTube Music",
    val format: StreamFormat = StreamFormat(),
    /** `dash` or `hls` when [url] is a list of pieces, null for a plain file. */
    val manifest: String? = null,
)

/**
 * Desktop sources registry matching Android's SourceRegistry:
 * - User-added HTTP/JSON Addons first (rank 0, user-reorderable)
 * - Built-in YouTube Music fallback last (rank 1, cannot be deleted, only toggled)
 * Persisted in `~/.config/sonora/sources.json`.
 */
object DesktopSourceRegistry {
    private const val YOUTUBE_ID = "builtin-youtube"

    private val json = Json {
        isLenient = true
        ignoreUnknownKeys = true
        prettyPrint = true
        encodeDefaults = true
    }

    private val configDir: File
        get() = File(System.getProperty("user.home"), ".config/sonora").apply { mkdirs() }

    private val sourcesFile: File
        get() = File(configDir, "sources.json")

    private val _configs = MutableStateFlow<List<DesktopSourceConfig>>(emptyList())
    val configs: StateFlow<List<DesktopSourceConfig>> = _configs.asStateFlow()

    init {
        load()
    }

    private fun load() {
        val loaded: List<DesktopSourceConfig> = emptyList()

        val withYoutube = if (loaded.any { it.kind == DesktopSourceKind.YOUTUBE }) {
            loaded
        } else {
            loaded + DesktopSourceConfig(
                id = YOUTUBE_ID,
                kind = DesktopSourceKind.YOUTUBE,
                label = "YouTube Music",
                enabled = true,
            )
        }
        _configs.value = sortByRank(withYoutube)
    }

    private fun save(list: List<DesktopSourceConfig>) {
        val sorted = sortByRank(list)
        _configs.value = sorted
        runCatching {
            val arr = buildJsonArray {
                sorted.forEach { cfg ->
                    add(
                        buildJsonObject {
                            put("id", cfg.id)
                            put("kind", cfg.kind.name)
                            put("label", cfg.label)
                            put("baseUrl", cfg.baseUrl)
                            put("enabled", cfg.enabled)
                            put("allowDownloads", cfg.allowDownloads)
                            cfg.pickedQuality?.let { put("pickedQuality", it) }
                            put(
                                "qualityOptions",
                                buildJsonArray {
                                    cfg.qualityOptions.forEach { q ->
                                        add(
                                            buildJsonObject {
                                                put("value", q.value)
                                                put("label", q.label)
                                            },
                                        )
                                    }
                                },
                            )
                        },
                    )
                }
            }
            sourcesFile.writeText(arr.toString())
        }
    }

    private fun sortByRank(list: List<DesktopSourceConfig>): List<DesktopSourceConfig> =
        list.sortedBy { it.kind.rank }

    fun active(): List<DesktopSourceConfig> =
        _configs.value.filter { it.enabled && it.isComplete }

    fun activeAddons(): List<DesktopSourceConfig> =
        active().filter { it.kind == DesktopSourceKind.ADDON }

    fun byId(id: String): DesktopSourceConfig? =
        _configs.value.firstOrNull { it.id == id }

    fun upsert(config: DesktopSourceConfig) {
        val normalized = if (config.kind == DesktopSourceKind.ADDON) {
            config.copy(baseUrl = DesktopAddonClient.normalizeBase(config.baseUrl))
        } else config
        val current = _configs.value.toMutableList()
        val idx = current.indexOfFirst { it.id == normalized.id }
        if (idx >= 0) current[idx] = normalized else current.add(0, normalized)
        save(current)
    }

    fun remove(id: String) {
        val target = byId(id) ?: return
        if (target.kind == DesktopSourceKind.YOUTUBE) return
        save(_configs.value.filterNot { it.id == id })
    }

    fun setEnabled(id: String, enabled: Boolean) {
        save(_configs.value.map { if (it.id == id) it.copy(enabled = enabled) else it })
    }

    fun setPickedQuality(id: String, quality: String?) {
        save(_configs.value.map { if (it.id == id) it.copy(pickedQuality = quality) else it })
    }

    fun moveAddon(id: String, delta: Int) {
        val addons = _configs.value.filter { it.kind == DesktopSourceKind.ADDON }.toMutableList()
        val rest = _configs.value.filterNot { it.kind == DesktopSourceKind.ADDON }
        val idx = addons.indexOfFirst { it.id == id }
        if (idx < 0) return
        val newIdx = (idx + delta).coerceIn(0, addons.lastIndex)
        if (newIdx == idx) return
        val item = addons.removeAt(idx)
        addons.add(newIdx, item)
        save(addons + rest)
    }

    fun trackUri(configId: String, trackId: String): String {
        val s = URLEncoder.encode(configId, "UTF-8")
        val t = URLEncoder.encode(trackId, "UTF-8")
        return "sonora-source://$s/$t"
    }

    fun parseTrackUri(videoId: String): Pair<String, String>? {
        if (!videoId.startsWith("sonora-source://")) return null
        val rest = videoId.removePrefix("sonora-source://")
        val slash = rest.indexOf('/')
        if (slash <= 0 || slash >= rest.lastIndex) return null
        val configId = URLDecoder.decode(rest.substring(0, slash), "UTF-8")
        val trackId = URLDecoder.decode(rest.substring(slash + 1), "UTF-8")
        return configId to trackId
    }
}

/**
 * Plain HTTP/JSON Addon client matching Android's AddonClient protocol:
 * - GET /manifest.json
 * - GET /search?q=...&limit=...
 * - GET /stream/{id}
 */
object DesktopAddonClient {
    private val json = Json {
        isLenient = true
        ignoreUnknownKeys = true
        coerceInputValues = true
    }

    private val inlineStreamUrls = ConcurrentHashMap<String, String>()

    fun normalizeBase(raw: String): String {
        val trimmed = raw.trim().removeSuffix("/")
        return trimmed.removeSuffix("/manifest.json").removeSuffix("/")
    }

    suspend fun checkHealthAndManifest(config: DesktopSourceConfig): Pair<DesktopSourceHealth, DesktopSourceConfig> =
        withContext(Dispatchers.IO) {
            val base = normalizeBase(config.baseUrl)
            if (base.isBlank()) {
                return@withContext DesktopSourceHealth.Unreachable("URL is empty") to config
            }
            val manifestUrl = "$base/manifest.json"
            val result = runCatching {
                val req = Request.Builder().url(manifestUrl).get().build()
                Http.client.newCall(req).execute().use { resp ->
                    if (!resp.isSuccessful) {
                        throw IllegalStateException("HTTP ${resp.code}")
                    }
                    val body = resp.body?.string().orEmpty()
                    val obj = json.parseToJsonElement(body).jsonObject
                    val name = obj["name"]?.jsonPrimitive?.contentOrNull.orEmpty()
                    val version = obj["version"]?.jsonPrimitive?.contentOrNull.orEmpty()
                    val allowDl = obj["allowDownloads"].asBoolFlag() ?: true
                    val qualities = parseQualityOptions(obj)
                    val updated = config.copy(
                        label = config.label.ifBlank { name },
                        allowDownloads = allowDl,
                        qualityOptions = qualities,
                    )
                    val detail = listOfNotNull(
                        name.takeIf { it.isNotBlank() },
                        version.takeIf { it.isNotBlank() }?.let { "v$it" },
                    ).joinToString(" ").ifBlank { "Connected" }
                    DesktopSourceHealth.Ok(detail) to updated
                }
            }
            result.getOrElse { err ->
                DesktopSourceHealth.Unreachable(err.message ?: "Connection failed") to config
            }
        }

    suspend fun search(
        config: DesktopSourceConfig,
        query: String,
        limit: Int = 20,
        title: String = "",
        artist: String = "",
    ): List<Song> = withContext(Dispatchers.IO) {
        val base = normalizeBase(config.baseUrl)
        val urlBuilder = "$base/search".toHttpUrlOrNull()?.newBuilder() ?: return@withContext emptyList()
        urlBuilder.addQueryParameter("q", query)
        urlBuilder.addQueryParameter("limit", limit.toString())
        if (title.isNotBlank()) urlBuilder.addQueryParameter("title", title.trim())
        if (artist.isNotBlank()) urlBuilder.addQueryParameter("artist", artist.trim())
        config.activeQuality?.value?.let { urlBuilder.addQueryParameter("quality", it) }

        runCatching {
            val req = Request.Builder().url(urlBuilder.build()).get().build()
            answered(req).use { resp ->
                if (!resp.isSuccessful) {
                    System.err.println("[DesktopAddon] search(${config.displayName}) HTTP ${resp.code}")
                    return@withContext emptyList()
                }
                val body = resp.body.string()
                val root = json.parseToJsonElement(body)
                val items = when (root) {
                    is JsonObject -> root["tracks"]?.jsonArray
                        ?: root["results"]?.jsonArray
                        ?: root["items"]?.jsonArray
                        ?: root["data"]?.jsonArray
                        ?: emptyList()
                    else -> root.jsonArray
                }
                items.mapNotNull { el ->
                    val obj = el as? JsonObject ?: return@mapNotNull null
                    val id = obj["id"]?.jsonPrimitive?.contentOrNull
                        ?: obj["trackId"]?.jsonPrimitive?.contentOrNull
                        ?: return@mapNotNull null
                    val title = obj["title"]?.jsonPrimitive?.contentOrNull
                        ?: obj["name"]?.jsonPrimitive?.contentOrNull
                        ?: return@mapNotNull null
                    val artist = obj["artist"]?.jsonPrimitive?.contentOrNull
                        ?: obj["artists"]?.let { a ->
                            runCatching {
                                a.jsonArray.mapNotNull { item ->
                                    (item as? JsonObject)?.get("name")?.jsonPrimitive?.contentOrNull
                                        ?: (item as? JsonPrimitive)?.contentOrNull
                                }.joinToString(", ")
                            }.getOrNull()
                        }
                        ?: ""
                    val album = (obj["album"] as? JsonObject)?.get("title")?.jsonPrimitive?.contentOrNull
                        ?: (obj["album"] as? JsonObject)?.get("name")?.jsonPrimitive?.contentOrNull
                        ?: obj["album"]?.jsonPrimitive?.contentOrNull
                        ?: ""
                    val thumb = obj["artwork"]?.jsonPrimitive?.contentOrNull
                        ?: obj["thumbnail"]?.jsonPrimitive?.contentOrNull
                        ?: obj["cover"]?.jsonPrimitive?.contentOrNull
                        ?: obj["image"]?.jsonPrimitive?.contentOrNull
                    val durationSec = obj["duration"]?.jsonPrimitive?.intOrNull
                        ?: obj["durationSec"]?.jsonPrimitive?.intOrNull
                        ?: obj["durationMs"]?.jsonPrimitive?.doubleOrNull?.let { (it / 1000.0).toInt() }
                    val durText = durationSec?.takeIf { it > 0 }?.let { "%d:%02d".format(it / 60, it % 60) } ?: ""

                    val inlineUrl = obj["streamURL"]?.jsonPrimitive?.contentOrNull
                        ?: obj["streamUrl"]?.jsonPrimitive?.contentOrNull
                        ?: obj["url"]?.jsonPrimitive?.contentOrNull
                    val trackUri = DesktopSourceRegistry.trackUri(config.id, id)
                    if (!inlineUrl.isNullOrBlank()) {
                        inlineStreamUrls[trackUri] = inlineUrl
                    }

                    Song(
                        videoId = trackUri,
                        title = title,
                        artist = artist,
                        thumbnailUrl = thumb,
                        durationText = durText.ifBlank { null },
                        albumName = album.ifBlank { null },
                        sourceQuality = if (offersLossless(obj)) "LOSSLESS" else null,
                        sourceHiRes = offersHiRes(obj),
                    )
                }
            }
        }.onFailure { if (it is CancellationException) throw it }.getOrDefault(emptyList())
    }

    suspend fun stream(config: DesktopSourceConfig, trackId: String): DesktopResolvedStream? =
        withContext(Dispatchers.IO) {
            val base = normalizeBase(config.baseUrl)
            val urlBuilder = base.toHttpUrlOrNull()?.newBuilder()
                ?.addPathSegment("stream")
                ?.addPathSegment(trackId)
                ?: return@withContext null
            config.activeQuality?.value?.let { urlBuilder.addQueryParameter("quality", it) }

            runCatching {
                val req = Request.Builder().url(urlBuilder.build()).get().build()
                answered(req).use { resp ->
                    if (!resp.isSuccessful) {
                        System.err.println("[DesktopAddon] stream(${config.displayName}, $trackId) HTTP ${resp.code}")
                        return@withContext null
                    }
                    val body = resp.body.string()
                    val root = json.parseToJsonElement(body).jsonObject
                    val obj = root["streams"]?.jsonArray?.firstOrNull()?.let { it as? JsonObject } ?: root
                    val streamUrl = obj["url"]?.jsonPrimitive?.contentOrNull
                        ?: obj["streamUrl"]?.jsonPrimitive?.contentOrNull
                        ?: obj["streamURL"]?.jsonPrimitive?.contentOrNull
                        ?: inlineStreamUrls[DesktopSourceRegistry.trackUri(config.id, trackId)]
                        ?: return@withContext null
                    val scheme = (obj["encrypted"] as? JsonPrimitive)?.contentOrNull.orEmpty().lowercase()
                    if (scheme !in listOf("", "0", "false", "none")) {
                        System.err.println("[DesktopAddon] stream(${config.displayName}, $trackId) is protected")
                        return@withContext null
                    }
                    val headers = obj["headers"]?.let { h ->
                        runCatching {
                            h.jsonObject.mapValues { it.value.jsonPrimitive.content }
                        }.getOrDefault(emptyMap())
                    } ?: emptyMap()
                    val rawCodec = obj["codec"]?.jsonPrimitive?.contentOrNull
                        ?: obj["format"]?.jsonPrimitive?.contentOrNull
                        ?: obj["mimeType"]?.jsonPrimitive?.contentOrNull
                        ?: obj["contentType"]?.jsonPrimitive?.contentOrNull
                    val codec = normalizeCodec(rawCodec, streamUrl)
                    val bitrate = obj["bitrate"]?.jsonPrimitive?.intOrNull
                        ?: obj["kbps"]?.jsonPrimitive?.intOrNull
                    val sampleRate = obj["sampleRate"]?.jsonPrimitive?.intOrNull
                        ?: obj["sampleRateHz"]?.jsonPrimitive?.intOrNull
                    val bitDepth = obj["bitDepth"]?.jsonPrimitive?.intOrNull
                    DesktopResolvedStream(
                        url = streamUrl,
                        headers = headers,
                        sourceLabel = config.displayName,
                        format = StreamFormat(
                            codec = codec,
                            kbps = bitrate,
                            sampleRateHz = sampleRate,
                            bitDepth = bitDepth,
                        ),
                        manifest = manifestKind(obj, streamUrl),
                    )
                }
            }.onFailure { if (it is CancellationException) throw it }.getOrNull()
        }

    /** An addon's answer, asked for again after a while when it says it's being asked too often. */
    private suspend fun answered(request: Request): Response {
        for (seconds in listOf(3L, 8L, 20L)) {
            val response = Http.client.newCall(request).execute()
            if (response.code != 429) return response
            val wait = response.header("Retry-After")?.toLongOrNull()?.coerceIn(1L, 30L) ?: seconds
            response.close()
            delay(wait * 1_000L)
        }
        return Http.client.newCall(request).execute()
    }

    private fun JsonObject.text(key: String): String = (this[key] as? JsonPrimitive)?.contentOrNull.orEmpty().lowercase()

    private fun manifestKind(answer: JsonObject, url: String): String? {
        val declared = answer.text("manifest") + " " + answer.text("mediaType") + " " + answer.text("mimeType")
        val path = url.substringBefore('?').lowercase()
        return when {
            "dash" in declared || path.endsWith(".mpd") -> "dash"
            "hls" in declared || "mpegurl" in declared || path.endsWith(".m3u8") -> "hls"
            else -> null
        }
    }

    private fun tier(track: JsonObject) = track.text("audioQuality") + " " + track.text("format")

    private fun offersHiRes(track: JsonObject) = Regex("hi[-_ ]?res|24[-_ ]?bit").containsMatchIn(tier(track))

    private fun offersLossless(track: JsonObject) = offersHiRes(track) || Regex("lossless|flac|alac").containsMatchIn(tier(track))

    private fun normalizeCodec(raw: String?, url: String): String? {
        val s = raw.orEmpty().lowercase()
        val u = url.lowercase()
        return when {
            s.contains("flac") || u.contains(".flac") -> "flac"
            s.contains("alac") -> "alac"
            s.contains("wav") || u.contains(".wav") -> "wav"
            s.contains("aiff") -> "aiff"
            s.contains("dsf") -> "dsf"
            s.contains("opus") -> "opus"
            s.contains("aac") || s.contains("mp4a") -> "aac"
            s.contains("mp3") || s.contains("mpeg") -> "mp3"
            else -> raw?.lowercase()?.takeIf { it.isNotBlank() }
        }
    }

    private fun parseQualityOptions(manifest: JsonObject): List<DesktopAddonQualityOption> {
        val settings = manifest["settings"]?.jsonArray ?: return emptyList()
        val qualitySetting = settings.firstOrNull {
            (it as? JsonObject)?.get("key")?.jsonPrimitive?.contentOrNull == "quality"
        } as? JsonObject ?: return emptyList()
        val options = qualitySetting["options"]?.jsonArray ?: return emptyList()
        return options.mapNotNull { el ->
            when (el) {
                is JsonPrimitive -> el.contentOrNull?.let { DesktopAddonQualityOption(it, it) }
                is JsonObject -> {
                    val value = el["value"]?.jsonPrimitive?.contentOrNull ?: return@mapNotNull null
                    val label = el["label"]?.jsonPrimitive?.contentOrNull ?: value
                    DesktopAddonQualityOption(value, label)
                }
                else -> null
            }
        }.distinctBy { it.value }
    }

    private fun JsonElement?.asBoolFlag(): Boolean? {
        val p = this as? JsonPrimitive ?: return null
        p.booleanOrNull?.let { return it }
        p.intOrNull?.let { return it != 0 }
        return when (p.contentOrNull?.lowercase()) {
            "true", "1", "yes" -> true
            "false", "0", "no" -> false
            else -> null
        }
    }
}

/**
 * Resolves a Song into a playable stream URL by walking active sources in rank order:
 * 1. If the song is already pinned to a specific addon (`sonora-source://...`), stream directly from it.
 * 2. Otherwise, YouTube Music via [StreamResolver]. An addon's better copy of it comes from [BetterCopies].
 */
object DesktopSourceResolver {
    suspend fun resolve(videoId: String, forDownload: Boolean = false): DesktopResolvedStream {
        // 1. Direct addon track URI
        DesktopSourceRegistry.parseTrackUri(videoId)?.let { (configId, trackId) ->
            val config = DesktopSourceRegistry.byId(configId)
            if (config != null && config.enabled && (!forDownload || config.allowDownloads)) {
                DesktopAddonClient.stream(config, trackId)?.let { return it }
            }
        }

        // 2. YouTube Music
        val ytStream = try {
            StreamResolver.resolveStream(videoId)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            // YouTube's session is renewed now and then, and whatever is asked at that moment fails.
            delay(500L)
            StreamResolver.resolveStream(videoId)
        }
        val codec = when {
            ytStream.mimeType.contains("opus", ignoreCase = true) || ytStream.mimeType.contains("webm", ignoreCase = true) -> "opus"
            ytStream.mimeType.contains("mp4", ignoreCase = true) || ytStream.mimeType.contains("aac", ignoreCase = true) -> "aac"
            else -> ytStream.mimeType.takeIf { it.isNotBlank() }
        }
        return DesktopResolvedStream(
            url = ytStream.url,
            headers = StreamResolver.mediaHeadersFor(ytStream.url),
            sourceLabel = "YouTube Music",
            format = StreamFormat(codec = codec, kbps = ytStream.kbps.takeIf { it > 0 }),
        )
    }
}
