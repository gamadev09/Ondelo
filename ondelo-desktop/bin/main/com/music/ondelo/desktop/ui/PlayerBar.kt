package com.music.ondelo.desktop.ui

import androidx.compose.animation.animateContentSize
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.hoverable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsHoveredAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.VolumeOff
import androidx.compose.material.icons.automirrored.rounded.VolumeUp
import androidx.compose.material.icons.rounded.AllInclusive
import androidx.compose.material.icons.rounded.FastForward
import androidx.compose.material.icons.rounded.FastRewind
import androidx.compose.material.icons.rounded.MoreHoriz
import androidx.compose.material.icons.rounded.Pause
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.Repeat
import androidx.compose.material.icons.rounded.RepeatOne
import androidx.compose.material.icons.rounded.Shuffle
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntRect
import androidx.compose.ui.unit.dp
import kotlin.math.roundToInt
import com.music.ondelo.desktop.AppState
import com.music.ondelo.desktop.Drawer
import com.music.ondelo.desktop.RepeatMode
import com.music.ondelo.desktop.leadArtist
import com.music.ondelo.data.model.Song
import com.music.ondelo.ui.components.contextClick
import com.music.ondelo.ui.icons.BitChordIcons

/** The floating glass player at the foot of the window: the song, the transport in the exact middle, then everything else. */
@Composable
internal fun PlayerBar(app: AppState, modifier: Modifier = Modifier) {
    val song by app.player.currentSong.collectAsState()
    BoxWithConstraints(
        modifier
            .padding(start = 16.dp, end = 16.dp, top = 6.dp, bottom = 14.dp)
            .widthIn(max = 1080.dp)
            .fillMaxWidth()
            .height(66.dp)
            .glass(RoundedCornerShape(22.dp), tint = Color(0x8C101012))
            // Takes the clicks that miss a button, instead of the page behind.
            .clickable(interactionSource = null, indication = null) {},
        contentAlignment = Alignment.Center,
    ) {
        val roomy = maxWidth > 900.dp
        Row(Modifier.padding(start = 10.dp, end = 14.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(16.dp)) {
            Box(Modifier.weight(1f)) { NowPlaying(app, song) }
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                OutputButton(app, size = 19.dp)
                Transport(app, scale = 1f)
                RepeatButton(app, size = 19.dp)
            }
            Row(Modifier.weight(1f), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp, Alignment.End)) {
                song?.let { playing ->
                    IconAction(Icons.Rounded.MoreHoriz, "More") { app.songMenu = playing }
                    val liked = app.isLiked(playing)
                    IconAction(if (liked) BitChordIcons.Check else BitChordIcons.Plus, if (liked) "Remove From Liked" else "Like", size = 18.dp) { app.toggleLike(playing) }
                }
                if (roomy) VolumeSlider(app, Modifier.width(136.dp).padding(end = 6.dp)) else VolumeButton(app)
                IconAction(BitChordIcons.LyricsQuote, "Lyrics", size = 18.dp, active = app.drawer == Drawer.Lyrics) { app.toggle(Drawer.Lyrics) }
                IconAction(BitChordIcons.Queue, "Queue", size = 18.dp, active = app.drawer == Drawer.Queue) { app.toggle(Drawer.Queue) }
            }
        }
    }
}

@Composable
private fun NowPlaying(app: AppState, song: Song?) {
    Row(
        Modifier.widthIn(max = 420.dp).contextClick(song?.let { { app.songMenu = it } }),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Cover(song?.thumbnailUrl, Modifier.size(46.dp).clip(RoundedCornerShape(8.dp)).clickable(enabled = song != null) { app.fullPlayer = true }, pixels = 160)
        if (song == null) {
            Text("Not Playing", style = MaterialTheme.typography.bodyMedium, color = ink(0.6f))
        } else {
            Column(verticalArrangement = Arrangement.spacedBy(1.dp)) {
                Text(
                    buildAnnotatedString {
                        withStyle(SpanStyle(fontWeight = FontWeight.W600)) { append(song.title) }
                        if (song.leadArtist.isNotBlank()) withStyle(SpanStyle(color = ink(0.7f))) { append(" – ${song.leadArtist}") }
                    },
                    style = MaterialTheme.typography.labelLarge.copy(fontWeight = FontWeight.W400),
                    color = Color.White,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                BarScrubber(app)
            }
        }
    }
}

/** Elapsed, the track and the length on one line. */
@Composable
private fun BarScrubber(app: AppState) {
    Scrubber(app) { shown, length, track ->
        val style = MaterialTheme.typography.labelSmall.copy(fontWeight = FontWeight.W500, letterSpacing = MaterialTheme.typography.titleSmall.letterSpacing)
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(formatTime(shown), style = style, color = ink(0.7f), modifier = Modifier.widthIn(min = 26.dp))
            track(Modifier.weight(1f), 4.dp, 6.dp)
            Text(formatTime(length), style = style, color = ink(0.7f), textAlign = TextAlign.End, modifier = Modifier.widthIn(min = 26.dp))
        }
    }
}

/** Follows the song, and follows the pointer instead while it's dragging. [layout] places the track and the times. */
@Composable
internal fun Scrubber(app: AppState, layout: @Composable (shown: Long, length: Long, track: @Composable (Modifier, Dp, Dp) -> Unit) -> Unit) {
    val position by app.player.positionMs.collectAsState()
    val length by app.player.durationMs.collectAsState()
    var target by remember { mutableStateOf<Float?>(null) }
    val fraction = target ?: if (length > 0) position.toFloat() / length else 0f
    layout((fraction * length).toLong(), length) { modifier, thin, thick ->
        SlimTrack(fraction, modifier, thin, thick, onEnd = { app.player.seekTo(it); target = null }) { target = it }
    }
}

@Composable
internal fun Transport(app: AppState, scale: Float) {
    val playing by app.player.isPlaying.collectAsState()
    val song by app.player.currentSong.collectAsState()
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp * scale)) {
        IconAction(Icons.Rounded.FastRewind, "Previous Song", size = 24.dp * scale, enabled = song != null, onClick = app::previous)
        IconAction(if (playing) Icons.Rounded.Pause else Icons.Rounded.PlayArrow, if (playing) "Pause" else "Play", size = 30.dp * scale, enabled = song != null, onClick = app.player::togglePlayPause)
        IconAction(Icons.Rounded.FastForward, "Next Song", size = 24.dp * scale, enabled = song != null, onClick = app::next)
    }
}

/** One button for repeat, shuffle, autoplay and AutoMix; expands into a frosted dual-icon pill when 2 modes are active. */
@Composable
internal fun RepeatButton(app: AppState, size: Dp) {
    var open by remember { mutableStateOf(false) }
    var anchorBounds by remember { mutableStateOf(IntRect.Zero) }
    val activeIcons = buildList {
        if (app.shuffle) add(Icons.Rounded.Shuffle)
        when (app.repeat) {
            RepeatMode.One -> add(Icons.Rounded.RepeatOne)
            RepeatMode.All -> add(Icons.Rounded.Repeat)
            RepeatMode.Off -> Unit
        }
        if (app.autoplay && app.repeat != RepeatMode.One && this.size < 2) {
            add(Icons.Rounded.AllInclusive)
        }
    }
    val hasActive = activeIcons.isNotEmpty() || open || app.autoMix
    val multi = activeIcons.size >= 2
    val interaction = remember { MutableInteractionSource() }
    val hovered by interaction.collectIsHoveredAsState()

    Box(
        Modifier.onGloballyPositioned { coords ->
            val r = coords.boundsInRoot()
            anchorBounds = IntRect(r.left.roundToInt(), r.top.roundToInt(), r.right.roundToInt(), r.bottom.roundToInt())
        },
    ) {
        Tip("Repeat, Shuffle and Autoplay") {
            val pillBg = when {
                multi -> Color.White.copy(alpha = if (hovered || open) 0.28f else 0.22f)
                hasActive -> Color.White.copy(alpha = if (hovered || open) 0.20f else 0.14f)
                hovered -> Color.White.copy(alpha = 0.12f)
                else -> Color.Transparent
            }
            val pillRim = when {
                multi -> Color.White.copy(alpha = 0.32f)
                hasActive -> Color.White.copy(alpha = 0.22f)
                else -> Color.Transparent
            }
            val iconSize = if (multi) (size - 3.dp).coerceAtLeast(15.dp) else size
            val tint = if (hasActive || hovered) Color.White else ink(0.65f)
            Row(
                modifier = Modifier
                    .animateContentSize()
                    .height((size + 14.dp).coerceAtLeast(34.dp))
                    .clip(CircleShape)
                    .background(pillBg)
                    .then(if (pillRim != Color.Transparent) Modifier.border(1.dp, pillRim, CircleShape) else Modifier)
                    .hoverable(interaction)
                    .clickable(interactionSource = interaction, indication = null) { open = true }
                    .padding(horizontal = if (multi) 11.dp else 8.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(7.dp),
            ) {
                if (activeIcons.isEmpty()) {
                    Icon(Icons.Rounded.Repeat, contentDescription = "Repeat, Shuffle and Autoplay", tint = tint, modifier = Modifier.size(iconSize))
                } else {
                    activeIcons.forEachIndexed { idx, glyph ->
                        if (idx > 0) {
                            Spacer(Modifier.width(1.dp).height(12.dp).background(Color.White.copy(alpha = 0.24f)))
                        }
                        Icon(glyph, contentDescription = null, tint = tint, modifier = Modifier.size(iconSize))
                    }
                }
            }
        }
        GlassMenu(open, onDismiss = { open = false }, anchorBounds = anchorBounds, width = 230.dp) {
            MenuCaption("Repeat")
            RepeatMode.entries.forEach { mode -> MenuRow(mode.name, checked = app.repeat == mode) { app.changeRepeat(mode); open = false } }
            MenuDivider()
            MenuRow("Shuffle", checked = app.shuffle) { app.toggleShuffle() }
            MenuRow("Autoplay", checked = app.autoplay) { app.toggleAutoplay() }
            MenuRow("AutoMix", detail = mixDetail(app), checked = app.autoMix) { app.toggleAutoMix() }
        }
    }
}

@Composable
private fun mixDetail(app: AppState): String {
    val active by app.player.activeMixPlan.collectAsState()
    val upcoming by app.player.upcomingMixPlan.collectAsState()
    if (!app.autoMix) return "Blends one song into the next"
    val plan = active ?: upcoming ?: return "Planned near the end of a song"
    val kind = if (plan.isBeatmatched) "beatmatched" else "crossfade"
    return "${if (active != null) "Mixing now" else "Next"}: $kind, ${plan.fadeDurationMs / 1000} s"
}

@Composable
internal fun VolumeSlider(app: AppState, modifier: Modifier = Modifier) {
    val volume by app.player.volume.collectAsState()
    var before by remember { mutableIntStateOf(100) }
    Row(modifier, verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
        IconAction(if (volume == 0) Icons.AutoMirrored.Rounded.VolumeOff else Icons.AutoMirrored.Rounded.VolumeUp, if (volume == 0) "Unmute" else "Mute", size = 17.dp) {
            if (volume > 0) { before = volume; app.player.setVolume(0) } else app.player.setVolume(before)
        }
        SlimTrack(volume / 100f, Modifier.weight(1f)) { app.player.setVolume((it * 100).toInt()) }
    }
}

@Composable
private fun VolumeButton(app: AppState) {
    val volume by app.player.volume.collectAsState()
    var open by remember { mutableStateOf(false) }
    var anchorBounds by remember { mutableStateOf(IntRect.Zero) }
    Box(
        Modifier.onGloballyPositioned { coords ->
            val r = coords.boundsInRoot()
            anchorBounds = IntRect(r.left.roundToInt(), r.top.roundToInt(), r.right.roundToInt(), r.bottom.roundToInt())
        },
    ) {
        IconAction(
            if (volume == 0) Icons.AutoMirrored.Rounded.VolumeOff else Icons.AutoMirrored.Rounded.VolumeUp,
            if (volume == 0) "Muted" else "Volume",
            size = 18.dp,
            active = open,
        ) { open = true }
        GlassMenu(open, onDismiss = { open = false }, anchorBounds = anchorBounds, width = 220.dp) { VolumeSlider(app, Modifier.fillMaxWidth().padding(horizontal = 12.dp)) }
    }
}
