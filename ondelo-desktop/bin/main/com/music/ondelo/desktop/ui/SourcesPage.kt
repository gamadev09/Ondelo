package com.music.ondelo.desktop.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Folder
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.music.ondelo.desktop.AppState
import javax.swing.JFileChooser

/** Local music folders and audio files on this computer. */
@Composable
internal fun SourcesPage(app: AppState, padding: PaddingValues) {
    val folders by app.store.folders.collectAsState()
    val files by app.store.localSongs.collectAsState()
    val playing by app.player.currentSong.collectAsState()

    val sourcesList = rememberLazyListState()
    LazyColumn(Modifier.fillMaxSize().smoothWheelScroll(sourcesList), state = sourcesList, contentPadding = padding) {
        item { SectionTitle("On This Computer") }
        if (folders.isEmpty()) item { Hint("Add a folder to play the music in it.") }
        items(folders, key = { "folder:$it" }) { folder ->
            Card {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    Icon(Icons.Rounded.Folder, contentDescription = null, tint = Color.White, modifier = Modifier.size(20.dp))
                    Text(folder, style = MaterialTheme.typography.bodyMedium, color = Color.White, maxLines = 1, overflow = TextOverflow.StartEllipsis, modifier = Modifier.weight(1f))
                    IconAction(Icons.Rounded.Close, "Remove Folder", size = 16.dp) { app.store.removeFolder(folder) }
                }
            }
        }
        item {
            Row(Modifier.padding(horizontal = Gutter, vertical = 8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                PillButton("Add Folder", icon = Icons.Rounded.Add) { chooseFolder()?.let(app.store::addFolder) }
                if (folders.isNotEmpty()) PillButton("Look Again", icon = Icons.Rounded.Refresh, onClick = app.store::rescanFolders)
            }
        }
        itemsIndexed(files, key = { index, song -> "$index:${song.videoId}" }) { index, song ->
            SongRow(song, playing?.videoId == song.videoId, onClick = { app.play(files, index) }, onMenu = { app.songMenu = song }, modifier = Modifier.padding(horizontal = Gutter - 8.dp))
        }
    }
}

@Composable
internal fun Card(content: @Composable ColumnScope.() -> Unit) {
    Column(
        Modifier.fillMaxWidth().padding(horizontal = Gutter, vertical = 5.dp).clip(RoundedCornerShape(12.dp)).background(ink(0.07f)).padding(horizontal = 14.dp, vertical = 10.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
        content = content,
    )
}

@Composable
internal fun Hint(text: String) {
    Text(text, style = MaterialTheme.typography.bodyMedium, color = ink(0.6f), modifier = Modifier.padding(start = Gutter, end = Gutter, bottom = 8.dp))
}

private fun chooseFolder(): String? = JFileChooser().apply {
    fileSelectionMode = JFileChooser.DIRECTORIES_ONLY
    dialogTitle = "Add Music Folder"
}.takeIf { it.showOpenDialog(null) == JFileChooser.APPROVE_OPTION }?.selectedFile?.absolutePath
