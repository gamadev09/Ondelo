package com.music.ondelo.desktop.ui

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.animation.core.tween
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.expandHorizontally
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkHorizontally
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Settings
import androidx.compose.material.icons.rounded.KeyboardArrowDown
import androidx.compose.material.icons.rounded.MoreHoriz
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.blur
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.draw.scale
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntRect
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.coerceIn
import androidx.compose.ui.unit.min
import androidx.compose.ui.unit.round
import com.music.ondelo.data.model.Song
import com.music.ondelo.desktop.AppState
import com.music.ondelo.desktop.DesktopAnimatedArtworkResolver
import com.music.ondelo.desktop.Drawer
import com.music.ondelo.desktop.leadArtist
import com.music.ondelo.desktop.rememberClipFrame
import com.music.ondelo.ui.components.contextClick
import com.music.ondelo.ui.icons.BitChordIcons
import dev.chrisbanes.haze.HazeState
import dev.chrisbanes.haze.hazeSource
import kotlin.math.roundToInt

/** Clear of the title bar, as on the Mac. */
private val ButtonsTop = 44.dp

/** The full-window player: cover and controls on the left, lyrics or the queue on the right. */
@Composable
internal fun FullPlayer(
    app: AppState,
    clip: ImageBitmap?,
    pointer: () -> Offset = { Offset.Zero },
    menuHost: GlassMenuHostState = remember { GlassMenuHostState() },
) {
    val song = app.player.currentSong.collectAsState().value ?: return
    val buttonsTop = if (LocalChrome.current.captionInset > 0.dp) ToolbarHeight + 8.dp else ButtonsTop
    var pane by rememberSaveable { mutableStateOf<Drawer?>(Drawer.Lyrics) }
    val shownPane = remember { mutableStateOf(Drawer.Lyrics) }
    pane?.let { shownPane.value = it }
    val playerGlass = remember { HazeState() }
    var moreBounds by remember { mutableStateOf(IntRect.Zero) }
    var openedFromMore by remember { mutableStateOf(false) }
    LaunchedEffect(app.songMenu) {
        if (app.songMenu == null) openedFromMore = false
    }
    // Takes every click, so nothing behind it answers.
    CompositionLocalProvider(
        LocalGlassSource provides playerGlass,
        LocalGlassMenuHost provides menuHost,
    ) {
        Box(Modifier.fillMaxSize().clickable(interactionSource = null, indication = null) {}) {
            ArtworkBackdrop(song.thumbnailUrl, clip, Modifier.hazeSource(playerGlass))
            BoxWithConstraints(Modifier.fillMaxSize()) {
                val windowWidth = maxWidth
                val cover = min(maxWidth * (if (pane == null) 0.5f else 0.34f), maxHeight - 340.dp).coerceIn(180.dp, 620.dp)
                Row {
                    Box(Modifier.weight(1f).fillMaxHeight(), contentAlignment = Alignment.Center) {
                        Deck(
                            app = app,
                            song = song,
                            clip = clip,
                            side = cover,
                            onMorePositioned = { moreBounds = it },
                            onMoreToggle = {
                                if (app.songMenu != null) {
                                    app.songMenu = null
                                    openedFromMore = false
                                } else {
                                    openedFromMore = true
                                    app.songMenu = song
                                }
                            },
                        )
                    }
                    AnimatedVisibility(pane != null, enter = fadeIn() + expandHorizontally(), exit = fadeOut() + shrinkHorizontally()) {
                        Box(Modifier.width(windowWidth * 0.52f).fillMaxHeight().padding(end = 48.dp, top = buttonsTop, bottom = 24.dp)) {
                            if (shownPane.value == Drawer.Queue) {
                                Column(Modifier.padding(top = 48.dp)) {
                                    Text("Queue", style = MaterialTheme.typography.headlineMedium, color = Color.White, modifier = Modifier.padding(8.dp))
                                    QueuePanel(app)
                                }
                            } else {
                                LyricsPanel(app, textScale = (windowWidth / 1050.dp).coerceIn(1f, 1.5f))
                            }
                        }
                    }
                }
            }
            DragArea(Modifier.fillMaxWidth().height(buttonsTop)) {}
            // Clear of the window's own caption buttons on Windows.
            Row(Modifier.align(Alignment.TopEnd).padding(top = buttonsTop, end = 48.dp), horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                fun toggle(which: Drawer) { pane = if (pane == which) null else which }
                GlassDisc("Lyrics", BitChordIcons.LyricsQuote, active = pane == Drawer.Lyrics) { toggle(Drawer.Lyrics) }
                GlassDisc("Queue", BitChordIcons.Queue, active = pane == Drawer.Queue) { toggle(Drawer.Queue) }
                GlassDisc("Settings", Icons.Outlined.Settings, active = app.settingsOpen) { app.settingsOpen = true }
                GlassDisc("Close Now Playing", Icons.Rounded.KeyboardArrowDown) { app.fullPlayer = false }
            }
            app.songMenu?.let { menuSong ->
                val anchorOffset = remember(menuSong, openedFromMore) {
                    if (openedFromMore && moreBounds != IntRect.Zero) {
                        IntOffset(moreBounds.left, moreBounds.bottom)
                    } else {
                        pointer().round()
                    }
                }
                SongMenuOverlay(
                    app = app,
                    song = menuSong,
                    anchor = anchorOffset,
                    anchorTop = if (openedFromMore && moreBounds != IntRect.Zero) moreBounds.top else anchorOffset.y,
                    anchorBottom = if (openedFromMore && moreBounds != IntRect.Zero) moreBounds.bottom else anchorOffset.y,
                    hazeState = playerGlass,
                    onDismiss = {
                        openedFromMore = false
                        app.songMenu = null
                    },
                )
            }
            GlassMenuHost(menuHost, hazeState = playerGlass)
        }
    }
}

@Composable
private fun Deck(
    app: AppState,
    song: Song,
    clip: ImageBitmap?,
    side: Dp,
    onMorePositioned: (IntRect) -> Unit,
    onMoreToggle: () -> Unit,
) {
    val shape = RoundedCornerShape(16.dp)
    Column(Modifier.width(maxOf(side, 320.dp)), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(18.dp)) {
        Box(Modifier.size(side).shadow(30.dp, shape, ambientColor = Color.Black, spotColor = Color.Black).clip(shape)) {
            Cover(song.thumbnailUrl, Modifier.fillMaxSize(), pixels = 1200, corner = 16.dp)
            // Fades in over the still cover once the first frame is there, rather than cutting to it.
            val shown by animateFloatAsState(if (clip != null) 1f else 0f, tween(500))
            if (clip != null) Image(clip, contentDescription = null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize().graphicsLayer { alpha = shown })
        }
        Row(Modifier.contextClick { app.songMenu = song }, verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Column(Modifier.weight(1f)) {
                Text(song.title, style = MaterialTheme.typography.headlineMedium, color = Color.White, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(song.leadArtist, style = MaterialTheme.typography.titleMedium, color = ink(0.65f), maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            val liked = app.isLiked(song)
            GlassDisc(if (liked) "Remove From Liked" else "Like", if (liked) BitChordIcons.Check else BitChordIcons.Plus, active = liked) { app.toggleLike(song) }
            Box(
                Modifier.onGloballyPositioned { coords ->
                    val bounds = coords.boundsInRoot()
                    onMorePositioned(IntRect(bounds.left.roundToInt(), bounds.top.roundToInt(), bounds.right.roundToInt(), bounds.bottom.roundToInt()))
                },
            ) {
                GlassDisc("More", Icons.Rounded.MoreHoriz, active = app.songMenu != null, onClick = onMoreToggle)
            }
        }
        Column {
            val quality by app.player.audioQualityLabel.collectAsState()
            val mix by app.player.activeMixPlan.collectAsState()
            Scrubber(app) { shown, length, track ->
                track(Modifier.fillMaxWidth(), 7.dp, 11.dp)
                Box(Modifier.fillMaxWidth()) {
                    val style = MaterialTheme.typography.labelMedium
                    Text(formatTime(shown), style = style, color = ink(0.6f))
                    (if (mix != null) "Mixing" else quality)?.let { Text(it, style = style, color = ink(0.6f), modifier = Modifier.align(Alignment.Center)) }
                    Text("-${formatTime(length - shown)}", style = style, color = ink(0.6f), modifier = Modifier.align(Alignment.CenterEnd))
                }
            }
        }
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.SpaceBetween) {
            OutputButton(app, size = 23.dp, showsVolume = true)
            Transport(app, scale = 1.5f)
            RepeatButton(app, size = 23.dp)
        }
    }
}

/** The cover blurred over everything, moving with it when it moves. */
@Composable
internal fun ArtworkBackdrop(url: String?, clip: ImageBitmap?, modifier: Modifier = Modifier) {
    Box(modifier.fillMaxSize().clipToBounds().background(Color(0xFF1A1A1C))) {
        val spread = Modifier.fillMaxSize().scale(1.35f).blur(75.dp)
        Cover(url, spread, pixels = 300, corner = 0.dp)
        val shown by animateFloatAsState(if (clip != null) 1f else 0f, tween(800))
        if (clip != null) Image(clip, contentDescription = null, contentScale = ContentScale.Crop, modifier = spread.graphicsLayer { alpha = shown })
        Box(Modifier.fillMaxSize().background(Color.Black.copy(alpha = 0.4f)))
    }
}

/** The moving cover of the playing song, decoded once for everything that shows it. */
@Composable
internal fun rememberCoverClip(app: AppState): ImageBitmap? {
    val song = app.player.currentSong.collectAsState().value
    val playing by app.player.isPlaying.collectAsState()
    var url by remember(song?.videoId) { mutableStateOf<String?>(null) }
    val wanted = app.fullPlayer || app.drawer != null
    LaunchedEffect(song?.videoId, wanted) {
        if (wanted && song != null && url == null) url = DesktopAnimatedArtworkResolver.resolve(song.videoId, song.title, song.leadArtist, song.albumName)
    }
    return rememberClipFrame(url.takeIf { wanted }, 600, 600, playing)
}
