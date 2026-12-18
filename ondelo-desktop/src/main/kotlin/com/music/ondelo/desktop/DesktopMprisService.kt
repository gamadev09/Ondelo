package com.music.ondelo.desktop

import com.music.ondelo.desktop.ui.artworkUrl
import com.music.ondelo.data.model.Song
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.launch
import org.freedesktop.dbus.DBusPath
import org.freedesktop.dbus.annotations.DBusInterfaceName
import org.freedesktop.dbus.connections.impl.DBusConnection
import org.freedesktop.dbus.connections.impl.DBusConnectionBuilder
import org.freedesktop.dbus.interfaces.DBusInterface
import org.freedesktop.dbus.interfaces.Properties
import org.freedesktop.dbus.types.Variant

@DBusInterfaceName("org.mpris.MediaPlayer2")
interface MprisRoot : DBusInterface {
    fun Raise()
    fun Quit()
}

@DBusInterfaceName("org.mpris.MediaPlayer2.Player")
interface MprisPlayer : DBusInterface {
    fun Next()
    fun Previous()
    fun Pause()
    fun PlayPause()
    fun Stop()
    fun Play()
    fun Seek(offsetUs: Long)
    fun SetPosition(trackId: DBusPath, positionUs: Long)
    fun OpenUri(uri: String)
}

/**
 * Native Linux MPRIS2 D-Bus service (`org.mpris.MediaPlayer2.sonora`).
 * Exposes Sonora's title, artist, album, FHD album art (`mpris:artUrl`), playback status,
 * and media controls to KDE Connect, Linux media keys, and desktop bar widgets.
 */
class DesktopMprisService(
    private val player: DesktopAudioPlayer,
) : MprisRoot, MprisPlayer, Properties {

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private var connection: DBusConnection? = null

    fun start() {
        if (!System.getProperty("os.name").lowercase().contains("linux")) return
        scope.launch {
            runCatching {
                val conn = DBusConnectionBuilder.forSessionBus().build()
                conn.requestBusName("org.mpris.MediaPlayer2.sonora")
                conn.exportObject("/org/mpris/MediaPlayer2", this@DesktopMprisService)
                connection = conn

                combine(
                    player.currentSong,
                    player.isPlaying,
                    player.durationMs,
                ) { song, playing, dur -> Triple(song, playing, dur) }
                    .collect { (song, playing, dur) ->
                        emitPlayerPropertiesChanged(song, playing, dur)
                    }
            }.onFailure { err ->
                System.err.println("[DesktopMprisService] Could not start MPRIS: ${err.message}")
            }
        }
    }

    fun release() {
        runCatching { connection?.close() }
        connection = null
    }

    override fun getObjectPath(): String = "/org/mpris/MediaPlayer2"
    override fun isRemote(): Boolean = false

    // MprisRoot
    override fun Raise() {}
    override fun Quit() {}

    // MprisPlayer
    override fun Next() = player.next()
    override fun Previous() = player.previous()
    override fun Pause() {
        if (player.isPlaying.value) player.togglePlayPause()
    }
    override fun PlayPause() = player.togglePlayPause()
    override fun Stop() {
        if (player.isPlaying.value) player.togglePlayPause()
    }
    override fun Play() {
        if (!player.isPlaying.value) player.togglePlayPause()
    }
    override fun Seek(offsetUs: Long) {
        val dur = player.durationMs.value
        if (dur <= 0L) return
        val nextMs = (player.positionMs.value + offsetUs / 1000L).coerceIn(0L, dur)
        player.seekTo(nextMs.toFloat() / dur.toFloat())
    }
    override fun SetPosition(trackId: DBusPath, positionUs: Long) {
        val dur = player.durationMs.value
        if (dur <= 0L) return
        player.seekTo((positionUs / 1000L).coerceIn(0L, dur).toFloat() / dur.toFloat())
    }
    override fun OpenUri(uri: String) {}

    // org.freedesktop.DBus.Properties
    @Suppress("UNCHECKED_CAST")
    override fun <A> Get(interfaceName: String, propertyName: String): A {
        val all = GetAll(interfaceName)
        return all[propertyName]?.value as A
    }

    override fun <A> Set(interfaceName: String, propertyName: String, value: A) {
        if (interfaceName == "org.mpris.MediaPlayer2.Player" && propertyName == "Volume" && value is Number) {
            player.setVolume((value.toDouble() * 100.0).toInt())
        }
    }

    override fun GetAll(interfaceName: String): MutableMap<String, Variant<*>> {
        return when (interfaceName) {
            "org.mpris.MediaPlayer2" -> mutableMapOf(
                "CanQuit" to Variant(false),
                "CanRaise" to Variant(false),
                "HasTrackList" to Variant(false),
                "Identity" to Variant("Ondelo"),
                "DesktopEntry" to Variant("sonora"),
                "SupportedUriSchemes" to Variant(emptyList<String>(), "as"),
                "SupportedMimeTypes" to Variant(emptyList<String>(), "as"),
            )
            "org.mpris.MediaPlayer2.Player" -> buildPlayerProperties(
                song = player.currentSong.value,
                playing = player.isPlaying.value,
                durationMs = player.durationMs.value,
            )
            else -> mutableMapOf()
        }
    }

    private fun buildPlayerProperties(
        song: Song?,
        playing: Boolean,
        durationMs: Long,
    ): MutableMap<String, Variant<*>> {
        val status = when {
            song == null -> "Stopped"
            playing -> "Playing"
            else -> "Paused"
        }
        return mutableMapOf(
            "PlaybackStatus" to Variant(status),
            "Rate" to Variant(1.0),
            "MinimumRate" to Variant(1.0),
            "MaximumRate" to Variant(1.0),
            "Volume" to Variant(player.volume.value / 100.0),
            "Position" to Variant(player.positionMs.value * 1000L),
            "CanGoNext" to Variant(true),
            "CanGoPrevious" to Variant(true),
            "CanPlay" to Variant(true),
            "CanPause" to Variant(true),
            "CanSeek" to Variant(durationMs > 0L),
            "CanControl" to Variant(true),
            "Metadata" to Variant(buildMetadata(song, durationMs), "a{sv}"),
        )
    }

    private fun buildMetadata(song: Song?, durationMs: Long): Map<String, Variant<*>> {
        if (song == null) return emptyMap()
        val safeId = song.videoId.replace(Regex("[^a-zA-Z0-9_]"), "_")
        val map = mutableMapOf<String, Variant<*>>(
            "mpris:trackid" to Variant(DBusPath("/com/music/sonora/track/$safeId")),
            "xesam:title" to Variant(song.title),
            "xesam:artist" to Variant(listOf(song.artist), "as"),
        )
        if (!song.albumName.isNullOrBlank()) {
            map["xesam:album"] = Variant(song.albumName.orEmpty())
        }
        if (durationMs > 0L) {
            map["mpris:length"] = Variant(durationMs * 1000L)
        }
        val artUrl = artworkUrl(song.thumbnailUrl, 1200)
        if (!artUrl.isNullOrBlank()) {
            map["mpris:artUrl"] = Variant(artUrl)
        }
        return map
    }

    private fun emitPlayerPropertiesChanged(song: Song?, playing: Boolean, durationMs: Long) {
        val conn = connection ?: return
        runCatching {
            val status = when {
                song == null -> "Stopped"
                playing -> "Playing"
                else -> "Paused"
            }
            val changed = mapOf<String, Variant<*>>(
                "PlaybackStatus" to Variant(status),
                "Metadata" to Variant(buildMetadata(song, durationMs), "a{sv}"),
                "CanSeek" to Variant(durationMs > 0L),
            )
            conn.sendMessage(
                Properties.PropertiesChanged(
                    "/org/mpris/MediaPlayer2",
                    "org.mpris.MediaPlayer2.Player",
                    changed,
                    emptyList(),
                ),
            )
        }
    }
}
