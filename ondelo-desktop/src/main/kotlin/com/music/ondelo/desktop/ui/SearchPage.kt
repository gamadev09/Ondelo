package com.music.ondelo.desktop.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.hoverable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsHoveredAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.History
import androidx.compose.material.icons.rounded.LibraryMusic
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.music.ondelo.data.YtMusicRepository
import com.music.ondelo.data.model.BrowseItem
import com.music.ondelo.data.model.BrowseType
import com.music.ondelo.data.model.MoodGenre
import com.music.ondelo.data.model.MoodGenreSection
import com.music.ondelo.data.model.SearchFilter
import com.music.ondelo.data.model.SearchResult
import com.music.ondelo.data.model.UiState
import com.music.ondelo.desktop.AppState
import com.music.ondelo.desktop.Page
import com.music.ondelo.desktop.song
import java.io.File
import kotlinx.coroutines.delay

/** The last searches, kept between launches. */
private object RecentSearches {
    private val file = File(System.getProperty("user.home"), ".config/sonora/search_history.txt")

    var terms by mutableStateOf(runCatching { file.readLines().filter { it.isNotBlank() }.take(12) }.getOrDefault(emptyList()))
        private set

    fun add(term: String) = change(listOf(term.trim()) + terms.filterNot { it.equals(term.trim(), ignoreCase = true) })
    fun remove(term: String) = change(terms - term)
    fun clear() = change(emptyList())

    private fun change(to: List<String>) {
        terms = to.filter { it.isNotBlank() }.take(12)
        runCatching {
            file.parentFile?.mkdirs()
            file.writeText(terms.joinToString("\n"))
        }
    }
}

@Composable
internal fun SearchPage(app: AppState, padding: PaddingValues) {
    var inLibrary by remember { mutableStateOf(false) }
    var typed by remember { mutableStateOf(app.query) }
    var suggestions by remember { mutableStateOf<List<String>>(emptyList()) }
    var moods by remember { mutableStateOf<UiState<List<MoodGenreSection>>>(UiState.Loading) }

    fun submit(text: String) {
        typed = text
        app.search(text)
        RecentSearches.add(text)
    }

    var moodsReload by remember { mutableStateOf(0) }
    LaunchedEffect(moodsReload) {
        moods = UiState.Loading
        moods = YtMusicRepository.moodAndGenres().fold({ UiState.Success(it) }, { UiState.Error(it.message.orEmpty()) })
    }
    LaunchedEffect(typed) {
        suggestions = emptyList()
        if (typed.isBlank()) app.search("")
        if (typed.trim().length < 2 || typed == app.query) return@LaunchedEffect
        delay(180)
        suggestions = YtMusicRepository.searchSuggestions(typed.trim()).getOrNull().orEmpty().take(8)
    }

    Column(Modifier.fillMaxSize().padding(top = padding.calculateTopPadding())) {
        Row(Modifier.padding(horizontal = Gutter), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            SearchField(typed, { typed = it }, if (inLibrary) "Your library" else "Songs, artists, albums, lyrics", Modifier.weight(1f), focusAtStart = true) { if (!inLibrary) submit(typed) }
            PillSwitch(listOf("YouTube", "Library"), if (inLibrary) 1 else 0) { inLibrary = it == 1 }
        }
        if (!inLibrary && typed.isNotBlank() && typed == app.query) {
            Row(
                Modifier
                    .fillMaxWidth()
                    .horizontalScroll(rememberScrollState())
                    .padding(horizontal = Gutter, vertical = 10.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                (SearchFilter.entries - SearchFilter.LIBRARY).forEach { option ->
                    ChoiceChip(option.label, app.filter == option) { app.search(by = option) }
                }
            }
        }
        val searchList = rememberLazyListState()
        LazyColumn(Modifier.fillMaxSize().smoothWheelScroll(searchList), state = searchList, contentPadding = PaddingValues(top = 8.dp, bottom = padding.calculateBottomPadding())) {
            when {
                inLibrary -> Unit
                typed.isBlank() -> browse(app, moods, onSearch = ::submit, onRetryMoods = { moodsReload++ })
                typed != app.query -> items(suggestions) { term -> TermRow(Icons.Rounded.Search, term) { submit(term) } }
                app.filter == SearchFilter.ALL -> overview(app)
                else -> results(app)
            }
            if (inLibrary) item { LibraryMatches(app, typed) }
        }
    }
}

private fun LazyListScope.browse(app: AppState, moods: UiState<List<MoodGenreSection>>, onSearch: (String) -> Unit, onRetryMoods: () -> Unit) {
    if (RecentSearches.terms.isNotEmpty()) {
        item {
            Row(verticalAlignment = Alignment.CenterVertically) {
                SectionTitle("Recent Searches", Modifier.weight(1f))
                PillButton("Clear", Modifier.padding(end = Gutter), onClick = RecentSearches::clear)
            }
        }
        items(RecentSearches.terms.take(6), key = { "recent:$it" }) { term ->
            TermRow(Icons.Rounded.History, term, onRemove = { RecentSearches.remove(term) }) { onSearch(term) }
        }
    }
    when (moods) {
        is UiState.Loading -> item(key = "moods-loading") { LoadingState() }
        is UiState.Error -> item(key = "moods-error") { ErrorState(app, moods, PaddingValues(), again = onRetryMoods) }
        is UiState.Success -> items(moods.data, key = { "mood:${it.title}" }) { section ->
            MoodSection(section) { mood ->
                app.open(Page.Mood(mood.browseId, mood.params, mood.title))
            }
        }
    }
}

/** Plain tiles with the stripe YouTube Music gives each mood. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun MoodSection(section: MoodGenreSection, onOpen: (MoodGenre) -> Unit) {
    Column(Modifier.padding(top = 12.dp)) {
        SectionTitle(section.title)
        FlowRow(Modifier.fillMaxWidth().padding(horizontal = Gutter), horizontalArrangement = Arrangement.spacedBy(10.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            section.items.forEach { mood ->
                val interaction = remember { MutableInteractionSource() }
                val hovered by interaction.collectIsHoveredAsState()
                Row(
                    Modifier
                        .width(188.dp)
                        .height(48.dp)
                        .clip(RoundedCornerShape(8.dp))
                        .background(ink(if (hovered) 0.13f else 0.08f))
                        .hoverable(interaction)
                        .clickable(interactionSource = interaction, indication = null) { onOpen(mood) },
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    Box(Modifier.width(5.dp).height(48.dp).background(mood.stripeColor?.let { Color(it.toInt()) } ?: ink(0.3f)))
                    Text(mood.title, style = MaterialTheme.typography.titleSmall, color = Color.White, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
            }
        }
    }
}

@Composable
private fun TermRow(icon: ImageVector, term: String, onRemove: (() -> Unit)? = null, onClick: () -> Unit) {
    val interaction = remember { MutableInteractionSource() }
    val hovered by interaction.collectIsHoveredAsState()
    Row(
        Modifier
            .fillMaxWidth()
            .padding(horizontal = Gutter - 8.dp)
            .clip(RoundedCornerShape(8.dp))
            .background(ink(if (hovered) 0.07f else 0f))
            .hoverable(interaction)
            .clickable(interactionSource = interaction, indication = null, onClick = onClick)
            .padding(horizontal = 8.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        Icon(icon, contentDescription = null, tint = ink(0.5f), modifier = Modifier.size(19.dp))
        Text(term, style = MaterialTheme.typography.bodyLarge, color = Color.White, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f).padding(vertical = 4.dp))
        if (onRemove != null) IconAction(Icons.Rounded.Close, "Remove", size = 15.dp, onClick = onRemove)
    }
}

private fun LazyListScope.results(app: AppState) {
    when (val state = app.results) {
        null, is UiState.Loading -> item { LoadingState() }
        is UiState.Error -> item { ErrorState(app, state, PaddingValues(), again = { app.search() }) }
        is UiState.Success -> {
            if (state.data.isEmpty()) item { MessageState(Icons.Rounded.Search, "No Results for “${app.query}”") }
            val songs = state.data.mapNotNull { it.song }
            itemsIndexed(state.data, key = { index, _ -> "result:$index" }) { _, result ->
                val song = result.song
                val item = (result as? SearchResult.Browse)?.item
                if (song != null) {
                    val playing by app.player.currentSong.collectAsState()
                    SongRow(
                        song, playing?.videoId == song.videoId,
                        onClick = { app.play(songs, songs.indexOf(song)) },
                        onMenu = { app.songMenu = song },
                        modifier = Modifier.padding(horizontal = Gutter - 8.dp),
                    )
                } else if (item != null) {
                    BrowseRow(item) { app.open(app.browsePage(item.browseId, item.title, item.subtitle, item.thumbnailUrl)) }
                }
            }
        }
    }
}

@Composable
private fun BrowseRow(item: BrowseItem, onClick: () -> Unit) {
    val interaction = remember { MutableInteractionSource() }
    val hovered by interaction.collectIsHoveredAsState()
    Row(
        Modifier
            .fillMaxWidth()
            .padding(horizontal = Gutter - 8.dp)
            .clip(RoundedCornerShape(8.dp))
            .background(ink(if (hovered) 0.07f else 0f))
            .hoverable(interaction)
            .clickable(interactionSource = interaction, indication = null, onClick = onClick)
            .padding(horizontal = 8.dp, vertical = 7.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Cover(item.thumbnailUrl, Modifier.size(42.dp), pixels = 120, corner = 6.dp, circle = item.type == BrowseType.ARTIST)
        Column {
            Text(item.title, style = MaterialTheme.typography.titleSmall, color = Color.White, maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (item.subtitle.isNotBlank()) Text(item.subtitle, style = MaterialTheme.typography.bodySmall, color = ink(0.6f), maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
}

@Composable
private fun LibraryMatches(app: AppState, text: String) {
    val downloads by app.store.downloads.collectAsState()
    val files by app.store.localSongs.collectAsState()
    val playlists by app.store.playlists.collectAsState()
    val playing by app.player.currentSong.collectAsState()
    val wanted = text.trim()
    if (wanted.isEmpty()) return MessageState(Icons.Rounded.LibraryMusic, "Search Your Library", "Liked songs, downloads, playlists and files on this computer.")
    val found = remember(wanted, app.liked, downloads, files, playlists) {
        (app.liked + downloads + files + playlists.flatMap { it.songs }).distinctBy { it.videoId }
            .filter { song -> listOfNotNull(song.title, song.artist, song.albumName).any { it.contains(wanted, ignoreCase = true) } }
            .take(100)
    }
    if (found.isEmpty()) return MessageState(Icons.Rounded.Search, "No Results for “$wanted”")
    Column(Modifier.padding(horizontal = Gutter - 8.dp)) {
        found.forEachIndexed { index, song -> SongRow(song, playing?.videoId == song.videoId, onClick = { app.play(found, index) }, onMenu = { app.songMenu = song }) }
    }
}
