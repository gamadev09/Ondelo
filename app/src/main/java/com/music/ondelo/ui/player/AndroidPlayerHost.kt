package com.music.ondelo.ui.player

import android.content.Context
import android.database.ContentObserver
import android.media.AudioManager
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.widget.Toast
import androidx.compose.runtime.Composable
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.music.ondelo.data.canvas.CanvasArtwork
import com.music.ondelo.data.canvas.CanvasRepository
import com.music.ondelo.data.listentogether.ListenTogether
import com.music.ondelo.data.lyrics.LyricLine
import com.music.ondelo.data.lyrics.LyricsTranslation
import com.music.ondelo.data.model.Song
import com.music.ondelo.data.settings.AppSettings
import com.music.ondelo.data.settings.LastPlayerScreen
import com.music.ondelo.playback.MusicOnlyPlayback
import com.music.ondelo.playback.AudioOutputStatus
import com.music.ondelo.playback.AudioRouting
import com.music.ondelo.playback.AutoMixVisualFeed
import com.music.ondelo.playback.airplay.AirPlayController
import com.music.ondelo.playback.cast.CastController
import com.music.ondelo.playback.dlna.DlnaController
import com.music.ondelo.ui.components.backdrop.backdrops.SnapshotBackdrop
import com.music.ondelo.ui.components.backdrop.backdrops.rememberSnapshotBackdrop
import com.music.ondelo.ui.components.backdrop.backdrops.snapshotBackdropSource
import com.music.ondelo.ui.components.isGlassSupported
import com.music.ondelo.ui.components.menuBackdropFrost
import com.music.ondelo.ui.components.iosMenuPanel
import dev.chrisbanes.haze.HazeState
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn
import java.util.Locale
import kotlin.math.roundToInt

/**
 * The phone's answers to [PlayerHost]: AppSettings, the Media3 Canvas decoder,
 * AudioRouting and the music stream's volume, the party, and the lyric
 * translation endpoint — each exactly what the player read directly before it
 * moved into the shared module.
 */
class AndroidPlayerHost(context: Context) : PlayerHost {
    private val app = context.applicationContext
    override val vocalSeparation: VocalSeparationController by lazy {
        com.music.ondelo.playback.separation.VocalSeparationCoordinator.also {
            it.install(app)
        }
    }
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val main = Handler(Looper.getMainLooper())

    override val autoMixVisualState get() = AutoMixVisualFeed.state

    override fun onAutoMixScrubIntent() = AutoMixVisualFeed.cancel()

    override fun onLyricsSubLinesChanged(videoId: String, subLines: List<com.music.ondelo.data.lyrics.LyricLine>?) {
        com.music.ondelo.playback.dlna.DlnaController.onLyricsSubLinesChanged(videoId, subLines)
    }

    @Composable
    override fun autoMixIncomingReveal(
        eased: () -> Float,
        reducedMotion: () -> Boolean,
        generation: Long,
        blur: Boolean,
    ): Modifier = androidAutoMixIncomingReveal(eased, reducedMotion, generation, blur)

    override val supportsAutoMixCanvas: Boolean get() = true


    override val settings: PlayerSettingsSource = object : PlayerSettingsSource {
        override val animatedCanvas get() = AppSettings.animatedCanvas
        override val audioQualityCellular get() = AppSettings.audioQualityCellular
        override val audioQualityWifi get() = AppSettings.audioQualityWifi
        override val canvasOverCellular get() = AppSettings.canvasOverCellular
        override val showTotalDuration get() = AppSettings.showTotalDuration
        override val hideSongStatus get() = AppSettings.hideSongStatus
        override val hideLyricsPreview get() = AppSettings.hideLyricsPreview
        override val showQueueHistory get() = AppSettings.showQueueHistory
        override val hideStatusBar get() = AppSettings.hideStatusBarInPlayer
        override val lastPlayerScreen get() = AppSettings.lastPlayerScreen
        override val playerTheme get() = AppSettings.playerTheme
        override val lyricsBlur get() = AppSettings.lyricsBlur
        override val lyricsOffsetMs get() = AppSettings.lyricsOffsetMs
        override val lyricsFontScale get() = AppSettings.lyricsFontScale
        override val lyricsSourceOrder get() = AppSettings.lyricsSourceOrder
        override val prioritizeSyllableSync get() = AppSettings.prioritizeSyllableSync
        override val meteredConnection get() = AppSettings.meteredConnection
        override val streamCeilingOverride get() = AppSettings.streamCeilingOverride
        override val preferUsbDac = MutableStateFlow(false)
        override val disableSpotifyCanvas get() = AppSettings.disableSpotifyCanvas
        override val prioritizeSpotifyCanvas get() = AppSettings.effectivePrioritizeSpotifyCanvas
        override val reduceAnimation get() = AppSettings.reduceAnimation
        override val reduceDynamicBlur get() = AppSettings.reduceDynamicBlur
        override val disableBlendEffects get() = AppSettings.disableBlendEffects
        override val showNerdStats get() = AppSettings.showNerdStats
        override val showBestPart = MutableStateFlow(false)
        override val showListenTogetherButton = MutableStateFlow(false)
        override val smartAnalysis get() = AppSettings.smartAnalysis
        override val automixDetail get() = AppSettings.automixDetail
        override val smartFadeEnabled get() = AppSettings.smartFadeEnabled
        override val autoMixArtwork get() = AppSettings.autoMixArtwork
        override val smartMixInProgress get() = AppSettings.smartMixInProgress
        override val smartMixBlend get() = AppSettings.smartMixBlend
        override val smartMixView get() = AppSettings.smartMixView
        override val smartMixProgress get() = AppSettings.smartMixProgress
        override val smartMixPreview get() = AppSettings.smartMixPreview
        override val smartTransitionWindow get() = AppSettings.smartTransitionWindow
        override val spotifyCanvasAutoHide get() = AppSettings.effectiveSpotifyCanvasAutoHide
        override val syncedLyrics get() = AppSettings.syncedLyrics
        override val translationLanguage get() = AppSettings.translationLanguage
        override val versionAlignmentInProgress get() = AppSettings.versionAlignmentInProgress

        override fun setLastPlayerScreen(value: LastPlayerScreen) = AppSettings.setLastPlayerScreen(value)
        override fun setLyricsOffsetMs(value: Int) = AppSettings.setLyricsOffsetMs(value)
        override fun setLyricsFontScale(value: Float) = AppSettings.setLyricsFontScale(value)
        override fun setPrioritizeSyllableSync(value: Boolean) = AppSettings.setPrioritizeSyllableSync(value)
        override fun setTranslationLanguage(value: String) = AppSettings.setTranslationLanguage(value)
        override fun setMixViewOpen(open: Boolean) {
            AppSettings.mixViewOpen.value = open
        }
    }

    override fun cachedCanvas(song: Song): CanvasArtwork? = CanvasRepository.cached(song)

    override suspend fun canvasFor(song: Song): CanvasArtwork? = CanvasRepository.canvasFor(song)

    @Composable
    override fun CanvasVideo(spec: CanvasVideoSpec, modifier: Modifier) = AndroidCanvasVideo(spec, modifier)

    override val musicVideoSupported: Boolean get() = true

    @Composable
    override fun MusicVideo(videoId: String, fit: Boolean, onRenderedChanged: (Boolean) -> Unit, modifier: Modifier) =
        AndroidMusicVideo(videoId, fit, onRenderedChanged, modifier)

    override fun showsMusicVideoPicture(videoId: String): Boolean = MusicOnlyPlayback.showsPicture(videoId)

    override val musicVideoAspect: StateFlow<Float> get() = MusicVideoEngine.aspect

    override val musicVideoQuality: StateFlow<MusicVideoQualityUi> get() = MusicVideoEngine.quality

    override fun setMusicVideoQuality(height: Int?) = MusicVideoEngine.setQuality(height)

    @Composable
    override fun rememberRemoteArtworkUrl(song: Song?): String? =
        com.music.ondelo.ui.components.rememberRemoteArtworkUrl(song)

    // Lazy, all three: the player is not the first thing the process does, and
    // none of these objects should be woken for a launch that never opens it.
    override val volume: SystemVolume by lazy { CastAwareVolume(MusicStreamVolume(app), scope) }

    @Composable
    override fun rememberAudioOutputs(): List<AudioOutputDevice> {
        val outputs = rememberAndroidAudioOutputs()
        val cast by CastController.state.collectAsStateWithLifecycle()
        val airplay by AirPlayController.state.collectAsStateWithLifecycle()
        val dlna by DlnaController.state.collectAsStateWithLifecycle()
        // While a receiver is the speaker no output of this phone is the one
        // playing, so none of them is lit; the Cast / AirPlay / DLNA row is.
        return if (cast.casting || airplay.connected || dlna.connected) {
            outputs.map { it.copy(isActive = false) }
        } else {
            outputs
        }
    }

    @Composable
    override fun rememberOutputPicker(onOpen: () -> Unit): () -> Unit = rememberAndroidOutputPicker(onOpen)

    override fun selectAudioOutput(id: Int?) {
        // Picking an output of this phone is picking this phone: the receiver
        // is let go of, and the music carries on here if it was playing.
        if (CastController.state.value.casting) CastController.disconnect(resumeHere = true)
        if (AirPlayController.state.value.connected || AirPlayController.state.value.connecting) {
            AirPlayController.disconnect(resumeHere = true)
        }
        if (DlnaController.state.value.connected || DlnaController.state.value.connecting) {
            DlnaController.disconnect(resumeHere = true)
        }
        AudioRouting.select(id)
    }

    override val outputFormat: StateFlow<OutputFormatUi> by lazy {
        AudioOutputStatus.current.map { status ->
            status.toOutputFormat()
        }.stateIn(
            scope,
            SharingStarted.Eagerly,
            AudioOutputStatus.current.value.toOutputFormat(),
        )
    }

    override val party: StateFlow<PartyUi> by lazy {
        ListenTogether.state
            .map { it.toPartyUi() }
            .stateIn(scope, SharingStarted.Eagerly, ListenTogether.state.value.toPartyUi())
    }

    override suspend fun translateLyrics(
        trackId: String,
        lines: List<LyricLine>,
        targetLanguageTag: String,
    ): LyricsTranslationResult =
        when (val result = LyricsTranslation.translate(trackId, lines, targetLanguageTag)) {
            is LyricsTranslation.Result.Translated -> LyricsTranslationResult.Translated(result.lines)
            is LyricsTranslation.Result.SameLanguage -> LyricsTranslationResult.SameLanguage(result.language)
            LyricsTranslation.Result.Unavailable -> LyricsTranslationResult.Unavailable
        }

    override suspend fun romanizeLyrics(
        trackId: String,
        lines: List<LyricLine>,
        targetLanguageTag: String,
    ): LyricsRomanizationResult =
        when (val result = LyricsTranslation.romanize(trackId, lines, targetLanguageTag)) {
            is LyricsTranslation.RomanizationResult.Romanized -> LyricsRomanizationResult.Romanized(result.lines)
            LyricsTranslation.RomanizationResult.AlreadyRomanized -> LyricsRomanizationResult.AlreadyRomanized
            LyricsTranslation.RomanizationResult.Unavailable -> LyricsRomanizationResult.Unavailable
        }

    override fun showMessage(message: String) {
        main.post { Toast.makeText(app, message, Toast.LENGTH_SHORT).show() }
    }

    override val castState: StateFlow<CastUi> by lazy {
        CastController.ensureStarted(app)
        CastController.state
            .map { cast ->
                CastUi(
                    supported = cast.supported,
                    connectedName = cast.connectedName,
                    connecting = cast.connecting,
                )
            }
            .stateIn(scope, SharingStarted.Eagerly, CastUi(supported = CastController.state.value.supported))
    }

    @Composable
    override fun AirPlayPairingDrawerContent() {
        val prompt by AirPlayController.pairingPrompt.collectAsStateWithLifecycle()
        val activePrompt = prompt ?: return
        com.music.ondelo.ui.components.AirPlayPairingCard(
            prompt = activePrompt,
            onSubmit = { AirPlayController.submitPairingSecret(it) },
            onCancel = { AirPlayController.cancelPairingPrompt() },
        )
    }

    override val airPlayState: StateFlow<CastUi> by lazy {
        AirPlayController.ensureStarted(app)
        AirPlayController.state
            .map { airplay ->
                CastUi(
                    supported = true,
                    connectedName = airplay.connectedName,
                    connecting = airplay.connecting,
                )
            }
            .stateIn(scope, SharingStarted.Eagerly, CastUi(supported = true))
    }

    override val dlnaState: StateFlow<CastUi> by lazy {
        DlnaController.ensureStarted(app)
        DlnaController.state
            .map { dlna ->
                val isOndeloTv = dlna.connectedUdn?.startsWith("sonora-tv:") == true
                CastUi(
                    supported = true,
                    connectedName = if (isOndeloTv) null else dlna.connectedName,
                    connecting = dlna.connecting && dlna.connectingUdn?.startsWith("sonora-tv:") != true,
                )
            }
            .stateIn(scope, SharingStarted.Eagerly, CastUi(supported = true))
    }

    override val tvRemoteConnectedName: StateFlow<String?> by lazy {
        DlnaController.ensureStarted(app)
        DlnaController.state
            .map { dlna -> if (dlna.connectedUdn?.startsWith("sonora-tv:") == true) dlna.connectedName else null }
            .stateIn(scope, SharingStarted.Eagerly, null)
    }

    @Composable
    override fun TvRemoteDrawerContent() {}

    override val discoveredOutputs: StateFlow<List<DiscoveredOutputUi>> by lazy {
        CastController.ensureStarted(app)
        AirPlayController.ensureStarted(app)
        DlnaController.ensureStarted(app)
        com.music.ondelo.auth.PhoneTizenBridgeServer.start(app)
        combine(
            CastController.state,
            AirPlayController.state,
            DlnaController.state,
            com.music.ondelo.auth.PhoneTizenBridgeServer.tvs,
        ) { cast, airplay, dlna, tvs ->
            buildList {
                tvs.filter { it.online }.forEach { tv ->
                    val udn = "sonora-tv:${tv.host}"
                    add(
                        DiscoveredOutputUi(
                            OutputProtocol.TV_REMOTE,
                            udn,
                            tv.name,
                            connected = dlna.connectedUdn == udn,
                            connecting = dlna.connectingUdn == udn,
                        ),
                    )
                }
                cast.devices.forEach { add(DiscoveredOutputUi(OutputProtocol.CAST, it.id, it.name, it.connected, it.connecting)) }
                airplay.devices.forEach { add(DiscoveredOutputUi(OutputProtocol.AIRPLAY, it.id, it.name,
                    airplay.connectedHost == it.host, airplay.connectingHost == it.host, it.requiresPassword)) }
                dlna.devices.forEach { add(DiscoveredOutputUi(OutputProtocol.DLNA, it.udn, it.name,
                    dlna.connectedUdn == it.udn, dlna.connectingUdn == it.udn)) }
            }.distinctBy { it.protocol to it.id }
        }.stateIn(scope, SharingStarted.Eagerly, emptyList())
    }

    override fun beginOutputDiscovery(): () -> Unit {
        CastController.ensureStarted(app)
        AirPlayController.ensureStarted(app)
        DlnaController.ensureStarted(app)
        com.music.ondelo.auth.PhoneTizenBridgeServer.start(app)
        val stopCast = CastController.discover(active = true)
        val stopAirPlay = AirPlayController.discover(app)
        val stopDlna = DlnaController.discover(app)
        return { stopCast(); stopAirPlay(); stopDlna() }
    }

    override fun connectNetworkOutput(protocol: OutputProtocol, id: String) {
        when (protocol) {
            OutputProtocol.TV_REMOTE -> {
                val tv = com.music.ondelo.auth.PhoneTizenBridgeServer.tvs.value.firstOrNull { "sonora-tv:${it.host}" == id }
                if (tv != null) {
                    if (CastController.state.value.casting) CastController.disconnect(resumeHere = false)
                    if (AirPlayController.state.value.connected) AirPlayController.disconnect(resumeHere = false)
                    DlnaController.connect(
                        com.music.ondelo.playback.dlna.DlnaDevice(
                            udn = id,
                            name = tv.name,
                            host = tv.host,
                            avControlUrl = "",
                            rcControlUrl = null,
                            location = "",
                            sonoraTv = true,
                        ),
                    )
                }
            }
            OutputProtocol.CAST -> {
                if (AirPlayController.state.value.connected) AirPlayController.disconnect(resumeHere = false)
                if (DlnaController.state.value.connected) DlnaController.disconnect(resumeHere = false)
                CastController.connect(id)
            }
            OutputProtocol.AIRPLAY -> AirPlayController.state.value.devices.firstOrNull { it.id == id }?.let { device ->
                if (CastController.state.value.casting) CastController.disconnect(resumeHere = false)
                if (DlnaController.state.value.connected) DlnaController.disconnect(resumeHere = false)
                AirPlayController.connect(device)
            }
            OutputProtocol.DLNA -> DlnaController.state.value.devices.firstOrNull { it.udn == id }?.let { device ->
                if (CastController.state.value.casting) CastController.disconnect(resumeHere = false)
                if (AirPlayController.state.value.connected) AirPlayController.disconnect(resumeHere = false)
                DlnaController.connect(device)
            }
        }
    }

    override fun returnToPhone() {
        when {
            CastController.state.value.casting -> CastController.disconnect(resumeHere = true)
            AirPlayController.state.value.connected -> AirPlayController.disconnect(resumeHere = true)
            DlnaController.state.value.connected -> DlnaController.disconnect(resumeHere = true)
        }
    }

    override val supportsEmbeddedParty: Boolean get() = false

    @Composable
    override fun ListenTogetherDrawerContent(
        signedIn: Boolean,
        onSignIn: () -> Unit,
        onEditServer: () -> Unit,
    ) {}

    @Composable
    override fun CastDialog(hazeState: HazeState, onDismiss: () -> Unit) =
        com.music.ondelo.ui.components.CastDialog(hazeState = hazeState, onDismiss = onDismiss)

    @Composable
    override fun AirPlayDialog(hazeState: HazeState, onDismiss: () -> Unit) =
        com.music.ondelo.ui.components.AirPlayDialog(hazeState = hazeState, onDismiss = onDismiss)

    @Composable
    override fun DlnaDialog(hazeState: HazeState, onDismiss: () -> Unit) =
        com.music.ondelo.ui.components.DlnaDialog(hazeState = hazeState, onDismiss = onDismiss)

    @Composable
    override fun AudioPipelineDialog(hazeState: HazeState, isPlaying: Boolean, onDismiss: () -> Unit) =
        com.music.ondelo.ui.components.AudioPipelineDialog(
            hazeState = hazeState,
            onDismiss = onDismiss,
            isPlaying = isPlaying,
        )

    // The ⋯ menu's own material: a still of the player, blurred under each
    // panel exactly as [menuBackdropFrost] blurs it under the menu. Below
    // Android 12 there is no RenderEffect to blur it with.
    @Composable
    override fun rememberPlayerFrost(): PlayerFrost? {
        if (!isGlassSupported()) return null
        val backdrop = rememberSnapshotBackdrop()
        return remember(backdrop) { BackdropPlayerFrost(backdrop) }
    }

    @Composable
    override fun Modifier.songOverflowPanel(hazeState: HazeState?, frost: PlayerFrost?): Modifier = iosMenuPanel(
        translucent = true,
        backdrop = (frost as? BackdropPlayerFrost)?.backdrop,
        hazeState = hazeState,
    )

}

/** The output's format line. */
private fun AudioOutputStatus.Snapshot.toOutputFormat(): OutputFormatUi {
    val encoding = AudioOutputStatus.encodingLabel(this)
    val rate = actualSampleRateHz?.takeIf { it > 0 }
    val format = if (rate == null) {
        encoding
    } else {
        "$encoding · ${"%.1f".format(Locale.ROOT, rate / 1000f).removeSuffix(".0")} kHz"
    }
    return OutputFormatUi(summary = format)
}

private fun ListenTogether.State.toPartyUi() = PartyUi(
    inParty = inParty,
    controlsLocked = controlsLocked,
    members = members,
    you = you,
    code = code,
)

/**
 * The volume bar's level: the receiver's while the music is on one, the music
 * stream's otherwise. The two are different numbers on different devices, and
 * the bar must never show one while moving the other.
 */
private class CastAwareVolume(
    private val system: SystemVolume,
    scope: CoroutineScope,
) : SystemVolume {
    override val level: StateFlow<Float> = combine(
        combine(
            system.level,
            CastController.volume,
            CastController.state.map { it.casting },
        ) { phone, castVol, casting -> Triple(phone, castVol, casting) },
        combine(
            AirPlayController.volume,
            AirPlayController.state.map { it.connected },
        ) { airVol, airConnected -> airVol to airConnected },
        combine(
            DlnaController.volume,
            DlnaController.state.map { it.connected },
        ) { dlnaVol, dlnaConnected -> dlnaVol to dlnaConnected },
        com.music.ondelo.playback.tvremote.TvRemoteController.state,
    ) { (phone, castVol, casting), (airVol, airConnected), (dlnaVol, dlnaConnected), tv ->
        when {
            tv.connected -> ((tv.status?.volumePercent ?: 50) / 100f).coerceIn(0f, 1f)
            casting -> castVol
            airConnected -> airVol
            dlnaConnected -> dlnaVol
            else -> phone
        }
    }
        .stateIn(scope, SharingStarted.Eagerly, system.level.value)

    override val adjustable: StateFlow<Boolean> = combine(
        system.adjustable,
        CastController.state.map { it.casting },
        AirPlayController.state.map { it.connected },
        DlnaController.state.map { it.connected },
        com.music.ondelo.playback.tvremote.TvRemoteController.state.map { it.connected },
    ) { sysAdj, casting, airConnected, dlnaConnected, tvConnected ->
        when {
            tvConnected -> true
            casting -> true
            airConnected -> true
            dlnaConnected -> true
            else -> sysAdj
        }
    }.stateIn(scope, SharingStarted.Eagerly, system.adjustable.value)

    override fun set(level: Float) {
        if (!adjustable.value) return
        when {
            com.music.ondelo.playback.tvremote.TvRemoteController.state.value.connected ->
                com.music.ondelo.playback.tvremote.TvRemoteController.setVolume((level.coerceIn(0f, 1f) * 100f).toInt())
            CastController.state.value.casting -> CastController.setVolume(level)
            AirPlayController.state.value.connected -> AirPlayController.setVolume(level)
            DlnaController.state.value.connected -> DlnaController.setVolume(level)
            else -> system.set(level)
        }
    }

    override fun refresh() = system.refresh()
}

/**
 * The music stream's volume. Hardware keys and the system panel change it
 * behind the app's back, so Settings is watched and the level follows.
 */
private class MusicStreamVolume(private val context: Context) : SystemVolume {
    private val manager = context.getSystemService(AudioManager::class.java)
    private val _level = MutableStateFlow(read())
    override val level: StateFlow<Float> = _level.asStateFlow()
    override val adjustable: StateFlow<Boolean> = MutableStateFlow(manager?.isVolumeFixed != true).asStateFlow()

    init {
        context.contentResolver.registerContentObserver(
            Settings.System.CONTENT_URI,
            true,
            object : ContentObserver(Handler(Looper.getMainLooper())) {
                override fun onChange(selfChange: Boolean) = refresh()
            },
        )
    }

    private fun max(): Int = manager?.getStreamMaxVolume(AudioManager.STREAM_MUSIC)?.coerceAtLeast(1) ?: 15

    private fun read(): Float =
        (manager?.getStreamVolume(AudioManager.STREAM_MUSIC) ?: 0).toFloat() / max()

    override fun set(level: Float) {
        manager?.setStreamVolume(AudioManager.STREAM_MUSIC, (level * max()).roundToInt(), 0)
    }

    override fun refresh() {
        _level.value = read()
    }
}

private class BackdropPlayerFrost(val backdrop: SnapshotBackdrop) : PlayerFrost {
    override val hasStill: Boolean get() = backdrop.hasStill
    @Composable
    override fun Modifier.frostSource(): Modifier = snapshotBackdropSource(backdrop)

    override fun capture() = backdrop.capture()

    override fun release() = backdrop.release()

    override fun Modifier.frostPanel(shape: Shape, fill: Color): Modifier = menuBackdropFrost(backdrop, shape, fill)
}
