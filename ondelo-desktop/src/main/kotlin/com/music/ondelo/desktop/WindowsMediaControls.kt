package com.music.ondelo.desktop

import com.music.ondelo.data.model.Song
import com.sun.jna.Callback
import com.sun.jna.CallbackReference
import com.sun.jna.Function
import com.sun.jna.Library
import com.sun.jna.Memory
import com.sun.jna.Native
import com.sun.jna.Pointer
import com.sun.jna.WString
import com.sun.jna.ptr.IntByReference
import com.sun.jna.ptr.PointerByReference
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.launch
import java.util.concurrent.Executors

/**
 * Sonora in Windows' media controls (the flyout from the volume keys, the lock screen,
 * Bluetooth headphones): the song, its artist and cover, and buttons that drive Sonora's
 * player, previous and next included.
 *
 * mpv would put up its own otherwise, as "Unknown app", with one song in its playlist and
 * so no previous or next, and play/pause going around Sonora; [DesktopAudioPlayer] turns
 * that off on Windows.
 *
 * Talks to WinRT directly over JNA: SystemMediaTransportControls for the app's window,
 * through ISystemMediaTransportControlsInterop, the way Win32 apps (Chromium, Spotify) do.
 * Any failure leaves the app as it was, without media controls.
 */
internal object WindowsMediaControls {
    private val isWindows = System.getProperty("os.name").orEmpty().lowercase().contains("win")

    /** Every WinRT call happens on this one thread, initialised for COM once. */
    private val thread = Executors.newSingleThreadExecutor { r -> Thread(r, "WindowsMediaControls").apply { isDaemon = true } }
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)

    @Volatile private var attached = false
    private var controls: Pointer? = null
    private var updater: Pointer? = null
    private var music: Pointer? = null
    private var uriFactory: Pointer? = null
    private var streamStatics: Pointer? = null
    private var handler: ButtonHandler? = null
    private var lastArtwork: String? = null
    @Volatile private var player: DesktopAudioPlayer? = null

    /** Shows Sonora in Windows' media controls for the window [hwnd]. Once; nothing elsewhere. */
    fun attach(hwnd: Long, player: DesktopAudioPlayer) {
        if (!isWindows || attached || hwnd == 0L || Native.POINTER_SIZE != 8) return
        attached = true
        this.player = player
        thread.execute {
            val ok = runCatching { setUp(hwnd) }
                .onFailure { System.err.println("[WindowsMediaControls] Not available: ${it.message}") }
                .isSuccess
            if (!ok) return@execute
            scope.launch {
                combine(player.currentSong, player.isPlaying) { song, playing -> song to playing }
                    .distinctUntilChanged()
                    .collect { (song, playing) -> thread.execute { runCatching { show(song, playing) } } }
            }
        }
    }

    private fun setUp(hwnd: Long) {
        combase.RoInitialize(RO_INIT_MULTITHREADED) // S_FALSE or "already initialised" are both fine.

        val interop = factory("Windows.Media.SystemMediaTransportControls", IID_SMTC_INTEROP)
        val out = PointerByReference()
        try {
            check(call(interop, 6, Pointer(hwnd), IID_SMTC, out), "GetForWindow")
        } finally {
            release(interop)
        }
        val smtc = out.value
        controls = smtc

        check(call(smtc, SMTC_PUT_IS_ENABLED, 1), "IsEnabled")
        check(call(smtc, SMTC_PUT_IS_PLAY_ENABLED, 1), "IsPlayEnabled")
        check(call(smtc, SMTC_PUT_IS_PAUSE_ENABLED, 1), "IsPauseEnabled")
        check(call(smtc, SMTC_PUT_IS_STOP_ENABLED, 1), "IsStopEnabled")
        check(call(smtc, SMTC_PUT_IS_PREVIOUS_ENABLED, 1), "IsPreviousEnabled")
        check(call(smtc, SMTC_PUT_IS_NEXT_ENABLED, 1), "IsNextEnabled")

        val up = PointerByReference()
        check(call(smtc, SMTC_GET_DISPLAY_UPDATER, up), "DisplayUpdater")
        updater = up.value
        check(call(up.value, UPDATER_PUT_TYPE, MEDIA_TYPE_MUSIC), "DisplayUpdater.Type")
        val props = PointerByReference()
        check(call(up.value, UPDATER_GET_MUSIC_PROPERTIES, props), "MusicProperties")
        music = props.value

        // The cover is a nicety: without these the rest still works.
        uriFactory = runCatching { factory("Windows.Foundation.Uri", IID_URI_FACTORY) }.getOrNull()
        streamStatics = runCatching { factory("Windows.Storage.Streams.RandomAccessStreamReference", IID_STREAM_REF_STATICS) }.getOrNull()

        val buttons = ButtonHandler(::onButton)
        handler = buttons
        val token = Memory(8)
        check(call(smtc, SMTC_ADD_BUTTON_PRESSED, buttons.pointer, token), "ButtonPressed")
    }

    private fun show(song: Song?, playing: Boolean) {
        val smtc = controls ?: return
        val up = updater ?: return
        val props = music ?: return
        if (song == null) {
            call(up, UPDATER_CLEAR_ALL)
            call(up, UPDATER_PUT_TYPE, MEDIA_TYPE_MUSIC)
            call(up, UPDATER_UPDATE)
            call(smtc, SMTC_PUT_PLAYBACK_STATUS, STATUS_STOPPED)
            lastArtwork = null
            return
        }
        hstring(song.title) { call(props, MUSIC_PUT_TITLE, it) }
        hstring(song.artist) { call(props, MUSIC_PUT_ARTIST, it) }
        val art = song.thumbnailUrl
        if (art != null && art != lastArtwork) {
            lastArtwork = art
            runCatching { setThumbnail(up, art) }
        }
        call(up, UPDATER_UPDATE)
        call(smtc, SMTC_PUT_PLAYBACK_STATUS, if (playing) STATUS_PLAYING else STATUS_PAUSED)
    }

    private fun setThumbnail(up: Pointer, url: String) {
        val uris = uriFactory ?: return
        val streams = streamStatics ?: return
        val uri = PointerByReference()
        hstring(url) { check(call(uris, 6, it, uri), "CreateUri") }
        try {
            val stream = PointerByReference()
            check(call(streams, 7, uri.value, stream), "CreateFromUri")
            try {
                check(call(up, UPDATER_PUT_THUMBNAIL, stream.value), "Thumbnail")
            } finally {
                release(stream.value)
            }
        } finally {
            release(uri.value)
        }
    }

    /** Arrives on a WinRT thread; the player's calls are safe from any thread, as MPRIS's are. */
    private fun onButton(button: Int) {
        val p = player ?: return
        when (button) {
            BUTTON_PLAY -> if (!p.isPlaying.value) p.togglePlayPause()
            BUTTON_PAUSE, BUTTON_STOP -> if (p.isPlaying.value) p.togglePlayPause()
            BUTTON_NEXT -> p.next()
            // Back to the start first; the song before only from there, as the app's own button.
            BUTTON_PREVIOUS -> if (p.positionMs.value > 3_000L) p.seekTo(0f) else p.previous()
        }
    }

    // region WinRT plumbing

    private interface Combase : Library {
        fun RoInitialize(type: Int): Int
        fun WindowsCreateString(source: WString?, length: Int, string: PointerByReference): Int
        fun WindowsDeleteString(string: Pointer?): Int
        fun RoGetActivationFactory(classId: Pointer?, iid: Pointer, factory: PointerByReference): Int
    }

    private val combase: Combase by lazy { Native.load("combase", Combase::class.java) }

    private fun factory(className: String, iid: Memory): Pointer {
        val out = PointerByReference()
        hstring(className) { check(combase.RoGetActivationFactory(it, iid, out), "RoGetActivationFactory($className)") }
        return out.value
    }

    private inline fun <T> hstring(text: String, block: (Pointer?) -> T): T {
        val ref = PointerByReference()
        check(combase.WindowsCreateString(WString(text), text.length, ref), "WindowsCreateString")
        try {
            return block(ref.value)
        } finally {
            combase.WindowsDeleteString(ref.value)
        }
    }

    /** Calls method [index] of a COM object's vtable, with the object as its first argument. */
    private fun call(obj: Pointer, index: Int, vararg args: Any?): Int {
        val vtable = obj.getPointer(0)
        val fn = Function.getFunction(vtable.getPointer(index.toLong() * Native.POINTER_SIZE))
        return fn.invokeInt(arrayOf(obj, *args))
    }

    private fun release(obj: Pointer?) {
        if (obj != null) call(obj, 2)
    }

    private fun check(hr: Int, what: String) {
        if (hr < 0) throw IllegalStateException("$what failed: 0x%08X".format(hr))
    }

    private fun guid(text: String): Memory {
        val h = text.replace("-", "")
        return Memory(16).apply {
            setInt(0, h.substring(0, 8).toLong(16).toInt())
            setShort(4, h.substring(8, 12).toInt(16).toShort())
            setShort(6, h.substring(12, 16).toInt(16).toShort())
            for (i in 0 until 8) setByte(8L + i, h.substring(16 + i * 2, 18 + i * 2).toInt(16).toByte())
        }
    }

    private fun sameGuid(a: Pointer, b: Memory): Boolean = (0L until 16L).all { a.getByte(it) == b.getByte(it) }

    /**
     * A COM object of our own: the TypedEventHandler WinRT calls with each button press.
     * It lives as long as the app, so its reference count is never acted on.
     */
    private class ButtonHandler(private val onButton: (Int) -> Unit) {
        interface QueryInterface : Callback { fun invoke(self: Pointer, riid: Pointer, out: Pointer): Int }
        interface RefCount : Callback { fun invoke(self: Pointer): Int }
        interface Invoke : Callback { fun invoke(self: Pointer, sender: Pointer?, args: Pointer?): Int }

        private val queryInterface = object : QueryInterface {
            override fun invoke(self: Pointer, riid: Pointer, out: Pointer): Int {
                val known = sameGuid(riid, IID_IUNKNOWN) || sameGuid(riid, IID_IAGILE_OBJECT) || sameGuid(riid, IID_BUTTON_HANDLER)
                out.setPointer(0, if (known) self else null)
                return if (known) S_OK else E_NOINTERFACE
            }
        }
        private val addRef = object : RefCount {
            override fun invoke(self: Pointer): Int = 1
        }
        private val release = object : RefCount {
            override fun invoke(self: Pointer): Int = 1
        }
        private val invoke = object : Invoke {
            override fun invoke(self: Pointer, sender: Pointer?, args: Pointer?): Int {
                if (args != null) {
                    val button = IntByReference()
                    if (runCatching { call(args, 6, button) }.getOrDefault(-1) >= 0) {
                        runCatching { onButton(button.value) }
                    }
                }
                return S_OK
            }
        }

        private val vtable = Memory(4L * Native.POINTER_SIZE).apply {
            setPointer(0L * Native.POINTER_SIZE, CallbackReference.getFunctionPointer(queryInterface))
            setPointer(1L * Native.POINTER_SIZE, CallbackReference.getFunctionPointer(addRef))
            setPointer(2L * Native.POINTER_SIZE, CallbackReference.getFunctionPointer(release))
            setPointer(3L * Native.POINTER_SIZE, CallbackReference.getFunctionPointer(invoke))
        }

        val pointer: Memory = Memory(Native.POINTER_SIZE.toLong()).apply { setPointer(0, vtable) }
    }

    private const val RO_INIT_MULTITHREADED = 1
    private const val S_OK = 0
    private val E_NOINTERFACE = 0x80004002L.toInt()

    // ISystemMediaTransportControls, after IInspectable's six.
    private const val SMTC_PUT_PLAYBACK_STATUS = 7
    private const val SMTC_GET_DISPLAY_UPDATER = 8
    private const val SMTC_PUT_IS_ENABLED = 11
    private const val SMTC_PUT_IS_PLAY_ENABLED = 13
    private const val SMTC_PUT_IS_STOP_ENABLED = 15
    private const val SMTC_PUT_IS_PAUSE_ENABLED = 17
    private const val SMTC_PUT_IS_PREVIOUS_ENABLED = 25
    private const val SMTC_PUT_IS_NEXT_ENABLED = 27
    private const val SMTC_ADD_BUTTON_PRESSED = 32

    // ISystemMediaTransportControlsDisplayUpdater.
    private const val UPDATER_PUT_TYPE = 7
    private const val UPDATER_PUT_THUMBNAIL = 11
    private const val UPDATER_GET_MUSIC_PROPERTIES = 12
    private const val UPDATER_CLEAR_ALL = 16
    private const val UPDATER_UPDATE = 17

    // IMusicDisplayProperties.
    private const val MUSIC_PUT_TITLE = 7
    private const val MUSIC_PUT_ARTIST = 11

    private const val MEDIA_TYPE_MUSIC = 1
    private const val STATUS_STOPPED = 2
    private const val STATUS_PLAYING = 3
    private const val STATUS_PAUSED = 4

    private const val BUTTON_PLAY = 0
    private const val BUTTON_PAUSE = 1
    private const val BUTTON_STOP = 2
    private const val BUTTON_NEXT = 6
    private const val BUTTON_PREVIOUS = 7

    private val IID_SMTC_INTEROP = guid("DDB0472D-C911-4A1F-86D9-DC3D71A95F5A")
    private val IID_SMTC = guid("99FA3FF4-1742-42A6-902E-087D41F965EC")
    private val IID_URI_FACTORY = guid("44A9796F-723E-4FDF-A218-033E75B0C084")
    private val IID_STREAM_REF_STATICS = guid("857309DC-3FBF-4E7D-986F-EF3B1A07A964")
    private val IID_IUNKNOWN = guid("00000000-0000-0000-C000-000000000046")
    private val IID_IAGILE_OBJECT = guid("94EA2B94-E9CC-49E0-C0FF-EE64CA8F5B90")
    /** TypedEventHandler<SystemMediaTransportControls, SystemMediaTransportControlsButtonPressedEventArgs>. */
    private val IID_BUTTON_HANDLER = guid("0557E996-7B23-5BAE-AA81-EA0D671143A4")

    // endregion
}
