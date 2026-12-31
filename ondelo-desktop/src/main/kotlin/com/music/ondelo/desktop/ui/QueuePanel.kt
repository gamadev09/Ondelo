package com.music.ondelo.desktop.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.hoverable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsHoveredAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.CircleShape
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
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.unit.dp
import com.music.ondelo.data.model.Song
import com.music.ondelo.desktop.AppState

/** What's still to come: the songs you queued, then Autoplay's. */
@Composable
internal fun QueuePanel(app: AppState, modifier: Modifier = Modifier, showHeader: Boolean = false) {
    val queue by app.player.queue.collectAsState()
    val current by app.player.queueIndex.collectAsState()
    val upNext = queue.withIndex().drop(current + 1)
    val (autoplay, queued) = upNext.partition { it.value.fromAutoplay }

    Column(modifier) {
        Row(
            Modifier
                .fillMaxWidth()
                .padding(horizontal = 8.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            Column(if (showHeader) Modifier else Modifier.weight(1f)) {
                if (showHeader) {
                    Text("Queue", style = MaterialTheme.typography.headlineMedium, color = Color.White)
                }
                Text(
                    if (upNext.isEmpty()) "Nothing queued" else countOf(upNext.size),
                    style = MaterialTheme.typography.bodyMedium,
                    color = ink(0.76f),
                )
            }
            if (upNext.isNotEmpty()) {
                val clearInteraction = remember { MutableInteractionSource() }
                val clearHovered by clearInteraction.collectIsHoveredAsState()
                Box(
                    Modifier
                        .clip(CircleShape)
                        .background(Color.White.copy(alpha = if (clearHovered) 0.22f else 0.12f))
                        .border(1.dp, Color.White.copy(alpha = if (clearHovered) 0.30f else 0.18f), CircleShape)
                        .hoverable(clearInteraction)
                        .clickable(interactionSource = clearInteraction, indication = null, onClick = app.player::clearUpNext)
                        .padding(horizontal = 16.dp, vertical = 7.dp),
                ) {
                    Text("Clear", style = MaterialTheme.typography.labelLarge, color = Color.White)
                }
            }
        }

        // Smooth top and bottom edge fade so tracks never hard-clip at the list boundary.
        val queueList = rememberLazyListState()
        LazyColumn(
            state = queueList,
            modifier = Modifier
                .weight(1f)
                .fillMaxWidth()
                .smoothWheelScroll(queueList)
                .graphicsLayer { compositingStrategy = CompositingStrategy.Offscreen }
                .drawWithContent {
                    drawContent()
                    val edgePx = 28.dp.toPx()
                    val h = size.height.coerceAtLeast(1f)
                    val topStop = (edgePx / h).coerceIn(0.01f, 0.25f)
                    val botStop = (1f - edgePx / h).coerceIn(0.75f, 0.99f)
                    drawRect(
                        brush = Brush.verticalGradient(
                            0f to Color.Transparent,
                            topStop to Color.Black,
                            botStop to Color.Black,
                            1f to Color.Transparent,
                        ),
                        blendMode = BlendMode.DstIn,
                    )
                },
            contentPadding = PaddingValues(top = 8.dp, bottom = 32.dp),
        ) {
            if (queued.isNotEmpty()) {
                item(key = "header:up_next") {
                    Text(
                        "Up Next",
                        style = MaterialTheme.typography.labelMedium,
                        color = ink(0.72f),
                        modifier = Modifier.padding(horizontal = 10.dp, vertical = 6.dp),
                    )
                }
                rows(app, queue, queued)
            }
            item(key = "toggle:autoplay") {
                val interaction = remember { MutableInteractionSource() }
                val hovered by interaction.collectIsHoveredAsState()
                Row(
                    Modifier
                        .fillMaxWidth()
                        .padding(vertical = 4.dp)
                        .clip(RoundedCornerShape(10.dp))
                        .background(Color.White.copy(alpha = if (hovered) 0.14f else 0.06f))
                        .border(1.dp, Color.White.copy(alpha = 0.10f), RoundedCornerShape(10.dp))
                        .hoverable(interaction)
                        .clickable(interactionSource = interaction, indication = null, onClick = app::toggleAutoplay)
                        .padding(horizontal = 12.dp, vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(14.dp),
                ) {
                    val on = ink(if (app.autoplay) 1f else 0.5f)
                    Icon(Icons.Rounded.AllInclusive, contentDescription = null, tint = on, modifier = Modifier.size(20.dp))
                    Column(Modifier.weight(1f)) {
                        Text("Autoplay", style = MaterialTheme.typography.titleSmall, color = on)
                        Text("Similar music, selected to play next", style = MaterialTheme.typography.bodySmall, color = ink(0.72f))
                    }
                    Text(if (app.autoplay) "On" else "Off", style = MaterialTheme.typography.labelLarge, color = on)
                }
            }
            rows(app, queue, autoplay)
        }
    }
}

private fun LazyListScope.rows(app: AppState, queue: List<Song>, part: List<IndexedValue<Song>>) {
    itemsIndexed(part, key = { _, entry -> "${entry.index}:${entry.value.videoId}" }) { place, (index, song) ->
        Column {
            SongRow(song, playing = false, onClick = { app.play(queue, index) }, onMenu = { app.songMenu = song }, onHover = {
                IconAction(Icons.Rounded.KeyboardArrowUp, "Move Up", size = 17.dp, enabled = place > 0) { app.player.moveInQueue(index, index - 1) }
                IconAction(Icons.Rounded.KeyboardArrowDown, "Move Down", size = 17.dp, enabled = place < part.lastIndex) { app.player.moveInQueue(index, index + 1) }
                IconAction(Icons.Rounded.Close, "Remove", size = 15.dp) { app.player.removeFromQueue(index) }
            })
            if (place < part.lastIndex) {
                Spacer(
                    Modifier
                        .fillMaxWidth()
                        .padding(start = 62.dp, end = 12.dp)
                        .height(0.5.dp)
                        .background(ink(0.10f)),
                )
            }
        }
    }
}
