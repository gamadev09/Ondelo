package com.music.ondelo.data

/**
 * A clock in milliseconds that never jumps with wall-clock changes. Apps may
 * replace [nowMs]; Android uses one that keeps running while the device sleeps.
 */
object MonotonicClock {
    private val start = System.nanoTime()

    @Volatile
    var nowMs: () -> Long = { (System.nanoTime() - start) / 1_000_000L }
}
