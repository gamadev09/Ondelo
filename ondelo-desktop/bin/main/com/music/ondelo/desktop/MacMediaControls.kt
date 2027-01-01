package com.music.ondelo.desktop

import com.music.ondelo.data.Http
import com.music.ondelo.data.model.Song
import com.sun.jna.Callback
import com.sun.jna.Function
import com.sun.jna.Memory
import com.sun.jna.Native
import com.sun.jna.NativeLibrary
import com.sun.jna.Pointer
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.launch
import okhttp3.Request
import java.util.concurrent.ConcurrentHashMap
import kotlin.math.abs

/**
 * Ondelo in macOS's Now Playing (Control Center, the lock screen, media keys, AirPods), with its own cover
 * and working play, pause, next, previous and seek.
 *
 * mpv would otherwise claim that spot as an unnamed player with its own purple icon, so [DesktopAudioPlayer]
 * turns its media controls off on the Mac. Talks to MediaPlayer.framework over JNA, the way [MacEditMenu] talks
 * to AppKit. Any failure leaves the app as it was, without media controls.
 */
internal object MacMediaControls {
    private val isMacOs = System.getProperty("os.name").orEmpty().lowercase().contains("mac")
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)

    @Volatile private var attached = false
    @Volatile private var player: DesktopAudioPlayer? = null

    private val objc by lazy { NativeLibrary.getInstance("objc") }
    private val system by lazy { NativeLibrary.getInstance("System") }
    private val mediaPlayer by lazy { NativeLibrary.getInstance("/System/Library/Frameworks/MediaPlayer.framework/MediaPlayer") }
    private val message: Function by lazy { objc.getFunction("objc_msgSend") }

    private fun type(name: String): Pointer? = objc.getFunction("objc_getClass").invokePointer(arrayOf(name))
    private fun selector(name: String): Pointer? = objc.getFunction("sel_registerName").invokePointer(arrayOf(name))
    private fun send(to: Pointer?, what: String, vararg with: Any?): Pointer? {
        if (to == null) return null
        return message.invokePointer(arrayOf(to, selector(what), *with))
    }

    private fun sendVoid(to: Pointer?, what: String, vararg with: Any?) {
        if (to == null) return
        message.invokeVoid(arrayOf(to, selector(what), *with))
    }

    private fun sendDouble(to: Pointer?, what: String): Double {
        if (to == null) return 0.0
        return message.invokeDouble(arrayOf(to, selector(what)))
    }

    private fun text(value: String): Pointer? = send(type("NSString"), "stringWithUTF8String:", value)
    private fun number(value: Double): Pointer? = send(type("NSNumber"), "numberWithDouble:", value)

    /** A `NSString *` constant exported by MediaPlayer.framework. */
    private fun key(name: String): Pointer? = mediaPlayer.getGlobalVariableAddress(name).getPointer(0)

    /** The functions macOS calls for a remote command. Held here for good: macOS keeps only the address. */
    private interface Handler : Callback {
        fun invoke(self: Pointer?, command: Pointer?, event: Pointer?): Long
    }

    private val handlers = ConcurrentHashMap.newKeySet<Handler>()

    private interface Work : Callback {
        fun invoke(context: Pointer?)
    }

    private val waiting = ConcurrentHashMap.newKeySet<Work>()

    private fun onMainThread(action: () -> Unit) {
        runCatching {
            lateinit var next: Work
            next = object : Work {
                override fun invoke(context: Pointer?) {
                    runCatching(action)
                    waiting -= next
                }
            }
            waiting += next
            system.getFunction("dispatch_async_f").invokeVoid(arrayOf(system.getGlobalVariableAddress("_dispatch_main_q"), null, next))
        }
    }

    // What's been published, so that a change is only sent when there is one. Read and written on the main thread.
    private var cover: Pointer? = null
    private var coverFor: String? = null
    private var lastElapsedMs = 0L
    private var lastPublishedAt = 0L
    private var lastPlaying = false

    fun attach(player: DesktopAudioPlayer) {
        if (!isMacOs || attached || Native.POINTER_SIZE != 8) return
        attached = true
        this.player = player
        onMainThread { registerCommands() }
        scope.launch {
            combine(player.currentSong, player.isPlaying, player.durationMs) { song, playing, duration -> Triple(song, playing, duration) }
                .distinctUntilChanged()
                .collect { (song, playing, duration) ->
                    publish(song, playing, duration, player.positionMs.value)
                    song?.thumbnailUrl?.let { loadCover(song, it) }
                }
        }
        // A seek moves the bar without a song or play state changing: publish it when the position jumps.
        scope.launch {
            var expected = player.positionMs.value
            var at = System.currentTimeMillis()
            while (true) {
                delay(1_000L)
                val now = System.currentTimeMillis()
                val pos = player.positionMs.value
                if (player.isPlaying.value) expected += now - at
                at = now
                if (abs(pos - expected) > 2_000L) {
                    publish(player.currentSong.value, player.isPlaying.value, player.durationMs.value, pos)
                }
                expected = pos
            }
        }
    }

    private fun publish(song: Song?, playing: Boolean, durationMs: Long, positionMs: Long) = onMainThread {
        val center = send(type("MPNowPlayingInfoCenter"), "defaultCenter") ?: return@onMainThread
        if (song == null) {
            sendVoid(center, "setNowPlayingInfo:", null)
            sendVoid(center, "setPlaybackState:", STATE_STOPPED)
            return@onMainThread
        }
        val info = send(type("NSMutableDictionary"), "dictionary") ?: return@onMainThread
        fun put(constant: String, value: Pointer?) {
            if (value != null) sendVoid(info, "setObject:forKey:", value, key(constant))
        }
        put("MPMediaItemPropertyTitle", text(song.title))
        put("MPMediaItemPropertyArtist", text(song.artist))
        song.albumName?.takeIf { it.isNotBlank() }?.let { put("MPMediaItemPropertyAlbumTitle", text(it)) }
        if (durationMs > 0L) put("MPMediaItemPropertyPlaybackDuration", number(durationMs / 1000.0))
        put("MPNowPlayingInfoPropertyElapsedPlaybackTime", number(positionMs / 1000.0))
        put("MPNowPlayingInfoPropertyPlaybackRate", number(if (playing) 1.0 else 0.0))
        if (coverFor == song.thumbnailUrl) cover?.let { put("MPMediaItemPropertyArtwork", it) }
        sendVoid(center, "setNowPlayingInfo:", info)
        sendVoid(center, "setPlaybackState:", if (playing) STATE_PLAYING else STATE_PAUSED)
        lastElapsedMs = positionMs
        lastPublishedAt = System.currentTimeMillis()
        lastPlaying = playing
    }

    /** Fetches the cover, and publishes the song again with it. */
    private fun loadCover(song: Song, url: String) {
        if (coverFor == url) return
        scope.launch {
            val bytes = runCatching {
                Http.client.newCall(Request.Builder().url(url).build()).execute().use { if (it.isSuccessful) it.body.bytes() else null }
            }.getOrNull() ?: return@launch
            if (bytes.isEmpty()) return@launch
            onMainThread {
                val memory = Memory(bytes.size.toLong()).also { it.write(0, bytes, 0, bytes.size) }
                val data = send(type("NSData"), "dataWithBytes:length:", memory, bytes.size.toLong())
                val image = send(send(type("NSImage"), "alloc"), "initWithData:", data) ?: return@onMainThread
                val artwork = send(send(type("MPMediaItemArtwork"), "alloc"), "initWithImage:", image) ?: return@onMainThread
                cover?.let { sendVoid(it, "release") }
                cover = artwork
                coverFor = url
                sendVoid(image, "release")
                val current = player ?: return@onMainThread
                if (current.currentSong.value?.thumbnailUrl == url) {
                    publish(current.currentSong.value, current.isPlaying.value, current.durationMs.value, current.positionMs.value)
                }
            }
        }
    }

    /** Hooks play, pause, next, previous and the scrubber up to [player], on the system's command centre. */
    private fun registerCommands() {
        val center = send(type("MPRemoteCommandCenter"), "sharedCommandCenter") ?: return
        val superclass = type("NSObject")
        val cls = objc.getFunction("objc_allocateClassPair").invokePointer(arrayOf(superclass, "OndeloRemoteTarget", 0L)) ?: return

        fun method(name: String, action: (Pointer?) -> Unit) {
            val handler = object : Handler {
                override fun invoke(self: Pointer?, command: Pointer?, event: Pointer?): Long {
                    runCatching { action(event) }
                    return SUCCESS
                }
            }
            handlers += handler
            objc.getFunction("class_addMethod").invokeInt(arrayOf(cls, selector(name), handler, "q@:@"))
        }

        method("onPlay:") { if (player?.isPlaying?.value == false) player?.togglePlayPause() }
        method("onPause:") { if (player?.isPlaying?.value == true) player?.togglePlayPause() }
        method("onToggle:") { player?.togglePlayPause() }
        method("onNext:") { player?.next() }
        method("onPrevious:") { player?.previous() }
        method("onSeek:") { event ->
            val current = player ?: return@method
            val duration = current.durationMs.value
            if (duration > 0L) current.seekTo((sendDouble(event, "positionTime") * 1000.0 / duration).toFloat())
        }
        objc.getFunction("objc_registerClassPair").invokeVoid(arrayOf(cls))

        val target = send(send(cls, "alloc"), "init") ?: return
        fun command(name: String, action: String) {
            val command = send(center, name) ?: return
            sendVoid(command, "setEnabled:", 1.toByte())
            sendVoid(command, "addTarget:action:", target, selector(action))
        }
        command("playCommand", "onPlay:")
        command("pauseCommand", "onPause:")
        command("togglePlayPauseCommand", "onToggle:")
        command("nextTrackCommand", "onNext:")
        command("previousTrackCommand", "onPrevious:")
        command("changePlaybackPositionCommand", "onSeek:")
    }

    private const val SUCCESS = 0L
    private const val STATE_PLAYING = 1L
    private const val STATE_PAUSED = 2L
    private const val STATE_STOPPED = 3L
}
