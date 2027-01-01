package com.music.ondelo.desktop.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.hoverable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsHoveredAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.FileDownload
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.MoreHoriz
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material.icons.rounded.Shuffle
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.music.ondelo.data.model.BrowseItem
import com.music.ondelo.data.model.BrowseType
import com.music.ondelo.data.model.SearchFilter
import com.music.ondelo.data.model.ShelfItem
import com.music.ondelo.data.model.Song
import com.music.ondelo.data.model.UiState
import com.music.ondelo.desktop.AppState
import com.music.ondelo.desktop.SearchOverview
import com.music.ondelo.desktop.leadArtist
import com.music.ondelo.ui.components.contextClick
import com.music.ondelo.ui.icons.BitChordIcons

private const val ROWS = 3

/** Everything a search found, kind by kind under the best match. A heading opens that kind's full list. */
internal fun LazyListScope.overview(app: AppState) {
    when (val state = app.overview) {
        null, is UiState.Loading -> item { LoadingState() }
        is UiState.Error -> item { ErrorState(app, state, PaddingValues(), again = { app.search() }) }
        is UiState.Success -> {
            val found = state.data
            if (found.isEmpty) {
                item { MessageState(Icons.Rounded.Search, "No Results for “${app.query}”") }
                return
            }
            val top = found.top
            if (top != null) {
                item(key = "top") { TopMatch(app, top, found.topSongs) }
            } else if (found.songs.isNotEmpty()) {
                item(key = "top") { TopSong(app, found.songs) }
            }
            shelf(app, "Artists", found.artists.map(BrowseItem::card), SearchFilter.ARTISTS, circles = true)
            shelf(app, "Albums", found.albums.map(BrowseItem::card), SearchFilter.ALBUMS)
            if (top != null && found.songs.isNotEmpty()) {
                item(key = "songs") {
                    Column(Modifier.padding(bottom = 20.dp)) {
                        SectionTitle("Songs") { app.search(by = SearchFilter.SONGS) }
                        SongGrid(app, found.songs, Modifier.padding(horizontal = Gutter - 8.dp), useRadio = true)
                    }
                }
            }
            shelf(app, "Playlists", found.playlists.map(BrowseItem::card), SearchFilter.PLAYLISTS)
            shelf(app, "Music Videos", found.videos.map { ShelfItem(it.title, it.leadArtist, it.thumbnailUrl, it.videoId, null, isVideo = true) }, SearchFilter.VIDEOS, wide = true)
        }
    }
}

private fun LazyListScope.shelf(app: AppState, title: String, items: List<ShelfItem>, kind: SearchFilter, circles: Boolean = false, wide: Boolean = false) {
    if (items.isEmpty()) return
    item(key = title) {
        CardShelf(title, items, circles, wide, onOpen = { app.search(by = kind) }, onMenu = { songMenu(app, it) }, onClick = app::open)
    }
}

private val BrowseItem.card: ShelfItem
    // Under a heading that says Artists, "Artist" again says nothing.
    get() = ShelfItem(title, if (type == BrowseType.ARTIST) "" else subtitle.substringAfter(" • "), thumbnailUrl, null, browseId)

/** The artist or album that was typed, ready to play, over its own songs. */
@Composable
private fun TopMatch(app: AppState, top: BrowseItem, songs: List<Song>) {
    TopCard(
        app, top.title, null, top.thumbnailUrl, circle = top.type == BrowseType.ARTIST, queue = songs, listed = songs,
        onOpen = { app.open(app.browsePage(top.browseId, top.title, top.subtitle, top.thumbnailUrl)) },
    ) {
        IconAction(Icons.Rounded.Shuffle, "Shuffle", size = 18.dp) { app.playShuffled(songs) }
    }
}

/** The song that fits best, over the others that match. */
@Composable
private fun TopSong(app: AppState, songs: List<Song>) {
    val best = songs.first()
    TopCard(
        app, best.title, listOfNotNull(best.leadArtist, best.albumName).distinct().joinToString(" • "), best.thumbnailUrl, circle = false,
        queue = songs, listed = songs.drop(1), onOpen = { app.startRadio(best) }, onMenu = { app.songMenu = best },
        onPlay = { app.startRadio(best) }, useRadio = true,
    ) {
        val liked = app.isLiked(best)
        IconAction(if (liked) BitChordIcons.Check else BitChordIcons.Plus, if (liked) "Remove From Liked" else "Like", size = 18.dp) { app.toggleLike(best) }
        IconAction(Icons.Rounded.MoreHoriz, "More", size = 18.dp) { app.songMenu = best }
        if (songs.size > 1) PillButton("See All") { app.search(by = SearchFilter.SONGS) }
    }
}

/** [listed] is what shows under the heading; Play starts [queue]. */
@Composable
private fun TopCard(
    app: AppState,
    title: String,
    detail: String?,
    cover: String?,
    circle: Boolean,
    queue: List<Song>,
    listed: List<Song>,
    onOpen: () -> Unit,
    onMenu: (() -> Unit)? = null,
    onPlay: () -> Unit = { app.play(queue) },
    useRadio: Boolean = false,
    buttons: @Composable () -> Unit,
) {
    Column(Modifier.fillMaxWidth().padding(start = Gutter, end = Gutter, top = 4.dp, bottom = 20.dp).clip(RoundedCornerShape(14.dp)).background(ink(0.07f)).padding(8.dp)) {
        Row(Modifier.padding(start = 8.dp, end = 4.dp, top = 4.dp, bottom = 8.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Row(
                Modifier.weight(1f).contextClick(onMenu).clickable(remember { MutableInteractionSource() }, indication = null, onClick = onOpen),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Cover(cover, Modifier.size(if (detail == null) 48.dp else 60.dp), pixels = 200, circle = circle)
                Column {
                    Text(title, style = MaterialTheme.typography.titleLarge, color = Color.White, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    if (detail != null) Text(detail, style = MaterialTheme.typography.bodyMedium, color = ink(0.6f), maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
            }
            PillButton("Play", icon = Icons.Rounded.PlayArrow, primary = true, onClick = onPlay)
            buttons()
        }
        SongGrid(app, listed, queue = queue, useRadio = useRadio)
    }
}

/** As many columns as fit, read across. */
@Composable
private fun SongGrid(app: AppState, songs: List<Song>, modifier: Modifier = Modifier, queue: List<Song> = songs, useRadio: Boolean = false) {
    BoxWithConstraints(modifier.fillMaxWidth()) {
        val columns = (maxWidth / 340.dp).toInt().coerceIn(1, 4)
        Column {
            songs.take(columns * ROWS).chunked(columns).forEach { line ->
                Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    line.forEach { song ->
                        SongTile(app, song, Modifier.weight(1f)) {
                            if (useRadio) app.startRadio(song) else app.play(queue, queue.indexOf(song))
                        }
                    }
                    repeat(columns - line.size) { Spacer(Modifier.weight(1f)) }
                }
            }
        }
    }
}

/** A song with its length, download, like and menu in view. */
@Composable
private fun SongTile(app: AppState, song: Song, modifier: Modifier, onClick: () -> Unit) {
    val playing by app.player.currentSong.collectAsState()
    val downloads by app.store.downloads.collectAsState()
    val downloading by app.store.downloadingIds.collectAsState()
    val interaction = remember { MutableInteractionSource() }
    val hovered by interaction.collectIsHoveredAsState()
    val menu = { app.songMenu = song }
    Row(
        modifier
            .clip(RoundedCornerShape(8.dp))
            .background(ink(if (playing?.videoId == song.videoId) 0.12f else if (hovered) 0.06f else 0f))
            .contextClick(menu)
            .hoverable(interaction)
            .clickable(interactionSource = interaction, indication = null, onClick = onClick)
            .padding(start = 8.dp, top = 6.dp, bottom = 6.dp, end = 2.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Cover(song.thumbnailUrl, Modifier.size(40.dp), pixels = 120, corner = 6.dp)
        Column(Modifier.weight(1f).padding(horizontal = 12.dp)) {
            Text(song.title, style = MaterialTheme.typography.titleSmall, color = Color.White, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(listOfNotNull(song.leadArtist, song.albumName).distinct().joinToString(" • "), style = MaterialTheme.typography.bodySmall, color = ink(0.6f), maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        song.durationText?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = ink(0.5f), modifier = Modifier.padding(end = 4.dp)) }
        val saved = downloads.any { it.videoId == song.videoId }
        val busy = song.videoId in downloading
        IconAction(if (saved) Icons.Rounded.Check else Icons.Rounded.FileDownload, if (saved) "Downloaded" else if (busy) "Downloading…" else "Download", size = 16.dp, enabled = !saved && !busy) { app.download(song) }
        val liked = app.isLiked(song)
        IconAction(if (liked) BitChordIcons.Check else BitChordIcons.Plus, if (liked) "Remove From Liked" else "Like", size = 16.dp) { app.toggleLike(song) }
        IconAction(Icons.Rounded.MoreHoriz, "More", size = 17.dp, onClick = menu)
    }
}
