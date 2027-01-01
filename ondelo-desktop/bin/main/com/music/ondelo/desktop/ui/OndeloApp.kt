package com.music.ondelo.desktop.ui

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.expandHorizontally
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkHorizontally
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.slideOutVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.focusable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowLeft
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.automirrored.rounded.ViewSidebar
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.State
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEvent
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isAltPressed
import androidx.compose.ui.input.key.isCtrlPressed
import androidx.compose.ui.input.key.isMetaPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.music.ondelo.desktop.AppState
import com.music.ondelo.desktop.Drawer
import com.music.ondelo.desktop.Page
import com.music.ondelo.desktop.RepeatMode
import dev.chrisbanes.haze.HazeState
import dev.chrisbanes.haze.hazeSource
import kotlinx.coroutines.delay

private val DrawerWidth = 360.dp
private val DrawerMargin = 16.dp

/** The window: sidebar, page, the lyrics or queue panel, the floating player bar, and the full player over all of it. */
@Composable
internal fun SonoraApp(app: AppState) {
    // Not state: nothing is drawn from it until a menu opens.
    val pointer = remember { arrayOf(Offset.Zero) }
    val focus = remember { FocusRequester() }
    val appGlass = remember { HazeState() }
    val playerGlass = remember { HazeState() }
    val menuHost = remember { GlassMenuHostState() }
    val panelHost = remember { PanelHostState() }
    val edgeReflector = remember { SidebarEdgeReflector() }
    val clip = rememberCoverClip(app)
    // Also takes the keyboard from a text field the full player has just covered.
    LaunchedEffect(app.fullPlayer) { focus.requestFocus() }
    CompositionLocalProvider(
        LocalGlassMenuHost provides menuHost,
        LocalPanelHost provides panelHost,
        LocalEdgeReflector provides edgeReflector,
    ) {
        Box(
            Modifier
                .fillMaxSize()
                .background(PageBackground)
                .pointerInput(Unit) {
                    awaitPointerEventScope {
                        val swipe = SwipeDirection()
                        while (true) {
                            val event = awaitPointerEvent(PointerEventPass.Initial)
                            swipe.filter(event)
                            event.changes.firstOrNull()?.let { pointer[0] = it.position }
                        }
                    }
                }
                .onPreviewKeyEvent { event ->
                    if (event.type == KeyEventType.KeyDown && event.key == Key.Escape) {
                        if (panelHost.dismiss() || menuHost.dismiss()) true else shortcut(app, event)
                    } else {
                        shortcut(app, event)
                    }
                }
                .focusRequester(focus)
                .focusable(),
        ) {
            val song by app.player.currentSong.collectAsState()
            val fullPlayerVisible = app.fullPlayer && song != null
            val activeGlass = if (fullPlayerVisible) playerGlass else appGlass
            var fullPlayerMoreBounds by remember { mutableStateOf(androidx.compose.ui.unit.IntRect.Zero) }
            var fullPlayerMenuFromMore by remember { mutableStateOf(false) }
            LaunchedEffect(app.songMenu) {
                if (app.songMenu == null) fullPlayerMenuFromMore = false
            }
            Box(Modifier.fillMaxSize()) {
                Row {
                    AnimatedVisibility(app.sidebarShown, enter = expandHorizontally() + fadeIn(), exit = shrinkHorizontally() + fadeOut()) {
                        Box(Modifier.hazeSource(appGlass)) { Sidebar(app) }
                    }
                    PageArea(app, clip, appGlass, Modifier.weight(1f).fillMaxHeight())
                }
                AnimatedVisibility(fullPlayerVisible, enter = slideInVertically { it }, exit = slideOutVertically { it }) {
                    val playerGlassActive = app.songMenu != null || app.settingsOpen || menuHost.active != null || panelHost.active != null || app.message != null
                    FullPlayer(
                        app = app,
                        clip = clip,
                        playerGlass = playerGlass,
                        glassActive = playerGlassActive,
                        onMorePositioned = { fullPlayerMoreBounds = it },
                        onMoreToggle = { currentSong ->
                            if (app.songMenu != null) {
                                app.songMenu = null
                                fullPlayerMenuFromMore = false
                            } else {
                                fullPlayerMenuFromMore = true
                                app.songMenu = currentSong
                            }
                        },
                    )
                }
            }
            app.songMenu?.let { menuSong ->
                val useMoreAnchor = fullPlayerVisible && fullPlayerMenuFromMore && fullPlayerMoreBounds != androidx.compose.ui.unit.IntRect.Zero
                val anchorOffset = remember(menuSong, useMoreAnchor) {
                    if (useMoreAnchor) {
                        androidx.compose.ui.unit.IntOffset(fullPlayerMoreBounds.left, fullPlayerMoreBounds.bottom)
                    } else {
                        androidx.compose.ui.unit.IntOffset(pointer[0].x.toInt(), pointer[0].y.toInt())
                    }
                }
                SongMenuOverlay(
                    app = app,
                    song = menuSong,
                    anchor = anchorOffset,
                    anchorTop = if (useMoreAnchor) fullPlayerMoreBounds.top else anchorOffset.y,
                    anchorBottom = if (useMoreAnchor) fullPlayerMoreBounds.bottom else anchorOffset.y,
                    hazeState = activeGlass,
                    onDismiss = {
                        fullPlayerMenuFromMore = false
                        app.songMenu = null
                    },
                )
            }
            GlassMenuHost(menuHost, hazeState = activeGlass)
            Dialogs(app)
            AirPlayPrompt()
            PanelHost(panelHost, hazeState = activeGlass)
            Message(app, activeGlass, Modifier.align(Alignment.TopCenter))
        }
    }
}

@Composable
private fun PageArea(app: AppState, clip: State<ImageBitmap?>, glass: HazeState, modifier: Modifier) {
    val pages = rememberSaveableStateHolder()
    Box(modifier) {
        Box(Modifier.fillMaxSize().hazeSource(glass).background(PageBackground)) {
            AnimatedContent(app.page, transitionSpec = { fadeIn() togetherWith fadeOut() }) { page ->
                // Keeps each page's place in its list for when you come back to it.
                pages.SaveableStateProvider(page.toString()) { PageContent(app, page) }
            }
            if (app.page !is Page.Artist) {
                Box(
                    Modifier
                        .fillMaxWidth()
                        .height(LocalChrome.current.toolbarHeight + 18.dp)
                        .background(
                            Brush.verticalGradient(
                                0f to PageBackground.copy(alpha = 0.78f),
                                0.62f to PageBackground.copy(alpha = 0.50f),
                                1f to Color.Transparent,
                            ),
                        ),
                )
            }
        }
        CompositionLocalProvider(LocalGlassSource provides glass) {
            Toolbar(app)
            AnimatedVisibility(
                app.drawer != null,
                Modifier.align(Alignment.CenterEnd),
                enter = slideInHorizontally { it } + fadeIn(),
                exit = slideOutHorizontally { it } + fadeOut(),
            ) { DrawerPanel(app, clip) }
            PlayerBar(app, Modifier.align(Alignment.BottomCenter))
        }
    }
}

@Composable
private fun PageContent(app: AppState, page: Page) {
    val padding = PaddingValues(top = LocalChrome.current.toolbarHeight + 4.dp, bottom = PlayerBarSpace + 16.dp)
    when (page) {
        Page.Home -> HomePage(app, padding)
        Page.Explore -> ExplorePage(app, padding)
        Page.Search -> SearchPage(app, padding)
        Page.Library -> LibraryPage(app, padding)
        Page.Liked -> LikedPage(app, padding)
        Page.Downloads -> DownloadsPage(app, padding)
        Page.Vault -> VaultPage(app, padding)
        Page.History -> HistoryPage(app, padding)
        Page.Sources -> SourcesPage(app, padding)
        is Page.Playlist -> PlaylistPage(app, page, padding)
        is Page.Collection -> CollectionPage(app, page, padding)
        is Page.Artist -> ArtistPage(app, page, padding)
        is Page.Mood -> MoodPage(app, page, padding)
    }
}

/** Null where the page itself says what it is. */
private val Page.title: String?
    get() = when (this) {
        Page.Home -> "Home"
        Page.Explore -> "Explore"
        Page.Search -> "Search"
        Page.Library -> "Library"
        Page.Liked -> "Liked Songs"
        Page.Downloads -> "Downloads"
        Page.Vault -> "Offline Vault"
        Page.History -> "History"
        Page.Sources -> "Local Files"
        is Page.Mood -> title
        is Page.Playlist, is Page.Collection, is Page.Artist -> null
    }

/** Back, Forward and the page's name, level with the window's own buttons. */
@Composable
private fun Toolbar(app: AppState) {
    val chrome = LocalChrome.current
    DragArea(Modifier.fillMaxWidth().height(chrome.toolbarHeight)) {
        Row(Modifier.fillMaxSize().padding(horizontal = Gutter), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            if (!app.sidebarShown) {
                if (chrome.macOs) Spacer(Modifier.width(64.dp))
                Box(Modifier.height(36.dp).glass(CircleShape, tint = Color(0x73141416)).padding(horizontal = 3.dp), contentAlignment = Alignment.Center) {
                    IconAction(Icons.AutoMirrored.Rounded.ViewSidebar, "Show Sidebar", size = 18.dp) { app.sidebarShown = true }
                }
            }
            Row(Modifier.height(36.dp).glass(CircleShape).padding(horizontal = 3.dp), verticalAlignment = Alignment.CenterVertically) {
                IconAction(Icons.AutoMirrored.Rounded.KeyboardArrowLeft, "Back", size = 22.dp, enabled = app.canGoBack, onClick = app::back)
                IconAction(Icons.AutoMirrored.Rounded.KeyboardArrowRight, "Forward", size = 22.dp, enabled = app.canGoForward, onClick = app::forward)
            }
            Text(app.page.title.orEmpty(), style = MaterialTheme.typography.headlineSmall, color = Color.White, maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (app.page == Page.Explore) {
                PillSwitch(listOf("New", "Mixes"), if (app.showsMixes) 1 else 0, Modifier.padding(start = 8.dp)) { app.showExplore(mixes = it == 1) }
            }
            Spacer(Modifier.weight(1f))
            // The system draws the window's buttons over this corner.
            if (chrome.captionInset > 0.dp) Spacer(Modifier.width((chrome.captionInset - Gutter).coerceAtLeast(0.dp)))
        }
    }
}

/** Lyrics or the queue down the right side. The bar's own buttons close it again. */
@Composable
private fun DrawerPanel(app: AppState, clip: State<ImageBitmap?>) {
    val song by app.player.currentSong.collectAsState()
    val shown = remember { mutableStateOf(Drawer.Lyrics) }
    app.drawer?.let { shown.value = it }
    // Kept below the window's own buttons where they sit over the toolbar.
    val top = if (LocalChrome.current.captionInset > 0.dp) ToolbarHeight else 8.dp
    Box(
        Modifier
            .padding(top = top, end = DrawerMargin, bottom = PlayerBarSpace + 2.dp)
            .width(DrawerWidth)
            .fillMaxHeight()
            .clip(RoundedCornerShape(18.dp))
            .border(1.dp, ink(0.14f), RoundedCornerShape(18.dp))
            .clickable(interactionSource = null, indication = null) {},
    ) {
        ArtworkBackdrop(song?.thumbnailUrl, clip)
        CompositionLocalProvider(LocalGlassSource provides null) {
            Column(Modifier.padding(start = 18.dp, end = 18.dp, top = 14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(shown.value.name, style = MaterialTheme.typography.titleLarge, color = Color.White)
                if (shown.value == Drawer.Lyrics) LyricsPanel(app, textScale = 0.85f, Modifier.fillMaxSize()) else QueuePanel(app, Modifier.fillMaxSize())
            }
        }
    }
}

@Composable
private fun Message(app: AppState, hazeState: HazeState, modifier: Modifier) {
    val message = app.message
    LaunchedEffect(message) {
        if (message == null) return@LaunchedEffect
        delay(4_000)
        app.message = null
    }
    if (message != null) {
        Text(
            message,
            style = MaterialTheme.typography.bodyMedium,
            color = Color.White,
            modifier = modifier
                .padding(top = 14.dp)
                .glass(CircleShape, tint = Color(0xBF18181C), blur = 22.dp, borderColor = ink(0.16f), source = hazeState)
                .clickable { app.message = null }
                .padding(horizontal = 18.dp, vertical = 10.dp),
        )
    }
}

/**
 * The keyboard, as in Apple Music on the Mac. ⌘ there, Ctrl on Windows and Linux:
 *
 * - Space: play / pause · ← →: back / ahead 5 s · ↑ ↓: volume
 * - ⌘→ / ⌘←: next / previous song · ⌘↑ / ⌘↓: volume
 * - ⌥⌘↓: mute / unmute
 * - ⌘F or ⌘K: search · ⌘L: the song playing (full player)
 * - ⌥⌘U: Playing Next · ⌥⌘L: lyrics · ⌘S: shuffle · ⌘R: repeat
 * - ⌘[ / ⌘]: back / forward · Esc: close what's on top
 */
private fun shortcut(app: AppState, event: KeyEvent): Boolean {
    if (event.type != KeyEventType.KeyDown) return false
    val command = event.isCtrlPressed || event.isMetaPressed
    val option = event.isAltPressed
    val hasSong = app.player.currentSong.value != null
    if (command) {
        when (event.key) {
            Key.K, Key.F -> app.open(Page.Search)
            Key.L -> if (option) app.toggle(Drawer.Lyrics) else if (hasSong) app.fullPlayer = true
            Key.U -> if (option) app.toggle(Drawer.Queue) else return false
            Key.LeftBracket -> if (app.canGoBack) app.back()
            Key.RightBracket -> if (app.canGoForward) app.forward()
            // Text fields keep their own word-jumps and selection on ⌘/Ctrl + arrows.
            Key.DirectionRight -> if (Typing.active) return false else if (hasSong) app.next()
            Key.DirectionLeft -> if (Typing.active) return false else if (hasSong) app.previous()
            Key.DirectionUp -> if (Typing.active) return false else app.player.setVolume(app.player.volume.value + 10)
            Key.DirectionDown -> when {
                Typing.active -> return false
                option -> toggleMute(app)
                else -> app.player.setVolume(app.player.volume.value - 10)
            }
            Key.S -> if (Typing.active) return false else app.toggleShuffle()
            Key.R -> if (Typing.active) return false else app.changeRepeat(nextRepeat(app.repeat))
            Key.Comma -> app.settingsOpen = !app.settingsOpen
            else -> return false
        }
        return true
    }
    if (event.key == Key.Escape) return app.dismissTop()
    if (Typing.active) return false
    when (event.key) {
        Key.Spacebar -> if (app.player.currentSong.value != null) app.player.togglePlayPause()
        Key.DirectionRight -> app.seekBy(5_000)
        Key.DirectionLeft -> app.seekBy(-5_000)
        Key.DirectionUp -> app.player.setVolume(app.player.volume.value + 5)
        Key.DirectionDown -> app.player.setVolume(app.player.volume.value - 5)
        else -> return false
    }
    return true
}

/** The volume ⌥⌘↓ muted from, to come back to. */
private var volumeBeforeMute = 0

private fun toggleMute(app: AppState) {
    val now = app.player.volume.value
    if (now > 0) {
        volumeBeforeMute = now
        app.player.setVolume(0)
    } else {
        app.player.setVolume(volumeBeforeMute.takeIf { it > 0 } ?: 50)
    }
}

private fun nextRepeat(mode: RepeatMode): RepeatMode = when (mode) {
    RepeatMode.Off -> RepeatMode.All
    RepeatMode.All -> RepeatMode.One
    RepeatMode.One -> RepeatMode.Off
}
