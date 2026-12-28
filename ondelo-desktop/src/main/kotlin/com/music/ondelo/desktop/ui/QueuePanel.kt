package com.music.ondelo.desktop.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.hoverable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsHoveredAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.AllInclusive
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.KeyboardArrowDown
import androidx.compose.material.icons.rounded.KeyboardArrowUp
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
import androidx.compose.ui.unit.dp
import com.music.ondelo.desktop.AppState
import com.music.ondelo.data.model.Song

/** What's still to come: the songs you queued, then Autoplay's. */
@Composable
internal fun QueuePanel(app: AppState, modifier: Modifier = Modifier) {
    val queue by app.player.queue.collectAsState()
    val current by app.player.queueIndex.collectAsState()
    val upNext = queue.withIndex().drop(current + 1)
    val (autoplay, queued) = upNext.partition { it.value.fromAutoplay }
    LazyColumn(modifier) {
        item {
            Row(Modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(if (upNext.isEmpty()) "Nothing queued" else countOf(upNext.size), style = MaterialTheme.typography.bodyMedium, color = ink(0.6f))
                Spacer(Modifier.weight(1f))
                if (upNext.isNotEmpty()) PillButton("Clear", onClick = app.player::clearUpNext)
            }
        }
        rows(app, queue, queued)
        item {
            val interaction = remember { MutableInteractionSource() }
            val hovered by interaction.collectIsHoveredAsState()
            Row(
                Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(8.dp))
                    .background(ink(if (hovered) 0.07f else 0f))
                    .hoverable(interaction)
                    .clickable(interactionSource = interaction, indication = null, onClick = app::toggleAutoplay)
                    .padding(horizontal = 8.dp, vertical = 12.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(14.dp),
            ) {
                val on = ink(if (app.autoplay) 1f else 0.4f)
                Icon(Icons.Rounded.AllInclusive, contentDescription = null, tint = on, modifier = Modifier.size(22.dp))
                Column(Modifier.weight(1f)) {
                    Text("Autoplay", style = MaterialTheme.typography.titleMedium, color = on)
                    Text("Similar music, selected to play next", style = MaterialTheme.typography.bodySmall, color = ink(0.6f))
                }
                Text(if (app.autoplay) "On" else "Off", style = MaterialTheme.typography.labelLarge, color = on)
            }
        }
        rows(app, queue, autoplay)
    }
}

private fun LazyListScope.rows(app: AppState, queue: List<Song>, part: List<IndexedValue<Song>>) {
    itemsIndexed(part, key = { _, entry -> "${entry.index}:${entry.value.videoId}" }) { place, (index, song) ->
        SongRow(song, playing = false, onClick = { app.play(queue, index) }, onMenu = { app.songMenu = song }, onHover = {
            IconAction(Icons.Rounded.KeyboardArrowUp, "Move Up", size = 17.dp, enabled = place > 0) { app.player.moveInQueue(index, index - 1) }
            IconAction(Icons.Rounded.KeyboardArrowDown, "Move Down", size = 17.dp, enabled = place < part.lastIndex) { app.player.moveInQueue(index, index + 1) }
            IconAction(Icons.Rounded.Close, "Remove", size = 15.dp) { app.player.removeFromQueue(index) }
        })
    }
}
