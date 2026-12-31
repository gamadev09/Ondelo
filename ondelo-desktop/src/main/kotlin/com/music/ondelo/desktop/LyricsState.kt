package com.music.ondelo.desktop

import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.music.ondelo.data.lyrics.LyricLine
import com.music.ondelo.data.lyrics.LyricWord
import com.music.ondelo.data.lyrics.LyricsRepository
import com.music.ondelo.data.lyrics.LyricsSource
import com.music.ondelo.data.lyrics.LyricsTranslation
import com.music.ondelo.data.lyrics.shiftedBy
import com.music.ondelo.data.model.Song
import com.music.ondelo.data.model.durationMillis
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive

/** The playing song's lyrics and what's shown over and under them, for the side panel and the full player alike. */
@Stable
internal class LyricsState {
    var lines by mutableStateOf<List<LyricLine>>(emptyList())
        private set
    /** Translation and romanization, one line for each of [lines]. */
    var underLines by mutableStateOf<List<LyricLine>?>(null)
        private set
    var source by mutableStateOf<LyricsSource?>(null)
        private set
    var loading by mutableStateOf(false)
        private set
    /** Automatic timing correction applied to [lines], in ms; 0 when none. */
    var syncOffsetMs by mutableStateOf(0L)
        private set

    var translated by mutableStateOf(false)
    var romanized by mutableStateOf(false)

    /** A provider picked by hand, for this song only. Null tries them all. */
    var picked by mutableStateOf<LyricsSource?>(null)
        private set
    var title by mutableStateOf("")
    var artist by mutableStateOf("")
    private var searches by mutableIntStateOf(0)
    private var songId: String? = null
    private var shown: Any? = null

    fun pick(source: LyricsSource?) {
        picked = source
    }

    fun searchAgain() {
        searches++
    }

    /** Keeps the lyrics with the song for as long as they're on screen. */
    @Composable
    fun Follow(player: DesktopAudioPlayer) {
        val song = player.currentSong.collectAsState().value ?: return
        val length by player.durationMs.collectAsState()
        val effectiveLength = length.takeIf { it > 0L } ?: song.durationMillis()
        val known = effectiveLength > 0L
        LaunchedEffect(song.videoId, known, picked, searches, LyricsSettings.wordByWord) {
            if (songId != song.videoId) {
                songId = song.videoId
                title = song.title
                artist = song.leadArtist
                picked = null
                searches = 0
                lines = emptyList()
                source = null
                loading = true
            }
            if (known || picked != null || searches > 0) fetch(song, effectiveLength, player)
        }
        LaunchedEffect(lines, translated, romanized, LyricsSettings.language) { fetchUnderLines(song.videoId) }
        LaunchedEffect(song.videoId, underLines) {
            com.music.ondelo.desktop.playback.dlna.DesktopDlnaController.onLyricsSubLinesChanged(song.videoId, underLines)
        }
    }

    private suspend fun fetch(song: Song, length: Long, player: DesktopAudioPlayer) {
        val choice = picked
        val wanted = listOf(song.videoId, choice, searches, LyricsSettings.wordByWord)
        if (shown == wanted && lines.isNotEmpty()) return
        val byHand = choice != null || searches > 0
        if (byHand) lines = emptyList()
        loading = true
        // The repository keeps lyrics by id; a search by hand must not be answered with the ones it replaces.
        val needsId = choice == null && !byHand || choice in setOf(LyricsSource.YOUTUBE_MUSIC, LyricsSource.YOUTUBE_TRANSCRIPT)
        val found = runCatching {
            LyricsRepository.lyrics(
                videoId = if (needsId) song.videoId else "${song.videoId}#${choice?.name.orEmpty()}#$searches",
                title = title.ifBlank { song.title },
                artist = artist.ifBlank { song.leadArtist },
                durationMs = length,
                album = song.albumName,
                sources = choice?.let(::setOf) ?: LyricsSource.entries.toSet(),
                order = choice?.let(::listOf) ?: LyricsSource.entries,
                prioritizeSyllableSync = LyricsSettings.wordByWord,
                onSourceResult = { from, got ->
                    System.err.println(
                        "[lyrics] ${song.title} / ${song.leadArtist} / ${length}ms -> ${from.label}: " +
                            (got?.lines?.let { "${it.size} lines, ${it.count { l -> l.isWordSynced }} word-timed" } ?: "none"),
                    )
                },
                onPreliminaryResult = { early ->
                    if (early.lines.isNotEmpty()) {
                        lines = early.lines
                        source = early.source
                        loading = false
                    }
                },
            )
        }.getOrNull()
        currentCoroutineContext().ensureActive()
        syncOffsetMs = 0L
        if (found != null) {
            lines = found.lines
            source = found.source
        }
        shown = wanted
        loading = false
        if (found != null) autoSync(player, song, found.lines, found.source)
    }

    /** Shifts the lyrics if the audio shows they run early or late. */
    private suspend fun autoSync(player: DesktopAudioPlayer, song: Song, fetched: List<LyricLine>, from: LyricsSource) {
        val offset = runCatching { DesktopLyricsSync.offsetFor(player, song, fetched, from) }.getOrNull() ?: return
        currentCoroutineContext().ensureActive()
        // Only if nothing replaced these lyrics while the audio was being checked.
        if (lines !== fetched) return
        lines = fetched.shiftedBy(offset)
        syncOffsetMs = offset
    }

    private suspend fun fetchUnderLines(id: String) {
        underLines = null
        val sung = lines
        if (sung.isEmpty() || !translated && !romanized) return
        val language = LyricsSettings.language
        val latin = if (romanized) {
            (runCatching { LyricsTranslation.romanize(id, sung, language) }.getOrNull() as? LyricsTranslation.RomanizationResult.Romanized)?.lines
        } else {
            null
        }
        val meaning = if (translated) {
            (runCatching { LyricsTranslation.translate(id, sung, language) }.getOrNull() as? LyricsTranslation.Result.Translated)?.lines
        } else {
            null
        }
        currentCoroutineContext().ensureActive()
        if (latin == null && meaning == null) return
        underLines = sung.mapIndexed { index, line ->
            val under = listOfNotNull(latin?.getOrNull(index), meaning?.getOrNull(index)).map { it.text.trim() }
                .filter { it.isNotEmpty() && !it.equals(line.text.trim(), ignoreCase = true) }
                .distinctBy { it.lowercase() }
            line.copy(text = under.joinToString("\n"), words = under.flatMap { timedLike(line.words, it) }, timingSource = line)
        }
    }
}

/** Spreads [text]'s words over the times of the sung ones, so a translation sweeps along with its line. */
private fun timedLike(sung: List<LyricWord>, text: String): List<LyricWord> {
    val words = text.split(Regex("\\s+")).filter { it.isNotEmpty() }
    if (sung.isEmpty() || words.isEmpty()) return emptyList()
    if (words.size == sung.size) return words.zip(sung) { word, time -> LyricWord(text = word, startMs = time.startMs, endMs = time.endMs) }
    val letters = words.sumOf { it.length }
    var passed = 0
    return words.mapIndexed { index, word ->
        val first = (passed * sung.size / letters).coerceIn(sung.indices)
        passed += word.length
        val last = (passed * sung.size / letters - 1).coerceIn(first, sung.lastIndex)
        val end = if (index == words.lastIndex) sung.last().endMs else sung[last].endMs
        LyricWord(text = word, startMs = sung[first].startMs, endMs = maxOf(end, sung[first].startMs + 1))
    }
}

private val KindPrefix = Regex("^(Song|Video|Single|Album|EP|Podcast|Episode)\\s*[•·-]\\s*", RegexOption.IGNORE_CASE)

/** Home cards write "Song • Artist • 3M plays" where the artist goes. */
internal val Song.leadArtist: String
    get() = artist.replace(KindPrefix, "").substringBefore(" • ").substringBefore(" · ").trim().ifBlank { artist }
