package com.music.ondelo.desktop

import com.music.ondelo.data.Http
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonPrimitive
import okhttp3.Request
import java.util.Locale

internal data class DesktopUpdateInfo(
    val version: String,
    val downloadUrl: String,
    val releaseUrl: String,
    val notes: String?,
)

internal object DesktopUpdateChecker {
    const val CURRENT_VERSION = "1.0.0"
    private const val LATEST_RELEASE_URL = "https://api.github.com/repos/gamadev09/Ondelo/releases/latest"
    private val json = Json { ignoreUnknownKeys = true }

    suspend fun check(): DesktopUpdateInfo? = withContext(Dispatchers.IO) {
        runCatching {
            val req = Request.Builder()
                .url(LATEST_RELEASE_URL)
                .header("Accept", "application/vnd.github+json")
                .header("User-Agent", "Ondelo-Desktop/$CURRENT_VERSION")
                .build()
            val body = Http.client.newCall(req).execute().use { resp ->
                if (resp.isSuccessful) resp.body?.string() else null
            } ?: return@runCatching null

            val release = json.parseToJsonElement(body) as? JsonObject ?: return@runCatching null
            val tag = release["tag_name"]?.jsonPrimitive?.contentOrNull ?: return@runCatching null
            val htmlUrl = release["html_url"]?.jsonPrimitive?.contentOrNull ?: return@runCatching null
            val notes = release["body"]?.jsonPrimitive?.contentOrNull?.trim()?.takeIf { it.isNotEmpty() }
            val latest = tag.removePrefix("v").removePrefix("V")
            if (!isNewer(latest, CURRENT_VERSION)) return@runCatching null

            val assetUrl = pickAssetForCurrentOs(release) ?: htmlUrl
            DesktopUpdateInfo(version = latest, downloadUrl = assetUrl, releaseUrl = htmlUrl, notes = notes)
        }.getOrNull()
    }

    private fun pickAssetForCurrentOs(release: JsonObject): String? {
        val os = System.getProperty("os.name").orEmpty().lowercase(Locale.ROOT)
        val extensions = when {
            "win" in os -> listOf(".exe", ".msi")
            "mac" in os -> listOf(".dmg", ".pkg")
            else -> listOf(".appimage", ".deb", ".rpm")
        }
        val assets = release["assets"]?.jsonArray?.mapNotNull { it as? JsonObject }.orEmpty()
        for (ext in extensions) {
            val hit = assets.firstOrNull { asset ->
                val name = asset["name"]?.jsonPrimitive?.contentOrNull.orEmpty().lowercase(Locale.ROOT)
                name.endsWith(ext)
            }
            val url = hit?.get("browser_download_url")?.jsonPrimitive?.contentOrNull
            if (!url.isNullOrBlank()) return url
        }
        return null
    }

    private fun parseParts(raw: String): List<Int> {
        val base = raw.substringBefore('-')
        return base.split('.').map { it.toIntOrNull() ?: 0 }
    }

    private fun isNewer(latest: String, current: String): Boolean {
        val l = parseParts(latest)
        val c = parseParts(current)
        for (i in 0 until maxOf(l.size, c.size)) {
            val a = l.getOrElse(i) { 0 }
            val b = c.getOrElse(i) { 0 }
            if (a != b) return a > b
        }
        return false
    }
}
