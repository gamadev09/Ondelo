package com.music.ondelo.data.settings

/**
 * How much CPU the background track analysis may use. It does not change how
 * transitions sound.
 */
enum class AutomixPerformanceMode(val inferenceThreads: Int) {
    EFFICIENT(1),
    BALANCED(2),
    PERFORMANCE(4),
    ;

    /** In the lowest mode analysis steps aside while music is playing. */
    val yieldsToPlayback: Boolean get() = this == EFFICIENT
}
