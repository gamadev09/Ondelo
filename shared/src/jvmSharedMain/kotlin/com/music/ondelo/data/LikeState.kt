package com.music.ondelo.data

import com.music.ondelo.data.model.LikeStatus
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.update

/**
 * Like/dislike choices made while the app is running, keyed by video id.
 * Every screen and the playback service read the same map, so a change made
 * in one place shows everywhere at once. These entries take priority over
 * whatever the library said when it was loaded.
 */
object LikeState {
    private val state = MutableStateFlow<Map<String, LikeStatus>>(emptyMap())
    val overrides: StateFlow<Map<String, LikeStatus>> = state

    fun set(videoId: String, status: LikeStatus) {
        state.update { it + (videoId to status) }
    }

    /**
     * Stores a rating found in a track's menu. Ignored when the menu gives no
     * real rating (null or INDIFFERENT) or when the user already rated the
     * track in this session.
     */
    fun rememberStated(videoId: String, stated: LikeStatus?) {
        if (stated == null || stated == LikeStatus.INDIFFERENT) return
        if (state.value.containsKey(videoId)) return
        set(videoId, stated)
    }

    /** Marks these ids as liked, leaving any rating already set this session alone. */
    fun seedLiked(videoIds: Set<String>) {
        val missing = videoIds.filterNot { state.value.containsKey(it) }
        if (missing.isEmpty()) return
        state.update { current -> current + missing.filterNot(current::containsKey).associateWith { LikeStatus.LIKE } }
    }

    fun clear() {
        state.value = emptyMap()
    }
}
