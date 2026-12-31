package com.music.ondelo.desktop.ui

import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.hoverable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsHoveredAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Shuffle
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.coerceAtMost
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.min
import androidx.compose.ui.unit.sp
import coil3.compose.AsyncImage
import com.music.ondelo.data.model.ArtistPage
import com.music.ondelo.data.model.Song
import com.music.ondelo.data.model.UiState
import com.music.ondelo.desktop.AppState
import com.music.ondelo.desktop.ArtistArt
import com.music.ondelo.desktop.DesktopArtistArt
import com.music.ondelo.desktop.Page
import com.music.ondelo.desktop.rememberClipFrame
import com.music.ondelo.ui.components.ShelfRow

/** A banner across the page with the name over its foot, then their songs and records. */
@Composable
internal fun ArtistPage(app: AppState, page: Page.Artist, padding: PaddingValues) {
    val state = app.artists[page.id]
    if (state is UiState.Error) return ErrorState(app, state, padding, again = { app.load(page, again = true) })
    val artist = (state as? UiState.Success)?.data
    val name = artist?.name?.takeIf { it.isNotBlank() } ?: page.name
    var art by remember(page.id) { mutableStateOf<ArtistArt?>(null) }
    LaunchedEffect(page.id, artist) { if (artist != null) art = DesktopArtistArt.of(page.id, name, artist) }

    val list = rememberLazyListState()
    val bannerInView by remember { derivedStateOf { list.firstVisibleItemIndex == 0 } }
    LazyColumn(Modifier.fillMaxSize().smoothWheelScroll(list), list, contentPadding = PaddingValues(bottom = padding.calculateBottomPadding())) {
        item(key = "banner") { Banner(app, name, artist, artist?.thumbnailUrl ?: page.thumbnailUrl, art, moving = bannerInView && !app.fullPlayer) }
        if (artist == null) {
            item { LoadingState() }
            return@LazyColumn
        }
        artist.description?.takeIf { it.isNotBlank() }?.let { item(key = "about") { About(it) } }
        if (artist.songs.isNotEmpty()) item(key = "songs") { TopSongs(app, name, artist) }
        itemsIndexed(artist.sections, key = { index, shelf -> "$index:${shelf.title}" }) { _, shelf ->
            val people = shelf.items.isNotEmpty() && shelf.items.all { it.browseId?.startsWith("UC") == true }
            CardShelf(shelf.title, shelf.items, circles = people, onMenu = { songMenu(app, it) }, onClick = app::open)
        }
    }
}

@Composable
private fun Banner(app: AppState, name: String, artist: ArtistPage?, still: String?, art: ArtistArt?, moving: Boolean) {
    Box(Modifier.fillMaxWidth().height(420.dp).background(Color(0xFF1A1A1C))) {
        val crop = Modifier.fillMaxSize()
        // From the top: cropped evenly, a tall photo loses the top of the head.
        AsyncImage(artworkUrl(still, 1600), contentDescription = null, contentScale = ContentScale.Crop, alignment = Alignment.TopCenter, modifier = crop.reflectToSidebarEdge(artworkUrl(still, 64)))
        art?.photo?.let { AsyncImage(it, contentDescription = null, contentScale = ContentScale.Crop, alignment = Alignment.TopCenter, modifier = crop) }
        rememberClipFrame(art?.video, 1280, 720, moving)?.let { Image(it, contentDescription = null, contentScale = ContentScale.Crop, alignment = Alignment.TopCenter, modifier = crop) }
        Box(crop.background(Brush.verticalGradient(0f to Color(0x33000000), 0.45f to Color.Transparent, 1f to PageBackground)))
        Column(Modifier.align(Alignment.BottomStart).padding(24.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            val logo = art?.logo
            if (logo != null) {
                AsyncImage(logo, contentDescription = name, modifier = Modifier.width(min(380.dp, 150.dp * art.logoAspect)).aspectRatio(art.logoAspect))
            } else {
                Text(name, style = MaterialTheme.typography.displayLarge.copy(fontSize = 52.sp, lineHeight = 58.sp, letterSpacing = (-1).sp), color = Color.White, maxLines = 2, overflow = TextOverflow.Ellipsis)
            }
            artist?.let { it.monthlyListenerCount ?: it.subscriberCountText }?.takeIf { it.isNotBlank() }?.let { Text(it.withUnit(artist), style = MaterialTheme.typography.bodyMedium, color = ink(0.75f)) }
            val songs = artist?.songs.orEmpty()
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                PlayPill(enabled = songs.isNotEmpty()) { app.play(songs) }
                GlassDisc("Shuffle", Icons.Rounded.Shuffle, enabled = songs.isNotEmpty()) { app.playShuffled(songs) }
            }
        }
    }
}

/** YouTube sends either a bare number or the number with its unit. */
private fun String.withUnit(artist: ArtistPage): String =
    if (any(Char::isWhitespace)) this else if (this == artist.monthlyListenerCount) "$this monthly listeners" else "$this subscribers"

@Composable
private fun About(text: String) {
    var expanded by remember { mutableStateOf(false) }
    val interaction = remember { MutableInteractionSource() }
    val hovered by interaction.collectIsHoveredAsState()
    Column(
        Modifier
            .fillMaxWidth()
            .padding(horizontal = Gutter, vertical = 8.dp)
            .clip(RoundedCornerShape(14.dp))
            .background(ink(if (hovered) 0.11f else 0.07f))
            .hoverable(interaction)
            .clickable(interactionSource = interaction, indication = null) { expanded = !expanded }
            .padding(14.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Text("About", style = MaterialTheme.typography.titleSmall, color = Color.White)
        Text(text, style = MaterialTheme.typography.bodyMedium, color = ink(0.68f), maxLines = if (expanded) Int.MAX_VALUE else 3, overflow = TextOverflow.Ellipsis)
    }
}

/** Columns of four, side by side. */
@Composable
private fun TopSongs(app: AppState, name: String, artist: ArtistPage) {
    val playing by app.player.currentSong.collectAsState()
    val columns = remember(artist.songs) { artist.songs.take(20).withIndex().chunked(4) }
    Column(Modifier.padding(top = 8.dp, bottom = 20.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            SectionTitle("Top Songs", Modifier.weight(1f))
            artist.moreSongsBrowseId?.let { more ->
                PillButton("See All", Modifier.padding(end = Gutter)) { app.open(Page.Collection(more, "$name: Songs", "", artist.thumbnailUrl)) }
            }
        }
        BoxWithConstraints {
            val width = (maxWidth - 52.dp).coerceAtMost(420.dp)
            ShelfRow(contentPadding = PaddingValues(horizontal = Gutter - 8.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                itemsIndexed(columns, key = { index, _ -> index }) { _, column ->
                    Column(Modifier.width(width)) {
                        column.forEach { (index, song: Song) ->
                            SongRow(song, playing?.videoId == song.videoId, onClick = { app.play(artist.songs, index) }, onMenu = { app.songMenu = song })
                        }
                    }
                }
            }
        }
    }
}
