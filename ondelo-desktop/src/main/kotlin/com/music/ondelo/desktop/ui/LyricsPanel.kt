package com.music.ondelo.desktop.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Mic
import androidx.compose.material.icons.rounded.Translate
import androidx.compose.material.icons.rounded.Tune
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import com.music.ondelo.desktop.AppState
import com.music.ondelo.desktop.LyricsSettings
import com.music.ondelo.ui.player.DesktopLyricsContent
import com.music.ondelo.ui.player.VocalSeparationUiState

/** The lyrics under their buttons. [textScale] is 1 for the side panel. */
@Composable
internal fun LyricsPanel(app: AppState, textScale: Float, modifier: Modifier = Modifier) {
    val song by app.player.currentSong.collectAsState()
    val playing by app.player.isPlaying.collectAsState()
    val current = song
    if (current == null) {
        MessageState(Icons.Rounded.Mic, "Nothing Playing", "The words show up here once a song starts.", modifier)
        return
    }
    val lyrics = app.lyrics
    lyrics.Follow(app.player)
    val offset = LyricsSettings.offset(current.videoId)
    Column(modifier) {
        LyricsToolbar(app)
        val density = LocalDensity.current
        CompositionLocalProvider(LocalDensity provides Density(density.density, density.fontScale * textScale * LyricsSettings.textSize)) {
            DesktopLyricsContent(
                lines = lyrics.lines,
                subLines = lyrics.underLines,
                trackKey = current.videoId,
                positionFlow = app.player.positionMs,
                offsetMs = offset,
                sampledAtNanos = { app.player.positionSampledAtNanos },
                isPlaying = playing,
                looking = lyrics.loading,
                onSeekToLine = { app.seekToMs((it + offset).coerceAtLeast(0)) },
                modifier = Modifier.fillMaxSize(),
            )
        }
    }
}

/** Where the words come from, Sing, romanization and translation. */
@Composable
private fun LyricsToolbar(app: AppState) {
    val lyrics = app.lyrics
    val song by app.player.currentSong.collectAsState()
    val vocals by app.vocals.state.collectAsState()
    var options by remember { mutableStateOf(false) }
    song?.takeIf { options }?.let { LyricsOptions(app.lyrics, it.videoId, onDismiss = { options = false }) }
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            GlassDisc("Lyrics Options", Icons.Rounded.Tune) { options = true }
            GlassDisc("Sing", Icons.Rounded.Mic, active = vocals is VocalSeparationUiState.Active) {
                song?.let(app.vocals::toggle)
            }
            GlassDisc("Romanization", text = "Aa", active = lyrics.romanized) { lyrics.romanized = !lyrics.romanized }
            GlassDisc("Translation", Icons.Rounded.Translate, active = lyrics.translated) { lyrics.translated = !lyrics.translated }
        }
        (vocals as? VocalSeparationUiState.Active)?.let { VocalLevel(it.vocalGain, app.vocals::setVocalGain) }
    }
}

@Composable
private fun VocalLevel(gain: Float, onChange: (Float) -> Unit) {
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        Note("Vocals")
        SlimTrack(gain, Modifier.weight(1f), thin = 6.dp, thick = 8.dp, onChange = onChange)
        Note(percent(gain))
    }
}

@Composable
private fun Note(text: String) = Text(text, style = MaterialTheme.typography.labelMedium, color = ink(0.78f))

private fun percent(fraction: Float) = "${(fraction * 100).toInt()}%"
