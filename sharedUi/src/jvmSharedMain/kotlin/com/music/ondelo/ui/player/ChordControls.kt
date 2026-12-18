package com.music.ondelo.ui.player

import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.Dp
import com.music.ondelo.data.model.Song
import com.music.ondelo.playback.chords.ChordEvent
import dev.chrisbanes.haze.HazeState
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.StateFlow

data class ChordJobSnapshot(
    val loading: Boolean = false,
    val progress: Float = 0f,
    val events: List<ChordEvent>? = null,
    val error: String? = null,
    val generation: Long = 0L,
)

interface ChordAnalysisSource {
    suspend fun cached(song: Song): List<ChordEvent>? = null
    suspend fun analyze(song: Song, onProgress: (Float) -> Unit): List<ChordEvent> = emptyList()
    fun jobState(song: Song): StateFlow<ChordJobSnapshot>? = null
    fun startBackground(song: Song): Boolean = false
    fun cancelBackground(song: Song) {}
}

internal enum class ChordInstrument { INLINE, GUITAR, PIANO }

internal class ChordUiState(private val scope: CoroutineScope) {
    var events by mutableStateOf<List<ChordEvent>?>(null)
    var loading by mutableStateOf(false)
    var progress by mutableFloatStateOf(0f)
    var error by mutableStateOf<String?>(null)
    var show by mutableStateOf(false)
    var simplify by mutableStateOf(false)
    val notation: Int = 0
    var options by mutableStateOf(false)
    var instrument by mutableStateOf(ChordInstrument.INLINE)
    val piano: Boolean get() = false
    val guitar: Boolean get() = false
    var diagramsExpanded by mutableStateOf(false)
    var capo by mutableIntStateOf(0)
    var accentColor by mutableStateOf(Color.White)
    var positionMs by mutableLongStateOf(0L)
    var playhead: LyricPlayhead? = null
    var active by mutableStateOf(false)
    var job: Job? = null
    var canCancel by mutableStateOf(false)
    var appliedGeneration: Long = 0L

    fun displayEvents(): List<ChordEvent> = emptyList()
    fun startAnalysis(song: Song, source: ChordAnalysisSource) {}
    fun cancelAnalysis(song: Song, source: ChordAnalysisSource) {}
}

@Composable
internal fun rememberChordState(
    song: Song,
    source: ChordAnalysisSource,
    playhead: LyricPlayhead,
    active: Boolean,
): ChordUiState {
    val scope = rememberCoroutineScope()
    return remember(song.videoId, source) { ChordUiState(scope) }
}

@Composable
internal fun ChordAnalysisToggleButton(
    song: Song,
    source: ChordAnalysisSource,
    state: ChordUiState,
    enabled: Boolean,
    modifier: Modifier = Modifier,
) {}

@Composable
internal fun ChordControls(
    song: Song,
    source: ChordAnalysisSource,
    state: ChordUiState,
    active: Boolean,
    synced: Boolean,
    hazeState: HazeState? = null,
    simplifyOnly: Boolean = true,
) {}

@Composable
internal fun LyricChordLine(
    events: List<ChordEvent>,
    state: ChordUiState,
    alignEnd: Boolean,
    inset: Dp,
    modifier: Modifier = Modifier,
) {}

@Composable
internal fun ChordOptionsPopover(
    expanded: Boolean,
    onDismiss: () -> Unit,
    state: ChordUiState,
    song: Song,
    source: ChordAnalysisSource,
    showCapoInMenu: Boolean,
    hazeState: HazeState?,
    showInstrumentSelector: Boolean = false,
) {}

@Composable
internal fun LandscapeChordPanel(
    song: Song,
    source: ChordAnalysisSource,
    state: ChordUiState,
    hazeState: HazeState?,
    modifier: Modifier = Modifier,
) {}

@Composable
internal fun InstrumentChordPanel(state: ChordUiState) {}
