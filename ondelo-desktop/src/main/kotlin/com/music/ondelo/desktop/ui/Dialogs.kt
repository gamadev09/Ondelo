package com.music.ondelo.desktop.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowLeft
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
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
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.ui.window.Dialog
import dev.chrisbanes.haze.HazeState
import dev.chrisbanes.haze.HazeStyle
import dev.chrisbanes.haze.HazeTint
import dev.chrisbanes.haze.hazeEffect
import com.music.ondelo.desktop.AppState
import com.music.ondelo.desktop.DesktopEqualizer
import com.music.ondelo.desktop.DesktopLocalStore
import com.music.ondelo.desktop.LyricsSettings
import com.music.ondelo.playback.EqLayout
import com.music.ondelo.playback.EqualizerPreset
import kotlin.math.roundToInt
import com.music.ondelo.desktop.Page
import com.music.ondelo.data.model.Song

private val PanelShape = RoundedCornerShape(18.dp)

@Composable
internal fun Panel(title: String, onDismiss: () -> Unit, width: Dp = 400.dp, onBack: (() -> Unit)? = null, content: @Composable ColumnScope.() -> Unit) {
    val host = LocalPanelHost.current
    if (host != null) {
        val id = remember { Any() }
        val latestOnDismiss by rememberUpdatedState(onDismiss)
        val latestOnBack by rememberUpdatedState(onBack)
        val latestContent by rememberUpdatedState(content)
        SideEffect {
            val current = host.active
            if (current == null || current.id !== id || current.title != title || current.width != width || (current.onBack != null) != (onBack != null)) {
                host.show(
                    PanelEntry(
                        id = id,
                        title = title,
                        width = width,
                        onBack = latestOnBack?.let { { latestOnBack?.invoke() } },
                        onDismiss = { latestOnDismiss() },
                        content = { latestContent() },
                    ),
                )
            }
        }
        DisposableEffect(host, id) {
            onDispose { host.dismissIf(id) }
        }
        return
    }
    Dialog(onDismissRequest = onDismiss) {
        PanelCard(title = title, onDismiss = onDismiss, width = width, onBack = onBack, hazeState = null, content = content)
    }
}

@Composable
internal fun PanelHost(host: PanelHostState, hazeState: HazeState?) {
    val entry = host.active ?: return
    Box(
        Modifier
            .fillMaxSize()
            .background(Color.Black.copy(alpha = 0.56f))
            .clickable(interactionSource = null, indication = null) {
                host.dismissIf(entry.id)
                entry.onDismiss()
            }
            .padding(24.dp),
        contentAlignment = Alignment.Center,
    ) {
        PanelCard(
            title = entry.title,
            onDismiss = {
                host.dismissIf(entry.id)
                entry.onDismiss()
            },
            width = entry.width,
            onBack = entry.onBack,
            hazeState = hazeState,
            content = entry.content,
        )
    }
}

@Composable
private fun PanelCard(
    title: String,
    onDismiss: () -> Unit,
    width: Dp,
    onBack: (() -> Unit)?,
    hazeState: HazeState?,
    content: @Composable ColumnScope.() -> Unit,
) {
    Column(
        Modifier
            .width(width)
            .clip(PanelShape)
            .let { base ->
                if (hazeState != null) {
                    base.hazeEffect(
                        hazeState,
                        HazeStyle(
                            backgroundColor = Color(0xC8161618),
                            tints = listOf(HazeTint(Color(0x9E161618))),
                            blurRadius = 28.dp,
                            noiseFactor = 0f,
                        ),
                    )
                } else {
                    base.background(PanelBackground)
                }
            }
            .border(1.dp, ink(0.14f), PanelShape)
            .clickable(interactionSource = null, indication = null) {}
            .padding(20.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            if (onBack != null) IconAction(Icons.AutoMirrored.Rounded.KeyboardArrowLeft, "Back", Modifier.padding(end = 6.dp), size = 22.dp, onClick = onBack)
            Text(title, style = MaterialTheme.typography.titleLarge, color = Color.White, modifier = Modifier.weight(1f))
            IconAction(Icons.Rounded.Close, "Close", size = 17.dp, onClick = onDismiss)
        }
        content()
    }
}

@Composable
internal fun NameDialog(title: String, action: String, initial: String = "", onDismiss: () -> Unit, onDone: (String) -> Unit) {
    var name by remember { mutableStateOf(initial) }
    fun finish() {
        if (name.isBlank()) return
        onDismiss()
        onDone(name.trim())
    }
    Panel(title, onDismiss) {
        InputField(name, { name = it }, "Name", Modifier.fillMaxWidth(), focusAtStart = true, onSubmit = ::finish)
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.End)) {
            PillButton("Cancel", onClick = onDismiss)
            PillButton(action, primary = true, enabled = name.isNotBlank(), onClick = ::finish)
        }
    }
}

@Composable
internal fun AddToPlaylistDialog(app: AppState, song: Song) {
    val playlists by app.store.playlists.collectAsState()
    var naming by remember { mutableStateOf(false) }
    val close = { app.addingToPlaylist = null }
    fun added(name: String) {
        app.message = "Added to $name"
        close()
    }
    if (naming) {
        NameDialog("New Playlist", "Create", onDismiss = { naming = false }) { name ->
            app.store.createPlaylist(name, listOf(song))
            added(name)
        }
        return
    }
    Panel("Add to Playlist", onDismiss = close) {
        LazyColumn(Modifier.heightIn(max = 360.dp)) {
            item { PickRow("New Playlist…", null) { naming = true } }
            items(playlists, key = { it.id }) { playlist ->
                PickRow(playlist.name, playlist.songs.firstOrNull()?.thumbnailUrl, countOf(playlist.songs.size)) {
                    app.store.addSongToPlaylist(playlist.id, song)
                    added(playlist.name)
                }
            }
        }
    }
}

@Composable
private fun PickRow(name: String, cover: String?, detail: String? = null, onClick: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().clip(RoundedCornerShape(8.dp)).clickable(onClick = onClick).padding(8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        if (detail == null) {
            Icon(Icons.Rounded.Add, contentDescription = null, tint = Color.White, modifier = Modifier.padding(8.dp).size(24.dp))
        } else {
            Cover(cover, Modifier.size(40.dp), pixels = 120, corner = 6.dp)
        }
        Column {
            Text(name, style = MaterialTheme.typography.titleSmall, color = Color.White)
            if (detail != null) Text(detail, style = MaterialTheme.typography.bodySmall, color = ink(0.6f))
        }
    }
}

/** Whichever dialog is open. */
@Composable
internal fun Dialogs(app: AppState) {
    if (app.signingIn) SignInDialog(app)
    if (app.settingsOpen) SettingsDialog(app)
    app.updateAvailable?.let { info ->
        UpdateAvailableDialog(info, onDismiss = { app.updateAvailable = null })
    }
    app.songInfo?.let { SongInfoDialog(app, it) }
    app.addingToPlaylist?.let { AddToPlaylistDialog(app, it) }
    if (app.namingPlaylist) {
        val s = DesktopI18n.current
        NameDialog(s.newPlaylist, s.create, onDismiss = { app.namingPlaylist = false }) { app.open(Page.Playlist(app.store.createPlaylist(it).id)) }
    }
}

@Composable
internal fun SettingsDialog(app: AppState) {
    val account by app.auth.account.collectAsState()
    val s = DesktopI18n.current
    var showEqualizer by remember { mutableStateOf(false) }
    if (showEqualizer) {
        EqualizerDialog(onBack = { showEqualizer = false }, onDismiss = { app.settingsOpen = false })
        return
    }
    val eqEnabled by DesktopEqualizer.enabled.collectAsState()
    val eqPreset by DesktopEqualizer.preset.collectAsState()
    Panel(s.settings, onDismiss = { app.settingsOpen = false }, width = 440.dp) {
        Column(
            Modifier.heightIn(max = 560.dp).verticalScroll(rememberScrollState()),
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
        SettingsGroup(s.audioPlayback) {
            SettingsToggleRow(
                title = s.premiumAudio,
                subtitle = s.premiumAudioSub,
                checked = app.premiumAudio,
                onCheckedChange = { app.togglePremiumAudio() },
            )
            SettingsDivider()
            SettingsToggleRow(
                title = s.autoplay,
                subtitle = s.autoplaySub,
                checked = app.autoplay,
                onCheckedChange = { app.toggleAutoplay() },
            )
            SettingsDivider()
            SettingsToggleRow(
                title = s.autoMix,
                subtitle = s.autoMixSub,
                checked = app.autoMix,
                onCheckedChange = { app.toggleAutoMix() },
            )
            SettingsDivider()
            Row(
                Modifier
                    .fillMaxWidth()
                    .clickable { showEqualizer = true }
                    .padding(start = 14.dp, end = 12.dp, top = 10.dp, bottom = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text("Equalizer", style = MaterialTheme.typography.bodyMedium, color = Color.White)
                    Text(
                        if (eqEnabled) DesktopEqualizer.presetLabel(eqPreset) else "Off",
                        style = MaterialTheme.typography.bodySmall,
                        color = ink(0.55f),
                    )
                }
                Icon(Icons.AutoMirrored.Rounded.KeyboardArrowRight, contentDescription = null, tint = ink(0.45f), modifier = Modifier.size(18.dp))
            }
        }
        SettingsGroup(s.lyrics) {
            SettingsToggleRow(
                title = s.wordByWord,
                subtitle = s.wordByWordSub,
                checked = LyricsSettings.wordByWord,
                onCheckedChange = LyricsSettings::changeWordByWord,
            )
        }
        val vaultLimit by app.store.vaultLimitBytes.collectAsState()
        val vaultUsed by app.store.vaultUsedBytes.collectAsState()
        val vaultSongs by app.store.vaultSongs.collectAsState()
        val vaultStops = remember {
            listOf(
                DesktopLocalStore.VAULT_LIMIT_OFF to "Off",
                256L * 1024L * 1024L to "256 MB",
                512L * 1024L * 1024L to "512 MB",
                1024L * 1024L * 1024L to "1 GB",
                2L * 1024L * 1024L * 1024L to "2 GB",
                4L * 1024L * 1024L * 1024L to "4 GB",
                8L * 1024L * 1024L * 1024L to "8 GB",
                DesktopLocalStore.VAULT_LIMIT_UNLIMITED to "Unlimited",
            )
        }
        val currentStopIndex = remember(vaultLimit) {
            val exact = vaultStops.indexOfFirst { it.first == vaultLimit }
            if (exact >= 0) exact else 3
        }
        SettingsGroup("Offline Vault") {
            Column(Modifier.fillMaxWidth().padding(start = 14.dp, end = 14.dp, top = 10.dp, bottom = 6.dp)) {
                Row(
                    Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Text("Offline Vault limit", style = MaterialTheme.typography.bodyMedium, color = Color.White)
                    Text(vaultStops[currentStopIndex].second, style = MaterialTheme.typography.bodySmall, color = ink(0.75f))
                }
                Text(
                    "Automatically saves played songs for instant offline playback.",
                    style = MaterialTheme.typography.bodySmall,
                    color = ink(0.55f),
                )
                Slider(
                    value = currentStopIndex.toFloat(),
                    onValueChange = { idx ->
                        val stop = vaultStops[idx.roundToInt().coerceIn(0, vaultStops.lastIndex)]
                        app.store.setVaultLimitBytes(stop.first)
                    },
                    valueRange = 0f..vaultStops.lastIndex.toFloat(),
                    steps = vaultStops.size - 2,
                    colors = SliderDefaults.colors(
                        thumbColor = Color.White,
                        activeTrackColor = Color.White,
                        inactiveTrackColor = ink(0.22f),
                        activeTickColor = Color.Transparent,
                        inactiveTickColor = Color.Transparent,
                    ),
                )
            }
            SettingsDivider()
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Column(Modifier.weight(1f)) {
                    Text("Vault storage", style = MaterialTheme.typography.bodyMedium, color = Color.White)
                    Text(
                        "${countOf(vaultSongs.size)} · ${formatBytes(vaultUsed)} used",
                        style = MaterialTheme.typography.bodySmall,
                        color = ink(0.55f),
                    )
                }
                PillButton("Clear") { app.store.clearVault() }
            }
        }
        SettingsGroup(s.account) {
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Column(Modifier.weight(1f)) {
                    Text(
                        if (app.signedIn) account?.name ?: s.signedIn else s.notSignedIn,
                        style = MaterialTheme.typography.bodyMedium,
                        color = Color.White,
                    )
                    val detail = if (app.signedIn) account?.email?.takeIf { it.isNotBlank() } ?: s.ytConnected else s.signInSub
                    Text(detail, style = MaterialTheme.typography.bodySmall, color = ink(0.55f))
                }
                if (app.signedIn) {
                    PillButton(s.signOut) { app.auth.signOut() }
                } else {
                    PillButton(s.signIn, primary = true) { app.settingsOpen = false; app.startSignIn() }
                }
            }
        }
        }
    }
}

@Composable
private fun EqualizerDialog(onBack: () -> Unit, onDismiss: () -> Unit) {
    val enabled by DesktopEqualizer.enabled.collectAsState()
    val bands by DesktopEqualizer.bands.collectAsState()
    val currentPreset by DesktopEqualizer.preset.collectAsState()
    val presets = remember { EqualizerPreset.entries.filter { it != EqualizerPreset.CUSTOM } }

    Panel("Equalizer", onDismiss = onDismiss, width = 460.dp, onBack = onBack) {
        Column(
            Modifier.heightIn(max = 560.dp).verticalScroll(rememberScrollState()),
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            SettingsGroup("Status") {
                SettingsToggleRow(
                    title = "Enable Equalizer",
                    subtitle = "7-band parametric EQ with automatic headroom protection",
                    checked = enabled,
                    onCheckedChange = DesktopEqualizer::setEnabled,
                )
            }
            SettingsGroup("Presets") {
                Row(
                    Modifier
                        .fillMaxWidth()
                        .horizontalScroll(rememberScrollState())
                        .padding(horizontal = 12.dp, vertical = 10.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    presets.forEach { preset ->
                        val selected = enabled && currentPreset == preset
                        Box(
                            Modifier
                                .clip(RoundedCornerShape(999.dp))
                                .background(if (selected) Color.White else ink(0.10f))
                                .clickable { DesktopEqualizer.applyPreset(preset) }
                                .padding(horizontal = 12.dp, vertical = 6.dp),
                        ) {
                            Text(
                                DesktopEqualizer.presetLabel(preset),
                                style = MaterialTheme.typography.labelMedium,
                                color = if (selected) Color.Black else Color.White,
                            )
                        }
                    }
                }
            }
            SettingsGroup("Bands") {
                Column(Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    DesktopEqualizer.bandLabels.forEachIndexed { i, label ->
                        val gain = bands.getOrElse(i) { 0f }
                        Row(
                            Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp),
                        ) {
                            Text(label, style = MaterialTheme.typography.labelMedium, color = ink(0.75f), modifier = Modifier.width(50.dp))
                            Slider(
                                value = gain,
                                onValueChange = { DesktopEqualizer.setBand(i, (it * 2f).roundToInt() / 2f) },
                                valueRange = -EqLayout.MANUAL_RANGE_DB..EqLayout.MANUAL_RANGE_DB,
                                modifier = Modifier.weight(1f),
                                colors = SliderDefaults.colors(
                                    thumbColor = if (enabled) Color.White else ink(0.45f),
                                    activeTrackColor = if (enabled) Color.White else ink(0.35f),
                                    inactiveTrackColor = ink(0.18f),
                                ),
                            )
                            Text(
                                String.format(java.util.Locale.US, "%+.1f", gain),
                                style = MaterialTheme.typography.labelSmall,
                                color = ink(0.65f),
                                modifier = Modifier.width(42.dp),
                            )
                        }
                    }
                    Row(Modifier.fillMaxWidth().padding(top = 4.dp, bottom = 4.dp), horizontalArrangement = Arrangement.End) {
                        PillButton("Reset Flat") { DesktopEqualizer.reset() }
                    }
                }
            }
        }
    }
}

@Composable
private fun UpdateAvailableDialog(info: com.music.ondelo.desktop.DesktopUpdateInfo, onDismiss: () -> Unit) {
    Panel("Update Available", onDismiss = onDismiss, width = 420.dp) {
        Text(
            "Ondelo v${info.version} is available.",
            style = MaterialTheme.typography.titleSmall,
            color = Color.White,
        )
        if (!info.notes.isNullOrBlank()) {
            Text(
                info.notes.take(400),
                style = MaterialTheme.typography.bodySmall,
                color = ink(0.68f),
            )
        }
        Row(
            Modifier.fillMaxWidth().padding(top = 8.dp),
            horizontalArrangement = Arrangement.spacedBy(10.dp, Alignment.End),
        ) {
            PillButton("Later") { onDismiss() }
            PillButton("Download", primary = true) {
                runCatching { java.awt.Desktop.getDesktop().browse(java.net.URI(info.downloadUrl)) }
                onDismiss()
            }
        }
    }
}

@Composable
private fun SettingsGroup(title: String, content: @Composable ColumnScope.() -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Text(title, style = MaterialTheme.typography.labelMedium, color = ink(0.55f), modifier = Modifier.padding(start = 14.dp))
        Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(ink(0.07f)), content = content)
    }
}

@Composable
private fun SettingsDivider() = Box(Modifier.fillMaxWidth().padding(horizontal = 14.dp).height(1.dp).background(ink(0.08f)))

@Composable
private fun SettingsToggleRow(title: String, subtitle: String, checked: Boolean, onCheckedChange: (Boolean) -> Unit) {
    Row(
        Modifier.fillMaxWidth().padding(start = 14.dp, end = 10.dp, top = 8.dp, bottom = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(title, style = MaterialTheme.typography.bodyMedium, color = Color.White)
            Text(subtitle, style = MaterialTheme.typography.bodySmall, color = ink(0.55f))
        }
        Toggle(checked, onCheckedChange)
    }
}

internal fun countOf(songs: Int) = if (songs == 1) "1 song" else "$songs songs"

internal fun formatBytes(bytes: Long): String = when {
    bytes >= 1024L * 1024L * 1024L -> String.format("%.1f GB", bytes / (1024.0 * 1024.0 * 1024.0))
    bytes >= 1024L * 1024L -> "${bytes / (1024L * 1024L)} MB"
    bytes >= 1024L -> "${bytes / 1024L} KB"
    else -> "$bytes B"
}
