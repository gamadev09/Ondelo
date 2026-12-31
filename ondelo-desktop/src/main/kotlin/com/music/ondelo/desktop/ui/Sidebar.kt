package com.music.ondelo.desktop.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.hoverable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsHoveredAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.Logout
import androidx.compose.material.icons.automirrored.rounded.ViewSidebar
import androidx.compose.material.icons.rounded.AccountCircle
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.Dns
import androidx.compose.material.icons.rounded.FileDownload
import androidx.compose.material.icons.rounded.Storage
import androidx.compose.material.icons.rounded.GridView
import androidx.compose.material.icons.rounded.History
import androidx.compose.material.icons.rounded.Home
import androidx.compose.material.icons.rounded.LibraryMusic
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material.icons.rounded.Settings
import androidx.compose.material.icons.rounded.SwitchAccount
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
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
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntRect
import androidx.compose.ui.unit.dp
import kotlin.math.roundToInt
import com.music.ondelo.desktop.AppState
import com.music.ondelo.desktop.LocalPlaylist
import com.music.ondelo.desktop.Page
import com.music.ondelo.ui.icons.BitChordIcons

@Composable
internal fun Sidebar(app: AppState) {
    val playlists by app.store.playlists.collectAsState()
    val s = DesktopI18n.current
    Column(
        Modifier
            .width(228.dp)
            .fillMaxHeight()
            .background(Color(0xFF19191B))
            .padding(horizontal = 4.dp, vertical = 8.dp),
    ) {
        DragArea(Modifier.fillMaxWidth().height(48.dp)) {
            if (!LocalChrome.current.macOs) {
                Text("Ondelo", style = MaterialTheme.typography.titleMedium, color = Color.White, modifier = Modifier.align(Alignment.CenterStart).padding(start = 18.dp))
            }
            IconAction(Icons.AutoMirrored.Rounded.ViewSidebar, s.hideSidebar, Modifier.align(Alignment.CenterEnd).padding(end = 8.dp), size = 18.dp) {
                app.sidebarShown = false
            }
        }
        val sidebarList = rememberLazyListState()
        LazyColumn(Modifier.weight(1f).padding(horizontal = 8.dp).smoothWheelScroll(sidebarList), state = sidebarList, verticalArrangement = Arrangement.spacedBy(1.dp)) {
            item { PageEntry(app, s.home, Icons.Rounded.Home, Page.Home) }
            item { PageEntry(app, s.explore, Icons.Rounded.GridView, Page.Explore) }
            item { PageEntry(app, s.search, Icons.Rounded.Search, Page.Search) }

            item { Caption(s.library) }
            item { PageEntry(app, s.overview, Icons.Rounded.LibraryMusic, Page.Library) }
            item { PageEntry(app, s.likedSongs, BitChordIcons.Check, Page.Liked) }
            item { PageEntry(app, s.downloads, Icons.Rounded.FileDownload, Page.Downloads) }
            item { PageEntry(app, "Offline Vault", Icons.Rounded.Storage, Page.Vault) }
            item { PageEntry(app, s.history, Icons.Rounded.History, Page.History) }
            item { PageEntry(app, s.localFiles, Icons.Rounded.Dns, Page.Sources) }

            item { Caption(s.playlists) }
            item { Entry(s.newPlaylistEllipsis, selected = false, icon = { EntryIcon(Icons.Rounded.Add, it) }) { app.namingPlaylist = true } }
            items(playlists, key = LocalPlaylist::id) { playlist ->
                val page = Page.Playlist(playlist.id)
                Entry(playlist.name, app.page == page, icon = { Cover(playlist.songs.firstOrNull()?.thumbnailUrl, Modifier.size(20.dp), 80, 4.dp) }) { app.open(page) }
            }
            items(app.accountPlaylists, key = { "account:${it.browseId}" }) { item ->
                val id = item.browseId ?: return@items
                val selected = (app.page as? Page.Collection)?.id == id
                Entry(item.title, selected, icon = { Cover(item.thumbnailUrl, Modifier.size(20.dp), 80, 4.dp) }) { app.open(item) }
            }
            item { Spacer(Modifier.height(8.dp)) }
        }
        AccountRow(app)
    }
}

@Composable
private fun Caption(text: String) {
    Text(text, style = MaterialTheme.typography.labelSmall, color = ink(0.5f), modifier = Modifier.padding(start = 10.dp, top = 16.dp, bottom = 5.dp))
}

@Composable
private fun PageEntry(app: AppState, label: String, icon: ImageVector, page: Page) =
    Entry(label, app.page == page, icon = { EntryIcon(icon, it) }) { app.open(page) }

@Composable
private fun EntryIcon(icon: ImageVector, tint: Color) {
    Icon(icon, contentDescription = null, tint = tint, modifier = Modifier.padding(1.dp).size(18.dp))
}

/** The chosen row is white, with black on it. */
@Composable
private fun Entry(label: String, selected: Boolean, icon: @Composable (Color) -> Unit, onClick: () -> Unit) {
    val interaction = remember { MutableInteractionSource() }
    val hovered by interaction.collectIsHoveredAsState()
    val content = if (selected) Color.Black else Color.White
    Row(
        Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(8.dp))
            .background(if (selected) Color.White else ink(if (hovered) 0.08f else 0f))
            .hoverable(interaction)
            .clickable(interactionSource = interaction, indication = null, onClick = onClick)
            .padding(horizontal = 10.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        icon(content)
        Text(label, style = MaterialTheme.typography.bodyMedium, color = content, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

/** Your account at the foot of the sidebar, or the way to connect one. */
@Composable
private fun AccountRow(app: AppState) {
    val account by app.auth.account.collectAsState()
    val expired by app.auth.expired.collectAsState()
    val s = DesktopI18n.current
    var menu by remember { mutableStateOf(false) }
    var anchorBounds by remember { mutableStateOf(IntRect.Zero) }
    Box(
        Modifier
            .padding(8.dp)
            .onGloballyPositioned { coords ->
                val r = coords.boundsInRoot()
                anchorBounds = IntRect(r.left.roundToInt(), r.top.roundToInt(), r.right.roundToInt(), r.bottom.roundToInt())
            },
    ) {
        if (app.signedIn) {
            Entry(account?.name ?: s.signedIn, selected = false, icon = { Cover(account?.thumbnailUrl, Modifier.size(24.dp), 80, circle = true) }) { menu = true }
        } else if (expired) {
            val label = account?.let { "${it.name}: Log In Again" } ?: "Log In Again"
            Entry(label, selected = false, icon = { tint -> account?.thumbnailUrl?.let { Cover(it, Modifier.size(24.dp), 80, circle = true) } ?: EntryIcon(Icons.Rounded.AccountCircle, tint) }, onClick = app::startSignIn)
        } else {
            Entry(s.signIn, selected = false, icon = { EntryIcon(Icons.Rounded.AccountCircle, it) }, onClick = app::startSignIn)
        }
        GlassMenu(menu, onDismiss = { menu = false }, anchorBounds = anchorBounds, width = 220.dp) {
            account?.email?.takeIf { it.isNotBlank() }?.let { MenuCaption(it) }
            MenuRow(s.settings, Icons.Rounded.Settings) { menu = false; app.settingsOpen = true }
            MenuDivider()
            MenuRow("Switch Account…", Icons.Rounded.SwitchAccount) { menu = false; app.startSignIn() }
            MenuRow(s.signOut, Icons.AutoMirrored.Rounded.Logout) { menu = false; app.auth.signOut() }
        }
    }
}
