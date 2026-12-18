package com.music.ondelo.desktop.playback.airplay

internal object AirPlayLog {
    private const val PREFIX = "[SonoraAirPlay/"
    private val debug = System.getProperty("sonora.airplay.debug", "true").toBoolean()

    fun d(tag: String, msg: String) {
        if (debug) System.err.println("$PREFIX$tag] $msg")
    }

    fun i(tag: String, msg: String) {
        if (debug) System.err.println("$PREFIX$tag] $msg")
    }

    fun w(tag: String, msg: String, throwable: Throwable? = null) {
        System.err.println("$PREFIX$tag] WARN: $msg" + (throwable?.let { " (${it.message})" } ?: ""))
    }

    fun e(tag: String, msg: String, throwable: Throwable? = null) {
        System.err.println("$PREFIX$tag] ERROR: $msg" + (throwable?.let { " (${it.message})" } ?: ""))
    }
}
