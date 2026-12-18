package com.music.ondelo.data

/**
 * Logging hook for the shared code. Nothing is written until an app sets
 * [sink]; each app decides where messages end up.
 */
object DebugLog {
    fun interface Sink {
        fun log(level: Char, tag: String, message: String, error: Throwable?)
    }

    @Volatile
    var sink: Sink? = null

    private fun emit(level: Char, tag: String, message: String, error: Throwable? = null) {
        sink?.log(level, tag, message, error)
    }

    fun d(tag: String, message: String) = emit('D', tag, message)
    fun i(tag: String, message: String) = emit('I', tag, message)
    fun w(tag: String, message: String) = emit('W', tag, message)
    fun w(tag: String, message: String, error: Throwable) = emit('W', tag, message, error)
    fun e(tag: String, message: String) = emit('E', tag, message)
    fun e(tag: String, message: String, error: Throwable) = emit('E', tag, message, error)
}
