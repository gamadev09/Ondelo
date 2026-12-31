package com.music.ondelo.ui.screens

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import com.music.ondelo.ui.icons.SfIcons
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import com.music.ondelo.ui.components.IosSwitch
import com.music.ondelo.ui.theme.stableStatusBarInsets
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.music.ondelo.data.settings.AppSettings
import com.music.ondelo.R

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SpotifyCanvasAuthScreen(
    onNavigateUp: () -> Unit
) {
    val currentToken by AppSettings.spotifySpdcToken.collectAsStateWithLifecycle()
    val disableSpotify by AppSettings.disableSpotifyCanvas.collectAsStateWithLifecycle()
    val autoHidePlayer by AppSettings.spotifyCanvasAutoHide.collectAsStateWithLifecycle()
    val prioritizeSpotify by AppSettings.prioritizeSpotifyCanvas.collectAsStateWithLifecycle()
    var tokenInput by remember(currentToken) { mutableStateOf(currentToken) }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(stringResource(R.string.spotify_canvas_setup)) },
                navigationIcon = {
                    IconButton(onClick = onNavigateUp) {
                        Icon(
                            SfIcons.ArrowBack,
                            contentDescription = stringResource(R.string.back),
                        )
                    }
                },
                // Kept clear of the status bar even while the player has it hidden.
                windowInsets = stableStatusBarInsets(),
            )
        }
    ) { padding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .verticalScroll(rememberScrollState())
                .padding(padding),
        ) {
            Text(
                text = stringResource(R.string.spotify_canvas_setup_description),
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(horizontal = GROUP_INSET + 4.dp, vertical = 12.dp),
            )

            SettingsGroup(topSpacing = 6.dp) {
                SettingsRow(
                    icon = SfIcons.MotionPhotosOff,
                    title = stringResource(R.string.disable_spotify_canvas),
                    subtitle = stringResource(R.string.disable_spotify_canvas_subtitle),
                    trailing = {
                        IosSwitch(
                            checked = disableSpotify,
                            onCheckedChange = AppSettings::setDisableSpotifyCanvas,
                        )
                    },
                    onClick = { AppSettings.setDisableSpotifyCanvas(!disableSpotify) },
                )
                RowDivider()
                SettingsRow(
                    icon = SfIcons.Clock,
                    title = stringResource(R.string.spotify_canvas_auto_hide),
                    subtitle = stringResource(R.string.spotify_canvas_auto_hide_subtitle),
                    enabled = !disableSpotify,
                    trailing = {
                        IosSwitch(
                            checked = autoHidePlayer,
                            onCheckedChange = AppSettings::setSpotifyCanvasAutoHide,
                            enabled = !disableSpotify,
                        )
                    },
                    onClick = { AppSettings.setSpotifyCanvasAutoHide(!autoHidePlayer) },
                )
                RowDivider()
                SettingsRow(
                    icon = SfIcons.StarFill,
                    title = stringResource(R.string.prioritize_spotify_canvas),
                    subtitle = stringResource(R.string.prioritize_spotify_canvas_subtitle),
                    enabled = !disableSpotify,
                    trailing = {
                        IosSwitch(
                            checked = prioritizeSpotify,
                            onCheckedChange = AppSettings::setPrioritizeSpotifyCanvas,
                            enabled = !disableSpotify,
                        )
                    },
                    onClick = { AppSettings.setPrioritizeSpotifyCanvas(!prioritizeSpotify) },
                )
            }

            SettingsGroup(
                header = stringResource(R.string.spdc_token),
                footer = stringResource(R.string.spotify_canvas_setup_steps),
            ) {
                OutlinedTextField(
                    value = tokenInput,
                    onValueChange = { tokenInput = it },
                    label = { Text(stringResource(R.string.spdc_token)) },
                    singleLine = true,
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = ROW_INSET, vertical = 12.dp),
                )
                androidx.compose.material3.HorizontalDivider(
                    thickness = 0.5.dp,
                    color = MaterialTheme.colorScheme.outline,
                )
                DestructiveRow(
                    label = stringResource(R.string.save),
                    color = MaterialTheme.colorScheme.primary,
                    onClick = {
                        AppSettings.setSpotifySpdcToken(tokenInput.trim())
                        onNavigateUp()
                    },
                )
            }

            Spacer(Modifier.height(24.dp))
        }
    }
}
