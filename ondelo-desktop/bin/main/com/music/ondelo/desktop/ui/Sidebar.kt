package com.music.ondelo.desktop.ui

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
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
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.Logout
import androidx.compose.material.icons.automirrored.rounded.ViewSidebar
import androidx.compose.material.icons.rounded.AccountCircle
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.Dns
import androidx.compose.material.icons.rounded.FileDownload
import androidx.compose.material.icons.rounded.GridView
import androidx.compose.material.icons.rounded.History
import androidx.compose.material.icons.rounded.Home
import androidx.compose.material.icons.rounded.LibraryMusic
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material.icons.rounded.Settings
import androidx.compose.material.icons.rounded.Storage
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
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntRect
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.music.ondelo.desktop.AppState
import com.music.ondelo.desktop.LocalPlaylist
import com.music.ondelo.desktop.Page
import com.music.ondelo.ui.icons.BitChordIcons
import kotlin.math.max
import kotlin.math.roundToInt

private val SidebarShape = RoundedCornerShape(16.dp)
private val SidebarBrush = Brush.verticalGradient(listOf(Color(0xFF141418), Color(0xFF0E0E11)))

@Composable
internal fun Sidebar(app: AppState) {
    val playlists by app.store.playlists.collectAsState()
    val s = DesktopI18n.current
    val reflector = LocalEdgeReflector.current
    val isMac = LocalChrome.current.macOs

    Box(Modifier.width(240.dp).fillMaxHeight()) {
        if (isMac) {
            DragArea(Modifier.fillMaxWidth().height(10.dp).align(Alignment.TopCenter)) {}
        }
        Box(
            Modifier
                .fillMaxSize()
                .padding(start = 10.dp, top = 10.dp, bottom = 10.dp)
            .onGloballyPositioned { coords ->
                if (reflector != null && coords.isAttached) {
                    val b = coords.boundsInRoot()
                    reflector.sidebarRightPx = b.right
                    reflector.sidebarTopPx = b.top
                }
            }
            .clip(SidebarShape)
            .background(SidebarBrush)
            .border(1.dp, Color.White.copy(alpha = 0.06f), SidebarShape),
    ) {
        // Proposal C: Prism Hairline — reflects adjacent scrolling cards along the right border (0 blur passes).
        if (reflector != null) {
            Canvas(Modifier.fillMaxSize()) {
                // Subscribe to position/color updates in draw scope only (zero recompositions).
                reflector.revision
                val w = size.width
                val h = size.height
                if (w <= 0f || h <= 0f) return@Canvas
                val visible = reflector.snapshotVisible(h)
                val edgeW = 2.dp.toPx()
                val kissW = 28.dp.toPx()

                for (glow in visible) {
                    val cy = (glow.topY + glow.bottomY) * 0.5f
                    val halfH = max((glow.bottomY - glow.topY) * 0.65f, 44.dp.toPx())
                    val top = (cy - halfH).coerceAtLeast(0f)
                    val bottom = (cy + halfH).coerceAtMost(h)
                    val span = (bottom - top).coerceAtLeast(1f)
                    val p = glow.proximity

                    // Subtle tight inner edge kiss (~28dp) weighted by how close the element is to the sidebar.
                    drawRect(
                        brush = Brush.radialGradient(
                            0.0f to glow.color.copy(alpha = 0.22f * p),
                            0.55f to glow.color.copy(alpha = 0.07f * p),
                            1.0f to Color.Transparent,
                            center = Offset(w + 2f, cy),
                            radius = max(kissW, halfH * 0.55f),
                        ),
                        topLeft = Offset((w - kissW).coerceAtLeast(0f), top),
                        size = Size(kissW, span),
                    )

                    // Razor-sharp 2dp luminous prism hairline along the right border.
                    drawRect(
                        brush = Brush.verticalGradient(
                            0.0f to Color.Transparent,
                            0.5f to glow.color.copy(alpha = 0.92f * p),
                            1.0f to Color.Transparent,
                            startY = cy - halfH,
                            endY = cy + halfH,
                        ),
                        topLeft = Offset(w - edgeW, top),
                        size = Size(edgeW, span),
                    )
                }
            }
        }

        Column(Modifier.fillMaxSize().padding(top = if (isMac) 0.dp else 4.dp, bottom = 4.dp)) {
            DragArea(Modifier.fillMaxWidth().height(if (isMac) 32.dp else 46.dp)) {
                if (!isMac) {
                    Text(
                        "Ondelo",
                        style = MaterialTheme.typography.titleMedium.copy(fontWeight = FontWeight.Bold, letterSpacing = (-0.3).sp),
                        color = Color.White,
                        modifier = Modifier.align(Alignment.CenterStart).padding(start = 16.dp),
                    )
                }
                IconAction(Icons.AutoMirrored.Rounded.ViewSidebar, s.hideSidebar, Modifier.align(Alignment.CenterEnd).padding(end = 8.dp), size = 18.dp) {
                    app.sidebarShown = false
                }
            }
            if (isMac) Spacer(Modifier.height(8.dp))

            val sidebarList = rememberLazyListState()
            LazyColumn(
                Modifier.weight(1f).padding(horizontal = 10.dp).smoothWheelScroll(sidebarList),
                state = sidebarList,
                verticalArrangement = Arrangement.spacedBy(2.dp),
            ) {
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

                item { Caption(s.playlists, onAdd = { app.namingPlaylist = true }) }
                items(playlists, key = LocalPlaylist::id) { playlist ->
                    val page = Page.Playlist(playlist.id)
                    Entry(playlist.name, app.page == page, icon = { Cover(playlist.songs.firstOrNull()?.thumbnailUrl, Modifier.size(22.dp), 80, 5.dp) }) { app.open(page) }
                }
                items(app.accountPlaylists, key = { "account:${it.browseId}" }) { item ->
                    val id = item.browseId ?: return@items
                    val selected = (app.page as? Page.Collection)?.id == id
                    Entry(item.title, selected, icon = { Cover(item.thumbnailUrl, Modifier.size(22.dp), 80, 5.dp) }) { app.open(item) }
                }
                item { Spacer(Modifier.height(8.dp)) }
            }

            Box(Modifier.fillMaxWidth().height(1.dp).background(Color.White.copy(alpha = 0.06f)))
            AccountRow(app)
        }
        }
    }
}

@Composable
private fun Caption(text: String, onAdd: (() -> Unit)? = null) {
    Row(
        Modifier.fillMaxWidth().padding(start = 10.dp, end = 4.dp, top = 16.dp, bottom = 5.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.SpaceBetween,
    ) {
        Text(
            text.uppercase(),
            style = MaterialTheme.typography.labelSmall.copy(fontWeight = FontWeight.Bold, letterSpacing = 0.8.sp, fontSize = 10.5.sp),
            color = ink(0.42f),
        )
        if (onAdd != null) {
            IconAction(Icons.Rounded.Add, "New Playlist", size = 15.dp, onClick = onAdd)
        }
    }
}

@Composable
private fun PageEntry(app: AppState, label: String, icon: ImageVector, page: Page) =
    Entry(label, app.page == page, icon = { EntryIcon(icon, it) }) { app.open(page) }

@Composable
private fun EntryIcon(icon: ImageVector, tint: Color) {
    Icon(icon, contentDescription = null, tint = tint, modifier = Modifier.padding(1.dp).size(18.dp))
}

/** Refined frosted-white active pill with crisp left white bar (Proposal C). */
@Composable
private fun Entry(label: String, selected: Boolean, icon: @Composable (Color) -> Unit, onClick: () -> Unit) {
    val interaction = remember { MutableInteractionSource() }
    val hovered by interaction.collectIsHoveredAsState()
    val content = if (selected) Color.White else ink(if (hovered) 0.96f else 0.72f)
    val shape = RoundedCornerShape(10.dp)
    Box(
        Modifier
            .fillMaxWidth()
            .clip(shape)
            .background(
                when {
                    selected -> Color.White.copy(alpha = 0.12f)
                    hovered -> Color.White.copy(alpha = 0.06f)
                    else -> Color.Transparent
                },
            )
            .then(if (selected) Modifier.border(1.dp, Color.White.copy(alpha = 0.10f), shape) else Modifier)
            .hoverable(interaction)
            .clickable(interactionSource = interaction, indication = null, onClick = onClick),
    ) {
        if (selected) {
            Box(
                Modifier
                    .align(Alignment.CenterStart)
                    .width(3.dp)
                    .height(18.dp)
                    .clip(RoundedCornerShape(topEnd = 3.dp, bottomEnd = 3.dp))
                    .background(Color.White),
            )
        }
        Row(
            Modifier.fillMaxWidth().padding(horizontal = 11.dp, vertical = 7.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            icon(content)
            Text(
                label,
                style = MaterialTheme.typography.bodyMedium.copy(fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium),
                color = content,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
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
    val cardShape = RoundedCornerShape(12.dp)
    Box(
        Modifier
            .padding(horizontal = 10.dp, vertical = 8.dp)
            .clip(cardShape)
            .background(Color.White.copy(alpha = 0.035f))
            .border(1.dp, Color.White.copy(alpha = 0.06f), cardShape)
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
