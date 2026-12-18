package com.music.ondelo.tv

import android.content.Context
import android.os.Build
import com.music.ondelo.data.lyrics.LyricLine
import com.music.ondelo.data.lyrics.LyricWord
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import org.json.JSONObject

data class CastTrack(
    val videoId: String,
    val title: String,
    val artist: String,
    val album: String? = null,
    val durationMs: Long = 0L,
    val artworkUrl: String? = null,
)

data class SyncPoint(
    val videoId: String?,
    val positionMs: Long,
    val durationMs: Long?,
    val playing: Boolean,
    val streamSec: Double,
)

enum class LookSetting(val label: String) {
    AUTO("Automatic"),
    FULL("Full"),
    LIGHT("Light"),
}

data class ReceiverUiState(
    val song: CastTrack? = null,
    val isPlaying: Boolean = false,
    val isLoading: Boolean = false,
    val positionMs: Long = 0L,
    val positionUpdatedAtMs: Long = System.currentTimeMillis(),
    val durationMs: Long = 0L,
    val devices: List<String> = emptyList(),
    val tvName: String = "Ondelo TV",
    val lyricsFontScale: Float = 1.0f,
    val look: LookSetting = LookSetting.AUTO,
    val dynamicBlur: Boolean = false,
    val subLyricsVideoId: String? = null,
    val subLyrics: List<LyricLine> = emptyList(),
    val updateVersion: String? = null,
) {
    val fullGraphics: Boolean
        get() = when (look) {
            LookSetting.FULL -> true
            LookSetting.LIGHT -> false
            LookSetting.AUTO -> Build.VERSION.SDK_INT >= Build.VERSION_CODES.S
        }

    fun playheadNowMs(): Long =
        if (isPlaying) positionMs + (System.currentTimeMillis() - positionUpdatedAtMs).coerceAtLeast(0L)
        else positionMs
}

private data class PendingTrack(val streamSec: Double, val track: CastTrack)

/**
 * Owns the Android TV receiver session: LAN cast bridge, native PCM AudioTrack stream,
 * sync clock for word-synced lyrics, and lightweight TV settings.
 */
class ReceiverController(context: Context) {
    private val prefs = context.applicationContext.getSharedPreferences("ondelo_tv_receiver", Context.MODE_PRIVATE)
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    private val _state = MutableStateFlow(
        ReceiverUiState(
            tvName = prefs.getString(KEY_TV_NAME, DEFAULT_TV_NAME).orEmpty().ifBlank { DEFAULT_TV_NAME },
            lyricsFontScale = prefs.getFloat(KEY_FONT_SCALE, 1.0f).coerceIn(0.9f, 2.0f),
            look = runCatching { LookSetting.valueOf(prefs.getString(KEY_LOOK, "AUTO") ?: "AUTO") }
                .getOrDefault(LookSetting.AUTO),
            dynamicBlur = prefs.getBoolean(KEY_DYNAMIC_BLUR, false),
        ),
    )
    val state: StateFlow<ReceiverUiState> = _state.asStateFlow()

    @Volatile var activeHost: String? = null
        private set

    @Volatile private var streamUrl: String? = null
    @Volatile private var volume: Float = 1.0f
    @Volatile private var audio: PcmAudioReceiver? = null
    @Volatile private var sync: SyncPoint? = null
    @Volatile private var nextSync: SyncPoint? = null
    private val pending = ArrayDeque<PendingTrack>()
    private var tickJob: Job? = null
    private var reconnectJob: Job? = null

    val bridge = LanCastBridge(
        scope = scope,
        tvNameProvider = { _state.value.tvName },
        isReceiving = { streamUrl != null },
        activeHostProvider = { activeHost },
        onDevicesChanged = { names -> _state.update { it.copy(devices = names) } },
        onCommand = { host, cmd -> scope.launch { handleCommand(host, cmd) } },
    )

    fun start() {
        bridge.start()
        checkForUpdate()
    }

    private fun checkForUpdate() {
        scope.launch(Dispatchers.IO) {
            runCatching {
                val conn = java.net.URL("https://api.github.com/repos/gamadev09/Ondelo/releases/latest")
                    .openConnection() as java.net.HttpURLConnection
                conn.connectTimeout = 5000
                conn.readTimeout = 5000
                conn.setRequestProperty("Accept", "application/vnd.github+json")
                conn.setRequestProperty("User-Agent", "Ondelo-TV/$CURRENT_TV_VERSION")
                if (conn.responseCode != 200) return@runCatching
                val body = conn.inputStream.bufferedReader().use { it.readText() }
                val tag = JSONObject(body).optString("tag_name").removePrefix("v").removePrefix("V")
                if (isNewerVersion(tag, CURRENT_TV_VERSION)) {
                    _state.update { it.copy(updateVersion = tag) }
                }
            }
        }
    }

    private fun isNewerVersion(latest: String, current: String): Boolean {
        val l = latest.substringBefore('-').split('.').map { it.toIntOrNull() ?: 0 }
        val c = current.substringBefore('-').split('.').map { it.toIntOrNull() ?: 0 }
        for (i in 0 until maxOf(l.size, c.size)) {
            val a = l.getOrElse(i) { 0 }
            val b = c.getOrElse(i) { 0 }
            if (a != b) return a > b
        }
        return false
    }

    fun shutdown() {
        stopSession()
        bridge.stop()
    }

    fun updateTvName(name: String) {
        val clean = name.trim().ifBlank { DEFAULT_TV_NAME }
        prefs.edit().putString(KEY_TV_NAME, clean).apply()
        _state.update { it.copy(tvName = clean) }
    }

    fun cycleFontScale() {
        val scales = listOf(0.9f, 1.0f, 1.25f, 1.5f, 2.0f)
        val cur = _state.value.lyricsFontScale
        val idx = scales.indexOfFirst { kotlin.math.abs(it - cur) < 0.05f }
        val next = scales[(idx + 1) % scales.size]
        prefs.edit().putFloat(KEY_FONT_SCALE, next).apply()
        _state.update { it.copy(lyricsFontScale = next) }
    }

    fun cycleLook() {
        val values = LookSetting.entries
        val next = values[(_state.value.look.ordinal + 1) % values.size]
        prefs.edit().putString(KEY_LOOK, next.name).apply()
        _state.update { it.copy(look = next) }
    }

    fun toggleDynamicBlur() {
        val next = !_state.value.dynamicBlur
        prefs.edit().putBoolean(KEY_DYNAMIC_BLUR, next).apply()
        _state.update { it.copy(dynamicBlur = next) }
    }

    fun sendRemote(action: String) {
        val host = activeHost ?: return
        bridge.sendRemoteCommand(host, action)
    }

    private fun handleCommand(host: String, cmd: JSONObject) {
        val action = cmd.optString("action")
        if (action == "receiver_start") {
            val url = cmd.optString("streamUrl")
            if (url.isNotBlank()) {
                val track = parseTrack(cmd)
                val vol = if (cmd.has("volume")) cmd.optDouble("volume", 1.0).toFloat() else null
                startSession(host, url, track, vol)
            }
            return
        }
        if (host != activeHost) return
        when (action) {
            "track" -> {
                val track = parseTrack(cmd) ?: return
                pending.addLast(PendingTrack(cmd.optDouble("streamSec", 0.0), track))
            }
            "sync" -> {
                val sp = SyncPoint(
                    videoId = cmd.optString("videoId").takeIf { it.isNotBlank() },
                    positionMs = cmd.optLong("positionMs", 0L),
                    durationMs = cmd.optLong("durationMs", 0L).takeIf { it > 0L },
                    playing = cmd.optBoolean("playing", false),
                    streamSec = cmd.optDouble("streamSec", 0.0),
                )
                val shown = _state.value.song
                if (shown != null && sp.videoId != null && sp.videoId != shown.videoId) {
                    if (pending.any { it.track.videoId == sp.videoId }) nextSync = sp
                    return
                }
                sync = sp
                _state.update { cur ->
                    cur.copy(
                        isPlaying = sp.playing,
                        durationMs = sp.durationMs ?: cur.durationMs,
                        positionMs = positionNow(),
                        positionUpdatedAtMs = System.currentTimeMillis(),
                    )
                }
            }
            "volume" -> {
                val level = cmd.optDouble("level", -1.0)
                if (level >= 0.0) {
                    volume = level.toFloat().coerceIn(0f, 1f)
                    audio?.setVolume(volume)
                }
            }
            "lyrics_sub" -> {
                val vid = cmd.optString("videoId").takeIf { it.isNotBlank() }
                val arr = cmd.optJSONArray("lines")
                val parsed = buildList {
                    if (arr != null) {
                        for (i in 0 until arr.length()) {
                            val obj = arr.optJSONObject(i) ?: continue
                            val wArr = obj.optJSONArray("words")
                            val words = buildList {
                                if (wArr != null) {
                                    for (j in 0 until wArr.length()) {
                                        val w = wArr.optJSONObject(j) ?: continue
                                        add(
                                            LyricWord(
                                                startMs = w.optLong("startMs", 0L),
                                                endMs = w.optLong("endMs", 0L),
                                                text = w.optString("text"),
                                            ),
                                        )
                                    }
                                }
                            }
                            add(
                                LyricLine(
                                    timeMs = obj.optLong("timeMs", 0L),
                                    text = obj.optString("text"),
                                    words = words,
                                ),
                            )
                        }
                    }
                }
                _state.update {
                    it.copy(
                        subLyricsVideoId = if (parsed.isNotEmpty()) vid else null,
                        subLyrics = parsed,
                    )
                }
            }
            "receiver_stop" -> stopSession()
        }
    }

    private fun startSession(host: String, url: String, track: CastTrack?, initialVolume: Float?) {
        stopAudio()
        activeHost = host
        streamUrl = url
        if (initialVolume != null) volume = initialVolume.coerceIn(0f, 1f)
        pending.clear()
        sync = null
        nextSync = null
        _state.update {
            it.copy(
                song = track,
                isLoading = true,
                isPlaying = false,
                positionMs = 0L,
                positionUpdatedAtMs = System.currentTimeMillis(),
                durationMs = track?.durationMs ?: 0L,
                subLyricsVideoId = null,
                subLyrics = emptyList(),
            )
        }
        connectAudio()
        startTick()
    }

    private fun stopSession() {
        activeHost = null
        streamUrl = null
        stopAudio()
        tickJob?.cancel()
        tickJob = null
        pending.clear()
        sync = null
        nextSync = null
        _state.update { it.copy(song = null, isPlaying = false, isLoading = false, positionMs = 0L, subLyricsVideoId = null, subLyrics = emptyList()) }
    }

    private fun connectAudio() {
        val url = streamUrl ?: return
        val receiver = PcmAudioReceiver(
            scope = scope,
            url = url,
            initialVolume = volume,
            onPlaying = {
                scope.launch {
                    if (audio != null) _state.update { it.copy(isLoading = false) }
                }
            },
            onEnded = {
                scope.launch {
                    if (streamUrl == null) return@launch
                    stopAudio()
                    pending.clear()
                    sync = null
                    nextSync = null
                    reconnectJob = scope.launch {
                        delay(1_500L)
                        connectAudio()
                    }
                }
            },
        )
        audio = receiver
        receiver.start()
    }

    private fun stopAudio() {
        reconnectJob?.cancel()
        reconnectJob = null
        audio?.close()
        audio = null
    }

    private fun positionNow(): Long {
        val sp = sync ?: return _state.value.positionMs
        val heard = audio?.currentTimeSec ?: return _state.value.positionMs
        return (sp.positionMs + ((heard - sp.streamSec) * 1000.0)).toLong().coerceAtLeast(0L)
    }

    private fun startTick() {
        tickJob?.cancel()
        tickJob = scope.launch {
            while (isActive) {
                delay(250L)
                val heard = audio?.currentTimeSec ?: continue
                var next: PendingTrack? = null
                while (pending.isNotEmpty() && pending.first().streamSec <= heard + 0.05) {
                    next = pending.removeFirst()
                }
                if (next != null) {
                    val sp = nextSync?.takeIf { it.videoId == next.track.videoId }
                    sync = sp
                    nextSync = null
                    _state.update {
                        it.copy(
                            song = next.track,
                            durationMs = next.track.durationMs,
                            positionMs = if (sp != null) positionNow() else 0L,
                            positionUpdatedAtMs = System.currentTimeMillis(),
                        )
                    }
                } else if (sync != null && _state.value.isPlaying) {
                    _state.update {
                        it.copy(
                            positionMs = positionNow(),
                            positionUpdatedAtMs = System.currentTimeMillis(),
                        )
                    }
                }
            }
        }
    }

    private fun parseTrack(cmd: JSONObject): CastTrack? {
        val videoId = cmd.optString("videoId")
        val title = cmd.optString("title")
        if (videoId.isBlank() && title.isBlank()) return null
        return CastTrack(
            videoId = videoId.ifBlank { title },
            title = title.ifBlank { "Unknown" },
            artist = cmd.optString("artist"),
            album = cmd.optString("album").takeIf { it.isNotBlank() },
            durationMs = cmd.optLong("durationMs", 0L).coerceAtLeast(0L),
            artworkUrl = cmd.optString("artworkUrl").takeIf { it.isNotBlank() },
        )
    }

    companion object {
        const val DEFAULT_TV_NAME = "Ondelo TV"
        private const val KEY_TV_NAME = "tv_name"
        private const val KEY_FONT_SCALE = "lyrics_font_scale"
        private const val KEY_LOOK = "look"
        private const val KEY_DYNAMIC_BLUR = "dynamic_blur"
        private const val CURRENT_TV_VERSION = "1.0.0"
    }
}
