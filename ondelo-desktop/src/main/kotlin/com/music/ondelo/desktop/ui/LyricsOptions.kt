package com.music.ondelo.desktop.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.hoverable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsHoveredAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Remove
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp
import com.music.ondelo.data.lyrics.LyricsSource
import com.music.ondelo.desktop.LyricsSettings
import com.music.ondelo.desktop.LyricsState
import com.music.ondelo.desktop.TranslationLanguages

private enum class Screen(val title: String) { Options("Lyrics"), Sources("Lyrics Sources"), Language("Translate To") }

/** Where the lyrics come from, how they're translated, their timing and their size. */
@Composable
internal fun LyricsOptions(lyrics: LyricsState, songId: String, onDismiss: () -> Unit) {
    var screen by remember { mutableStateOf(Screen.Options) }
    val back = { screen = Screen.Options }
    Panel(screen.title, onDismiss, width = 440.dp, onBack = back.takeIf { screen != Screen.Options }) {
        when (screen) {
            Screen.Options -> Options(lyrics, songId, onDismiss) { screen = it }
            Screen.Sources -> Sources(lyrics, onDismiss)
            Screen.Language -> Choices(TranslationLanguages, TranslationLanguages.first { it.first == LyricsSettings.language }, { it.second }) {
                LyricsSettings.changeLanguage(it.first)
                back()
            }
        }
    }
}

@Composable
private fun Options(lyrics: LyricsState, songId: String, onDismiss: () -> Unit, onOpen: (Screen) -> Unit) {
    Group {
        OptionRow("Source", value = lyrics.source?.title ?: if (lyrics.loading) "Looking…" else "None found")
        Line()
        OptionRow("Search Again") { lyrics.searchAgain(); onDismiss() }
    }
    Group {
        OptionRow("Lyrics Sources", value = lyrics.picked?.title ?: "Automatic", leads = true) { onOpen(Screen.Sources) }
        Line()
        ControlRow("Prefer word-by-word lyrics") { Toggle(LyricsSettings.wordByWord, LyricsSettings::changeWordByWord) }
        Line()
        val language = TranslationLanguages.first { it.first == LyricsSettings.language }.second
        OptionRow("Translate to", value = language, leads = true) { onOpen(Screen.Language) }
    }
    if (lyrics.lines.isNotEmpty()) {
        val offset = LyricsSettings.offset(songId)
        Group("Timing") {
            ControlRow(if (offset == 0) "In sync" else "%+.1f s".format(offset / 1000f)) {
                if (offset != 0) PillButton("Reset") { LyricsSettings.changeOffset(songId, 0) }
                IconAction(Icons.Rounded.Remove, "Earlier", size = 17.dp) { LyricsSettings.changeOffset(songId, offset - 100) }
                IconAction(Icons.Rounded.Add, "Later", size = 17.dp) { LyricsSettings.changeOffset(songId, offset + 100) }
            }
        }
    }
    Group("Text Size") {
        Row(Modifier.height(46.dp).padding(horizontal = 14.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            val sizes = LyricsSettings.textSizes
            val span = sizes.endInclusive - sizes.start
            Text("A", style = MaterialTheme.typography.labelMedium, color = ink(0.6f))
            SlimTrack((LyricsSettings.textSize - sizes.start) / span, Modifier.weight(1f), onEnd = { LyricsSettings.keepTextSize() }) {
                LyricsSettings.changeTextSize(sizes.start + it * span)
            }
            Text("A", style = MaterialTheme.typography.titleLarge, color = ink(0.6f))
        }
    }
}

@Composable
private fun Sources(lyrics: LyricsState, onDismiss: () -> Unit) {
    val search = { lyrics.searchAgain(); onDismiss() }
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
        InputField(lyrics.title, { lyrics.title = it }, "Title", Modifier.weight(1f), onSubmit = search)
        InputField(lyrics.artist, { lyrics.artist = it }, "Artist", Modifier.weight(1f), onSubmit = search)
        PillButton("Search", primary = true, onClick = search)
    }
    Choices(listOf(null) + LyricsSource.entries, lyrics.picked, { it?.title ?: "Automatic" }, { it?.timing ?: "The best of all of them" }) { lyrics.pick(it) }
}

@Composable
private fun Group(title: String? = null, content: @Composable ColumnScope.() -> Unit) = CardGroup(title, content)

@Composable
private fun Line() = CardDivider()

@Composable
private fun ControlRow(label: String, trailing: @Composable () -> Unit) {
    Row(Modifier.fillMaxWidth().height(46.dp).padding(start = 14.dp, end = 10.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
        Text(label, style = MaterialTheme.typography.bodyMedium, color = Color.White, modifier = Modifier.weight(1f))
        trailing()
    }
}

/** [leads] puts an arrow at the end, for a row that opens another screen. */
@Composable
private fun OptionRow(label: String, value: String? = null, leads: Boolean = false, onClick: (() -> Unit)? = null) {
    val interaction = remember { MutableInteractionSource() }
    val hovered by interaction.collectIsHoveredAsState()
    Box(
        Modifier
            .background(ink(if (hovered && onClick != null) 0.07f else 0f))
            .then(if (onClick != null) Modifier.hoverable(interaction).clickable(interactionSource = interaction, indication = null, onClick = onClick) else Modifier),
    ) {
        ControlRow(label, trailing = {
            if (value != null) Text(value, style = MaterialTheme.typography.bodyMedium, color = ink(0.62f), modifier = Modifier.padding(end = if (leads) 0.dp else 4.dp))
            if (leads) Icon(Icons.AutoMirrored.Rounded.KeyboardArrowRight, contentDescription = null, tint = ink(0.42f), modifier = Modifier.size(20.dp))
        })
    }
}

@Composable
private fun <T> Choices(all: List<T>, chosen: T, label: (T) -> String, detail: (T) -> String? = { null }, onChoose: (T) -> Unit) {
    LazyColumn(Modifier.fillMaxWidth().heightIn(max = 380.dp).clip(RoundedCornerShape(12.dp)).background(ink(0.07f))) {
        items(all) { choice ->
            val interaction = remember { MutableInteractionSource() }
            val hovered by interaction.collectIsHoveredAsState()
            Row(
                Modifier
                    .fillMaxWidth()
                    .background(ink(if (hovered) 0.08f else 0f))
                    .hoverable(interaction)
                    .clickable(interactionSource = interaction, indication = null) { onChoose(choice) }
                    .padding(horizontal = 14.dp, vertical = 9.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Column(Modifier.weight(1f)) {
                    Text(label(choice), style = MaterialTheme.typography.bodyMedium, color = Color.White)
                    detail(choice)?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = ink(0.62f)) }
                }
                if (choice == chosen) Icon(Icons.Rounded.Check, contentDescription = "Chosen", tint = Color.White, modifier = Modifier.size(18.dp))
            }
        }
    }
}

private val LyricsSource.title: String
    get() = when (this) {
        LyricsSource.LRC_RED -> "lrc.red"
        LyricsSource.BINI_LYRICS -> "BiniLyrics"
        LyricsSource.BETTER_LYRICS -> "BetterLyrics"
        LyricsSource.BETTER_LYRICS_PORTATO -> "BetterLyrics Portato"
        LyricsSource.LYRICS_PLUS -> "LyricsPlus"
        LyricsSource.SIMP_MUSIC -> "SimpMusic"
        LyricsSource.UNISON -> "Unison"
        LyricsSource.YOUTUBE_TRANSCRIPT -> "YouTube Transcript"
        LyricsSource.YOUTUBE_MUSIC -> "YouTube Music"
        LyricsSource.MEGALOBIZ -> "Megalobiz"
        LyricsSource.KUGOU -> "KuGou"
        LyricsSource.LRCLIB -> "LRCLIB"
        LyricsSource.MUSIXMATCH -> "Musixmatch"
        LyricsSource.GENIUS -> "Genius"
    }

private val LyricsSource.timing: String
    get() = when (this) {
        LyricsSource.GENIUS -> "Words only"
        LyricsSource.YOUTUBE_MUSIC, LyricsSource.MEGALOBIZ, LyricsSource.KUGOU, LyricsSource.LRCLIB, LyricsSource.MUSIXMATCH -> "Line by line"
        else -> "Word by word"
    }
