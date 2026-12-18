package com.music.ondelo.playback

/** "Previous" restarts the track instead of going back once it has played this long. */
const val BACK_RESTARTS_AFTER_MS = 10_000L

/**
 * Index of the first upcoming track that AutoPlay added, or the end of the
 * queue when none is left. Tracks the user queues by hand go just above it,
 * and the queue panel puts its AutoPlay heading here.
 *
 * Only tracks after [currentIndex] are considered, so the playing track and
 * everything already played never count, even if AutoPlay added them.
 */
fun autoplaySectionStart(fromAutoplay: List<Boolean>, currentIndex: Int): Int {
    var i = maxOf(0, currentIndex + 1)
    while (i < fromAutoplay.size) {
        if (fromAutoplay[i]) return i
        i++
    }
    return fromAutoplay.size
}
