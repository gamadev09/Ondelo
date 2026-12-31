package com.music.ondelo.desktop.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.ArrowDownward
import androidx.compose.material.icons.rounded.ArrowUpward
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Delete
import androidx.compose.material.icons.rounded.Edit
import androidx.compose.material.icons.rounded.FavoriteBorder
import androidx.compose.material.icons.rounded.FileDownload
import androidx.compose.material.icons.rounded.History
import androidx.compose.material.icons.rounded.MusicNote
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material.icons.rounded.Shuffle
import androidx.compose.material.icons.rounded.Storage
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
import androidx.compose.ui.draw.shadow
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.music.ondelo.data.model.Song
import com.music.ondelo.data.model.UiState
import com.music.ondelo.desktop.AppState
import com.music.ondelo.desktop.Page
import com.music.ondelo.desktop.PlayedSong
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.format.DateTimeFormatter

private enum class Show(val label: String) { All("All"), Liked("Liked"), Downloaded("Downloaded") }

/** An album or playlist: the cover beside its details, then its songs. */
@Composable
internal fun CollectionPage(app: AppState, page: Page.Collection, padding: PaddingValues) {
    val state = app.collections[page.id]
    if (state is UiState.Error) return ErrorState(app, state, padding, again = { app.load(page, again = true) })
    val loaded = (state as? UiState.Success)?.data
    val songs = loaded?.songs.orEmpty()
    val album = page.id.startsWith("MPRE")
    val lead = songs.firstOrNull()?.takeIf { album && it.artistId != null }
    SongListPage(
        app, songs, padding,
        loading = loaded == null,
        empty = Triple(Icons.Rounded.MusicNote, "No Songs", "There's nothing to play here."),
        onEnd = { app.loadMore(page) },
        numbered = true,
        header = {
            CollectionHeader(
                title = loaded?.title?.takeIf { it.isNotBlank() } ?: page.title,
                artist = lead?.artist,
                onArtist = { lead?.let(app::openArtist) },
                subtitle = loaded?.subtitle?.takeIf { it.isNotBlank() } ?: page.subtitle,
                count = if (loaded == null) null else if (loaded.next != null) "${songs.size}+ songs" else countOf(songs.size),
                cover = loaded?.thumbnailUrl ?: page.thumbnailUrl,
                description = loaded?.description,
                songs = songs,
                app = app,
            )
        },
    )
}

@Composable
internal fun PlaylistPage(app: AppState, page: Page.Playlist, padding: PaddingValues) {
    val playlists by app.store.playlists.collectAsState()
    val playlist = playlists.firstOrNull { it.id == page.id } ?: return
    var renaming by remember { mutableStateOf(false) }
    SongListPage(
        app, playlist.songs, padding,
        empty = Triple(Icons.Rounded.MusicNote, "An Empty Playlist", "Add songs from any song's menu."),
        rowTools = { index ->
            IconAction(Icons.Rounded.ArrowUpward, "Move Up", size = 16.dp, enabled = index > 0) { app.store.reorderSongInPlaylist(page.id, index, index - 1) }
            IconAction(Icons.Rounded.ArrowDownward, "Move Down", size = 16.dp, enabled = index < playlist.songs.lastIndex) { app.store.reorderSongInPlaylist(page.id, index, index + 1) }
            IconAction(Icons.Rounded.Close, "Remove From Playlist", size = 16.dp) { app.store.removeSongFromPlaylist(page.id, index) }
        },
        header = {
            CollectionHeader(
                title = playlist.name, artist = null, onArtist = {}, subtitle = "On this computer", count = countOf(playlist.songs.size),
                cover = playlist.songs.firstOrNull()?.thumbnailUrl, description = null, songs = playlist.songs, app = app,
            ) {
                GlassDisc("Rename", Icons.Rounded.Edit) { renaming = true }
                GlassDisc("Delete Playlist", Icons.Rounded.Delete) { app.deletePlaylist(playlist) }
            }
        },
    )
    if (renaming) NameDialog("Rename Playlist", "Save", playlist.name, onDismiss = { renaming = false }) { app.store.renamePlaylist(page.id, it) }
}

@Composable
internal fun LikedPage(app: AppState, padding: PaddingValues) = SongListPage(
    app, app.liked, padding,
    empty = Triple(Icons.Rounded.FavoriteBorder, "No Liked Songs", "Songs you like show up here."),
)

@Composable
internal fun DownloadsPage(app: AppState, padding: PaddingValues) {
    val songs by app.store.downloads.collectAsState()
    val active by app.store.downloadingIds.collectAsState()
    SongListPage(
        app, songs, padding,
        empty = Triple(Icons.Rounded.FileDownload, "No Downloads", "Download songs from their menu to play them offline."),
        header = if (active.isEmpty()) null else ({
            Text("Downloading ${countOf(active.size)}…", style = MaterialTheme.typography.bodyMedium, color = ink(0.65f), modifier = Modifier.padding(horizontal = Gutter, vertical = 8.dp))
        }),
        rowTools = { index -> IconAction(Icons.Rounded.Delete, "Remove Download", size = 16.dp) { app.store.deleteDownload(songs[index].videoId) } },
    )
}

@Composable
internal fun VaultPage(app: AppState, padding: PaddingValues) {
    val songs by app.store.vaultSongs.collectAsState()
    val usedBytes by app.store.vaultUsedBytes.collectAsState()
    SongListPage(
        app, songs, padding,
        empty = Triple(Icons.Rounded.Storage, "Offline Vault is Empty", "Songs you play are saved here automatically for instant offline playback."),
        header = if (songs.isEmpty()) null else ({
            Row(
                Modifier.fillMaxWidth().padding(horizontal = Gutter, vertical = 8.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Text(
                    "${countOf(songs.size)} · ${formatBytes(usedBytes)}",
                    style = MaterialTheme.typography.bodyMedium,
                    color = ink(0.65f),
                )
                PillButton("Clear Offline Vault", onClick = app.store::clearVault)
            }
        }),
        rowTools = { index -> IconAction(Icons.Rounded.Delete, "Remove From Offline Vault", size = 16.dp) { app.store.removeFromVault(songs[index].videoId) } },
    )
}

/** What this computer has played, by day. */
@Composable
internal fun HistoryPage(app: AppState, padding: PaddingValues) {
    val history by app.store.history.collectAsState()
    val playing by app.player.currentSong.collectAsState()
    if (history.isEmpty()) return MessageState(Icons.Rounded.History, "No History Yet", "What you play shows up here.", Modifier.centred(padding))
    val days = remember(history) { history.groupBy(PlayedSong::day) }
    val historyList = rememberLazyListState()
    LazyColumn(Modifier.fillMaxSize().smoothWheelScroll(historyList), state = historyList, contentPadding = padding) {
        days.forEach { (day, played) ->
            item(key = "day:$day") { SectionTitle(day.title) }
            itemsIndexed(played, key = { _, it -> "${it.playedAt}" }) { _, entry ->
                SongRow(entry.song, playing?.videoId == entry.song.videoId, onClick = { app.startRadio(entry.song) }, onMenu = { app.songMenu = entry.song }, modifier = Modifier.padding(horizontal = Gutter - 8.dp))
            }
        }
        item { PillButton("Clear History", Modifier.padding(Gutter), onClick = app.store::clearHistory) }
    }
}

private val PlayedSong.day: LocalDate get() = Instant.ofEpochMilli(playedAt).atZone(ZoneId.systemDefault()).toLocalDate()

private val LocalDate.title: String
    get() = when (this) {
        LocalDate.now() -> "Today"
        LocalDate.now().minusDays(1) -> "Yesterday"
        else -> format(DateTimeFormatter.ofPattern("EEEE, d MMMM"))
    }

/** A list of songs with a field to narrow it, and Play and Shuffle where no [header] has them. */
@Composable
internal fun SongListPage(
    app: AppState,
    songs: List<Song>,
    padding: PaddingValues,
    empty: Triple<ImageVector, String, String>,
    loading: Boolean = false,
    numbered: Boolean = false,
    onEnd: () -> Unit = {},
    rowTools: @Composable (Int) -> Unit = {},
    header: (@Composable () -> Unit)? = null,
) {
    var text by remember { mutableStateOf("") }
    var show by remember { mutableStateOf(Show.All) }
    val playing by app.player.currentSong.collectAsState()
    val downloads by app.store.downloads.collectAsState()
    val shown = songs.withIndex().filter { (_, song) ->
        (text.isBlank() || song.title.contains(text.trim(), ignoreCase = true) || song.artist.contains(text.trim(), ignoreCase = true)) && when (show) {
            Show.All -> true
            Show.Liked -> app.isLiked(song)
            Show.Downloaded -> downloads.any { it.videoId == song.videoId }
        }
    }
    val songList = rememberLazyListState()
    LazyColumn(Modifier.fillMaxSize().smoothWheelScroll(songList), state = songList, contentPadding = padding) {
        if (header != null) item(key = "header") { header() }
        if (songs.isNotEmpty()) {
            item(key = "tools") {
                Row(
                    Modifier.fillMaxWidth().padding(horizontal = Gutter, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    if (!numbered && header == null) {
                        PlayPill { app.play(songs) }
                        GlassDisc("Shuffle", Icons.Rounded.Shuffle) { app.playShuffled(songs) }
                        Spacer(Modifier.width(8.dp))
                    }
                    SearchField(text, { text = it }, "Find in these songs", Modifier.weight(1f).widthIn(max = 360.dp))
                    Spacer(Modifier.weight(0.01f))
                    Show.entries.forEach { ChoiceChip(it.label, show == it) { show = it } }
                }
            }
        }
        when {
            loading -> item { LoadingState() }
            songs.isEmpty() -> item { MessageState(empty.first, empty.second, empty.third) }
            shown.isEmpty() -> item { MessageState(Icons.Rounded.Search, "No Matches") }
        }
        itemsIndexed(shown, key = { _, (index, song) -> "$index:${song.videoId}" }) { place, (index, song) ->
            SongRow(
                song, playing?.videoId == song.videoId,
                onClick = { app.play(shown.map { it.value }, place) },
                onMenu = { app.songMenu = song },
                modifier = Modifier.padding(horizontal = Gutter - 8.dp),
                number = if (numbered) index + 1 else null,
                onHover = { if (shown.size == songs.size) rowTools(index) },
            )
            if (place == shown.lastIndex) LaunchedEffect(songs.size) { onEnd() }
        }
    }
}

@Composable
private fun CollectionHeader(
    title: String,
    artist: String?,
    onArtist: () -> Unit,
    subtitle: String,
    count: String?,
    cover: String?,
    description: String?,
    songs: List<Song>,
    app: AppState,
    buttons: @Composable () -> Unit = {},
) {
    var expanded by remember { mutableStateOf(false) }
    Column(Modifier.fillMaxWidth().padding(start = 24.dp, end = 24.dp, top = 8.dp, bottom = 12.dp), verticalArrangement = Arrangement.spacedBy(18.dp)) {
        Row(verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(28.dp)) {
            Cover(cover, Modifier.size(240.dp).shadow(20.dp, RoundedCornerShape(12.dp), clip = false), pixels = 600, corner = 12.dp)
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(title, style = MaterialTheme.typography.displayLarge, color = Color.White, maxLines = 2, overflow = TextOverflow.Ellipsis)
                if (!artist.isNullOrBlank()) {
                    Text(
                        artist, style = MaterialTheme.typography.titleMedium, color = ink(0.85f), maxLines = 1, overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.clickable(remember { MutableInteractionSource() }, indication = null, onClick = onArtist),
                    )
                }
                val details = listOfNotNull(subtitle.removePrefix(artist.orEmpty()).removePrefix(" • ").takeIf { it.isNotBlank() }, count).joinToString(" • ")
                if (details.isNotEmpty()) Text(details, style = MaterialTheme.typography.bodySmall, color = ink(0.6f), maxLines = 2, overflow = TextOverflow.Ellipsis)
                Spacer(Modifier.height(2.dp))
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    PlayPill(enabled = songs.isNotEmpty()) { app.play(songs) }
                    GlassDisc("Shuffle", Icons.Rounded.Shuffle, enabled = songs.isNotEmpty()) { app.playShuffled(songs) }
                    buttons()
                }
            }
        }
        // Under the cover, so opening it only pushes the songs down.
        if (!description.isNullOrBlank()) {
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(description, style = MaterialTheme.typography.bodyMedium, color = ink(0.65f), maxLines = if (expanded) Int.MAX_VALUE else 2, overflow = TextOverflow.Ellipsis)
                Text(
                    if (expanded) "Less" else "More", style = MaterialTheme.typography.labelLarge, color = Color.White,
                    modifier = Modifier.clickable(remember { MutableInteractionSource() }, indication = null) { expanded = !expanded },
                )
            }
        }
    }
}
