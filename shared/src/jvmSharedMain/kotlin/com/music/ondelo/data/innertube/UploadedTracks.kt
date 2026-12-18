package com.music.ondelo.data.innertube

import java.util.concurrent.ConcurrentHashMap

/** Remembers which video ids are the user's own uploads; those need a different request. */
object UploadedTracks {
    private const val LIMIT = 20_000
    private val known: MutableSet<String> = ConcurrentHashMap.newKeySet()

    fun mark(videoId: String) {
        if (videoId.isBlank()) return
        // A simple cap: start over rather than grow without bound.
        if (known.size >= LIMIT) known.clear()
        known += videoId
    }

    fun contains(videoId: String): Boolean = known.contains(videoId)

    /** Called on account switch: the uploads belong to the previous account. */
    fun clear() = known.clear()
}
