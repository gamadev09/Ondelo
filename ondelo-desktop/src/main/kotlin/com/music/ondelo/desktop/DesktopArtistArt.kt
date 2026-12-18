package com.music.ondelo.desktop

import com.music.ondelo.data.AppleCatalogue
import com.music.ondelo.data.Http
import com.music.ondelo.data.model.ArtistPage
import java.net.URLEncoder
import java.util.Optional
import java.util.concurrent.ConcurrentHashMap
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import okhttp3.Request

/** What Apple Music shows at the top of an artist's page: a wide photo, for some a video, and for some a drawn name. */
internal data class ArtistArt(val photo: String?, val video: String?, val logo: String?, val logoAspect: Float)

/**
 * Finds an artist's [ArtistArt] in the data their public Apple Music page carries (the Mac app's `ArtistArtService`).
 * That isn't a published API, so anything unexpected just means no art. An Apple artist only counts when they share
 * a title with the YouTube page: a name alone is often someone else's.
 */
internal object DesktopArtistArt {
    private val settled = ConcurrentHashMap<String, Optional<ArtistArt>>()

    suspend fun of(id: String, name: String, page: ArtistPage): ArtistArt? {
        settled[id]?.let { return it.orElse(null) }
        val key = AppleCatalogue.matchKey(name)
        val titles = AppleCatalogue.keys(AppleCatalogue.titlesOf(page))
        if (key.isEmpty() || titles.isEmpty()) return null
        return withContext(Dispatchers.IO) {
            // A failed request isn't an answer, and isn't kept.
            runCatching { lookup(name, key, titles) }.onSuccess { settled[id] = Optional.ofNullable(it) }.getOrNull()
        }
    }

    private fun lookup(name: String, key: String, titles: Set<String>): ArtistArt? {
        val term = URLEncoder.encode(name, "UTF-8")
        val found = Json.parseToJsonElement(get("https://itunes.apple.com/search?term=$term&entity=musicArtist&limit=5"))
            .jsonObject["results"]?.jsonArray.orEmpty().map { it.jsonObject }
        val artist = found.firstOrNull { result ->
            val id = result.text("artistId")?.toLongOrNull()
            AppleCatalogue.matchKey(result.text("artistName").orEmpty()) == key && id != null && AppleCatalogue.sharesTitles(id, titles)
        } ?: return null
        val page = artist.text("artistLinkUrl")?.substringBefore('?') ?: return null
        return if (page.startsWith("https://music.apple.com/")) read(get(page)) else null
    }

    private fun read(html: String): ArtistArt? {
        val data = html.substringAfter("id=\"serialized-server-data\"", "").substringAfter('>', "").substringBefore("</script>", "")
        if (data.isEmpty()) return null
        val header = header(Json.parseToJsonElement(data)) ?: return null
        fun entry(name: String) = (header[name] as? JsonObject)?.get("dictionary") as? JsonObject
        fun clip(from: String, vararg kinds: String) = kinds.firstNotNullOfOrNull { entry(from)?.get(it) as? JsonObject }

        val video = clip("wideVideoArtwork", "motionArtistWide16x9", "motionArtistFullscreen16x9") ?: clip("videoArtwork", "motionArtistSquare1x1")
        val logo = entry("artistLogo")
        // The video's own first frame where there is one, so it starts without a change of picture.
        val photo = (video?.get("previewFrame") as? JsonObject)?.picture(2000) ?: entry("wideArtwork")?.picture(2000)
            ?: (entry("artwork") ?: entry("colorBackdropArtwork"))?.picture(1200)
        return ArtistArt(
            photo = photo,
            video = video?.text("video")?.takeIf { it.startsWith("https") },
            logo = logo?.picture(1000, "png"),
            logoAspect = logo?.aspect ?: 1f,
        )
    }

    /** The first object anywhere in the page's data that has an `artistLogo`, null for most artists. */
    private fun header(node: JsonElement): JsonObject? = when (node) {
        is JsonObject -> if ("artistLogo" in node) node else node.values.firstNotNullOfOrNull(::header)
        is JsonArray -> node.firstNotNullOfOrNull(::header)
        else -> null
    }

    private val JsonObject.aspect: Float?
        get() {
            val width = (get("width") as? JsonPrimitive)?.intOrNull ?: return null
            val height = (get("height") as? JsonPrimitive)?.intOrNull ?: return null
            return if (width > 0 && height > 0) width.toFloat() / height else null
        }

    private fun JsonObject.picture(width: Int, format: String = "jpg"): String? {
        val template = text("url")?.takeIf { "{w}" in it } ?: return null
        val height = (width / (aspect ?: return null)).toInt()
        return template.replace("{w}", "$width").replace("{h}", "$height").replace("{c}", "bb").replace("{f}", format)
    }

    private fun JsonObject.text(name: String) = (get(name) as? JsonPrimitive)?.contentOrNull

    private fun get(url: String): String {
        val agent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/141.0 Safari/537.36"
        return Http.client.newCall(Request.Builder().url(url).header("User-Agent", agent).build()).execute().use {
            check(it.isSuccessful) { "HTTP ${it.code}" }
            it.body!!.string()
        }
    }
}
