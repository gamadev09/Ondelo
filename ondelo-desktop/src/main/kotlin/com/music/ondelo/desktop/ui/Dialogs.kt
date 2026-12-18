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
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowLeft
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.Close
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
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import com.music.ondelo.desktop.AppState
import com.music.ondelo.desktop.LyricsSettings
import com.music.ondelo.desktop.Page
import com.music.ondelo.data.model.Song

private val PanelShape = RoundedCornerShape(18.dp)

@Composable
internal fun Panel(title: String, onDismiss: () -> Unit, width: Dp = 400.dp, onBack: (() -> Unit)? = null, content: @Composable ColumnScope.() -> Unit) {
    Dialog(onDismissRequest = onDismiss) {
        Column(
            Modifier.width(width).clip(PanelShape).background(PanelBackground).border(1.dp, ink(0.12f), PanelShape).padding(20.dp),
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
    Panel(s.settings, onDismiss = { app.settingsOpen = false }, width = 440.dp) {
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
        }
        SettingsGroup(s.lyrics) {
            SettingsToggleRow(
                title = s.wordByWord,
                subtitle = s.wordByWordSub,
                checked = LyricsSettings.wordByWord,
                onCheckedChange = LyricsSettings::changeWordByWord,
            )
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
