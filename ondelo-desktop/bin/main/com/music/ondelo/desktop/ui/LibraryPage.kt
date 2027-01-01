package com.music.ondelo.desktop.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.hoverable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsHoveredAsState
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
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.Dns
import androidx.compose.material.icons.rounded.FileDownload
import androidx.compose.material.icons.rounded.History
import androidx.compose.material.icons.rounded.Storage
import androidx.compose.material3.Icon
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
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.unit.dp
import com.music.ondelo.data.model.ShelfItem
import com.music.ondelo.data.model.UiState
import com.music.ondelo.desktop.AppState
import com.music.ondelo.desktop.Page
import com.music.ondelo.ui.icons.BitChordIcons

/** Everything that's yours: the lists, your playlists, and what the account holds. */
@Composable
internal fun LibraryPage(app: AppState, padding: PaddingValues) {
    val playlists by app.store.playlists.collectAsState()
    val downloads by app.store.downloads.collectAsState()
    val vault by app.store.vaultSongs.collectAsState()
    val files by app.store.localSongs.collectAsState()
    val account = (app.library as? UiState.Success)?.data
    val list = rememberLazyListState()
    LazyColumn(Modifier.fillMaxSize().smoothWheelScroll(list), state = list, contentPadding = padding) {
        item(key = "lists") {
            Column(Modifier.padding(horizontal = Gutter)) {
                ListRow("Liked Songs", BitChordIcons.Check, app.liked.size) { app.open(Page.Liked) }
                ListRow("Downloads", Icons.Rounded.FileDownload, downloads.size) { app.open(Page.Downloads) }
                ListRow("Offline Vault", Icons.Rounded.Storage, vault.size) { app.open(Page.Vault) }
                ListRow("History", Icons.Rounded.History) { app.open(Page.History) }
                ListRow("Local Files", Icons.Rounded.Dns, files.size) { app.open(Page.Sources) }
            }
            Spacer(Modifier.height(20.dp))
        }
        item(key = "playlists") {
            if (playlists.isEmpty()) {
                Column(Modifier.padding(bottom = 20.dp)) {
                    SectionTitle("Playlists")
                    PillButton("New Playlist", Modifier.padding(horizontal = Gutter), Icons.Rounded.Add) { app.namingPlaylist = true }
                }
            } else {
                val cards = playlists.map { ShelfItem(it.name, countOf(it.songs.size), it.songs.firstOrNull()?.thumbnailUrl, null, it.id) }
                CardShelf("Playlists", cards) { card -> card.browseId?.let { app.open(Page.Playlist(it)) } }
            }
        }
        when (val state = app.library) {
            is UiState.Loading -> item { LoadingState() }
            is UiState.Error -> item { ErrorState(app, state, PaddingValues(), again = app::loadLibrary) }
            else -> Unit
        }
        itemsIndexed(account?.shelves.orEmpty(), key = { index, shelf -> "$index:${shelf.title}" }) { _, shelf ->
            CardShelf(shelf.title, shelf.items, onMenu = { songMenu(app, it) }, onClick = app::open)
        }
    }
}

@Composable
private fun ListRow(label: String, icon: ImageVector, count: Int = 0, onClick: () -> Unit) {
    val interaction = remember { MutableInteractionSource() }
    val hovered by interaction.collectIsHoveredAsState()
    Row(
        Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(8.dp))
            .background(ink(if (hovered) 0.08f else 0f))
            .hoverable(interaction)
            .clickable(interactionSource = interaction, indication = null, onClick = onClick)
            .padding(horizontal = 10.dp, vertical = 11.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        Icon(icon, contentDescription = null, tint = Color.White, modifier = Modifier.size(20.dp))
        Text(label, style = MaterialTheme.typography.bodyLarge, color = Color.White, modifier = Modifier.weight(1f))
        if (count > 0) Text("$count", style = MaterialTheme.typography.bodyMedium, color = ink(0.55f))
        Icon(Icons.AutoMirrored.Rounded.KeyboardArrowRight, contentDescription = null, tint = ink(0.42f), modifier = Modifier.size(20.dp))
    }
}
