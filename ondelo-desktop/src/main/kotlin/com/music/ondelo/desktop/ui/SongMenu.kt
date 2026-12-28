package com.music.ondelo.desktop.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.PlaylistAdd
import androidx.compose.material.icons.automirrored.outlined.PlaylistPlay
import androidx.compose.material.icons.automirrored.outlined.QueueMusic
import androidx.compose.material.icons.outlined.Album
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.FileDownload
import androidx.compose.material.icons.outlined.Info
import androidx.compose.material.icons.outlined.Link
import com.music.ondelo.ui.icons.BitChordIcons
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.round
import com.music.ondelo.data.model.Song
import com.music.ondelo.desktop.AppState
import com.music.ondelo.desktop.isLocalFile
import com.music.ondelo.desktop.leadArtist
import dev.chrisbanes.haze.HazeState

/** A song's actions, opened where the pointer was. */
@Composable
internal fun SongMenu(app: AppState, hazeState: HazeState? = LocalGlassSource.current, pointer: () -> Offset) {
    val song = app.songMenu ?: return
    val at: IntOffset = remember(song) { pointer().round() }
    SongMenuOverlay(app = app, song = song, anchor = at, hazeState = hazeState) { app.songMenu = null }
}

/** In-window glassmorphic song overflow menu with uniform outlined icons. */
@Composable
internal fun SongMenuOverlay(
    app: AppState,
    song: Song,
    anchor: IntOffset,
    hazeState: HazeState? = LocalGlassSource.current,
    anchorTop: Int = anchor.y,
    anchorBottom: Int = anchor.y,
    onDismiss: () -> Unit,
) {
    val downloads by app.store.downloads.collectAsState()
    val downloading by app.store.downloadingIds.collectAsState()
    val online = !song.isLocalFile

    @Composable
    fun Action(label: String, icon: ImageVector, enabled: Boolean = true, action: () -> Unit) =
        MenuRow(label, icon, enabled = enabled) { onDismiss(); action() }

    GlassMenuOverlay(
        anchor = anchor,
        onDismiss = onDismiss,
        hazeState = hazeState,
        anchorTop = anchorTop,
        anchorBottom = anchorBottom,
    ) {
        Action("Play Next", Icons.AutoMirrored.Outlined.PlaylistPlay) { app.player.playNext(song) }
        Action("Add to Queue", Icons.AutoMirrored.Outlined.QueueMusic) { app.player.appendToQueue(listOf(song)) }
        MenuDivider()
        val liked = app.isLiked(song)
        Action(if (liked) "Remove From Liked" else "Like", if (liked) BitChordIcons.Check else BitChordIcons.Plus) { app.toggleLike(song) }
        Action("Add to Playlist…", Icons.AutoMirrored.Outlined.PlaylistAdd) { app.addingToPlaylist = song }
        if (online) {
            when {
                downloads.any { it.videoId == song.videoId } -> Action("Remove Download", Icons.Outlined.Delete) { app.store.deleteDownload(song.videoId) }
                song.videoId in downloading -> Action("Downloading…", Icons.Outlined.FileDownload, enabled = false) {}
                else -> Action("Download", Icons.Outlined.FileDownload) { app.download(song) }
            }
            MenuDivider()
            Action("Go to Artist", BitChordIcons.Artist) { app.openArtist(song) }
            Action("Go to Album", Icons.Outlined.Album) { app.openAlbum(song) }
            Action("Copy Link", Icons.Outlined.Link) { app.copyLink(song) }
        }
        MenuDivider()
        Action("Song Info", Icons.Outlined.Info) { app.songInfo = song }
    }
}

@Composable
internal fun SongInfoDialog(app: AppState, song: Song) {
    val playing by app.player.currentSong.collectAsState()
    val quality by app.player.audioQualityLabel.collectAsState()
    Panel("Song Info", onDismiss = { app.songInfo = null }) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
            Cover(song.thumbnailUrl, Modifier.size(64.dp), pixels = 200)
            Column {
                Text(song.title, style = MaterialTheme.typography.titleMedium, color = Color.White)
                Text(song.leadArtist, style = MaterialTheme.typography.bodyMedium, color = ink(0.65f))
            }
        }
        song.albumName?.let { Fact("Album", it) }
        song.durationText?.let { Fact("Length", it) }
        if (playing?.videoId == song.videoId) quality?.let { Fact("Playing as", it) }
        Fact(if (song.isLocalFile) "File" else "YouTube id", song.videoId.removePrefix("local:"))
    }
}

@Composable
private fun Fact(name: String, value: String) {
    Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        Text(name, style = MaterialTheme.typography.bodyMedium, color = ink(0.55f), modifier = Modifier.width(90.dp))
        Text(value, style = MaterialTheme.typography.bodyMedium, color = Color.White)
    }
}
