package com.music.ondelo.playback.smart

/** Lets the platform decide where analysis warnings are written. */
object AnalysisLog {
    private var handler: ((String, Throwable?) -> Unit)? = null

    fun install(sink: (String, Throwable?) -> Unit) {
        handler = sink
    }

    fun warn(message: String, error: Throwable? = null) {
        handler?.invoke(message, error)
    }
}
