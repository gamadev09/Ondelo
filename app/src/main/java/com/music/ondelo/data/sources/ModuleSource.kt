package com.music.ondelo.data.sources

import com.music.ondelo.data.model.Song
import java.util.Locale
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull

/**
 * Legacy JS module source stub.
 * QuickJS module execution has been removed in favor of plain HTTP [AddonSource]s;
 * this stub preserves shared tier/validation helpers and config compatibility.
 */
class ModuleSource(private val config: SourceConfig) : MusicSource {
    override val configId: String = config.id
    override val kind: SourceKind = config.kind
    override val displayName: String = config.displayName

    override suspend fun health(): SourceHealth =
        SourceHealth.Unreachable("Legacy JS modules have been removed; use an HTTP Addon source instead.")

    override suspend fun search(
        query: String,
        limit: Int,
        waitForAll: Boolean,
        request: StreamRequest?,
        target: TrackMatcher.Target?,
    ): List<Song> = emptyList()

    override suspend fun stream(trackId: String, request: StreamRequest): SourceStream? = null

    companion object {
        const val LOSSLESS = "LOSSLESS"
        const val HIGH = "HIGH"
        const val LOW = "LOW"
        const val DOLBY = "DOLBY"
        val TIERS = listOf(LOW, HIGH, LOSSLESS)

        const val LOW_CEILING_KBPS = 128

        private val LOSSLESS_HINTS =
            listOf("LOSSLESS", "FLAC", "ALAC", "HI-RES", "HI_RES", "HIRES", "24-BIT", "16-BIT", "WAV")
        private val LOW_HINTS = listOf("LOW", "128", "96KBPS", "64")
        private val HIGH_HINTS = listOf("HIGH", "320", "MP3", "AAC", "M4A", "OPUS", "OGG")

        fun qualityTier(label: String): String? {
            val text = label.uppercase(Locale.ROOT)
            return when {
                text.isBlank() -> null
                LOSSLESS_HINTS.any { it in text } -> LOSSLESS
                LOW_HINTS.any { it in text } -> LOW
                HIGH_HINTS.any { it in text } -> HIGH
                else -> null
            }
        }

        fun malformed(url: String): Boolean {
            if (url.toHttpUrlOrNull() == null) return true
            val schemeEnd = url.indexOf("://")
            if (schemeEnd < 0) return false
            val originEnd = url.indexOf('/', schemeEnd + 3)
            if (originEnd < 0) return false
            return url.indexOf(url.substring(0, originEnd), originEnd) >= 0
        }

        internal fun unplayable(format: StreamFormat, atmosAllowed: Boolean): Boolean =
            format.isDolbyAtmos && !atmosAllowed
    }
}
