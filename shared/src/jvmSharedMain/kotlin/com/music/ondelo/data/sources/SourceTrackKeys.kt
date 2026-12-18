package com.music.ondelo.data.sources

/**
 * Queue ids for tracks that come from a configured source look like
 * `src:<configId>::<trackId>`. Anything else is a plain YouTube id.
 */
object SourceTrackKeys {
    const val PREFIX = "src:"
    const val SEPARATOR = "::"

    /** Splits a source key into config id and track id; null for a plain id or a malformed key. */
    fun parse(key: String): Pair<String, String>? {
        if (!key.startsWith(PREFIX)) return null
        val rest = key.substring(PREFIX.length)
        val at = rest.indexOf(SEPARATOR)
        if (at < 1) return null
        return Pair(rest.take(at), rest.drop(at + SEPARATOR.length))
    }
}
