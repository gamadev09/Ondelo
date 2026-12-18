package com.music.ondelo.tv

import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsFocusedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.music.ondelo.tv.R
import kotlin.math.roundToInt

/**
 * OLED-black waiting screen matching the Ondelo Tizen & webOS TV apps.
 */
@Composable
fun WaitingScreen(
    state: ReceiverUiState,
    onOpenSettings: () -> Unit,
) {
    val focusRequester = remember { FocusRequester() }
    LaunchedEffect(Unit) { runCatching { focusRequester.requestFocus() } }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(Color.Black),
        contentAlignment = Alignment.Center,
    ) {
        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.Center,
            modifier = Modifier.padding(horizontal = 48.dp),
        ) {
            Image(
                painter = painterResource(R.drawable.ic_logo),
                contentDescription = "Ondelo",
                modifier = Modifier.size(116.dp),
            )
            Spacer(Modifier.height(28.dp))
            Text(
                text = stringResource(R.string.tv_waiting_title),
                color = Color.White,
                fontSize = 36.sp,
                fontWeight = FontWeight.Bold,
            )
            Spacer(Modifier.height(10.dp))
            Text(
                text = stringResource(R.string.tv_waiting_hint, state.tvName),
                color = Color.White.copy(alpha = 0.65f),
                fontSize = 18.sp,
                textAlign = TextAlign.Center,
            )
            Spacer(Modifier.height(24.dp))

            val online = state.devices.isNotEmpty()
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
                modifier = Modifier
                    .clip(CircleShape)
                    .background(Color.White.copy(alpha = 0.08f))
                    .padding(horizontal = 18.dp, vertical = 9.dp),
            ) {
                Box(
                    modifier = Modifier
                        .size(8.dp)
                        .clip(CircleShape)
                        .background(if (online) Color(0xFF34D399) else Color.White.copy(alpha = 0.45f)),
                )
                Text(
                    text = if (online) stringResource(R.string.tv_ready_for, state.devices.joinToString(", ")) else stringResource(R.string.tv_looking_wifi),
                    color = Color.White.copy(alpha = 0.78f),
                    fontSize = 15.sp,
                )
            }

            Spacer(Modifier.height(28.dp))
            TvPillButton(
                label = stringResource(R.string.tv_settings),
                onClick = onOpenSettings,
                modifier = Modifier.focusRequester(focusRequester),
            )
            state.updateVersion?.let { ver ->
                Spacer(Modifier.height(16.dp))
                Text(
                    text = "Update available: v$ver · github.com/gamadev09/Ondelo",
                    color = Color(0xFF93C5FD),
                    fontSize = 14.sp,
                )
            }
        }
    }
}

/**
 * Minimal D-pad Settings screen: TV Name, Lyrics Font Size, Visual Quality (Automatic / Full / Light).
 */
@Composable
fun SettingsScreen(
    state: ReceiverUiState,
    onUpdateName: (String) -> Unit,
    onCycleFontScale: () -> Unit,
    onCycleLook: () -> Unit,
    onToggleDynamicBlur: () -> Unit,
    onBack: () -> Unit,
) {
    var editingName by remember { mutableStateOf(false) }
    var draftName by remember { mutableStateOf("") }
    val firstFocus = remember { FocusRequester() }
    val nameFieldFocus = remember { FocusRequester() }
    LaunchedEffect(Unit) { runCatching { firstFocus.requestFocus() } }
    LaunchedEffect(editingName) {
        if (editingName) runCatching { nameFieldFocus.requestFocus() }
    }

    Row(
        modifier = Modifier
            .fillMaxSize()
            .background(Color.Black)
            .padding(horizontal = 72.dp, vertical = 56.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(64.dp),
    ) {
        Column(
            modifier = Modifier.weight(0.38f),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Image(
                painter = painterResource(R.drawable.ic_logo),
                contentDescription = "Ondelo",
                modifier = Modifier.size(124.dp),
            )
            Spacer(Modifier.height(20.dp))
            Text(
                text = stringResource(R.string.tv_settings_desc),
                color = Color.White.copy(alpha = 0.65f),
                fontSize = 17.sp,
                textAlign = TextAlign.Center,
            )
        }

        Column(
            modifier = Modifier.weight(0.62f),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Text(stringResource(R.string.tv_section_this_tv), color = Color.White.copy(alpha = 0.45f), fontSize = 13.sp, fontWeight = FontWeight.SemiBold)

            if (editingName) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    OutlinedTextField(
                        value = draftName,
                        onValueChange = { draftName = it },
                        placeholder = { Text(state.tvName, color = Color.White.copy(alpha = 0.38f)) },
                        singleLine = true,
                        colors = OutlinedTextFieldDefaults.colors(
                            focusedTextColor = Color.White,
                            unfocusedTextColor = Color.White,
                            focusedBorderColor = Color.White,
                            unfocusedBorderColor = Color.White.copy(alpha = 0.35f),
                        ),
                        modifier = Modifier.weight(1f).focusRequester(nameFieldFocus),
                    )
                    TvPillButton(label = stringResource(R.string.tv_save), onClick = {
                        if (draftName.isNotBlank()) onUpdateName(draftName)
                        editingName = false
                    })
                }
            } else {
                SettingRow(
                    label = stringResource(R.string.tv_name),
                    value = state.tvName,
                    onClick = {
                        draftName = ""
                        editingName = true
                    },
                    modifier = Modifier.focusRequester(firstFocus),
                )
            }

            Spacer(Modifier.height(10.dp))
            Text(stringResource(R.string.tv_section_visuals), color = Color.White.copy(alpha = 0.45f), fontSize = 13.sp, fontWeight = FontWeight.SemiBold)

            SettingRow(
                label = stringResource(R.string.tv_lyrics_size),
                value = "${(state.lyricsFontScale * 100f).roundToInt()}%",
                onClick = onCycleFontScale,
            )
            val lookLabel = when (state.look) {
                LookSetting.AUTO -> stringResource(R.string.tv_look_auto)
                LookSetting.FULL -> stringResource(R.string.tv_look_full)
                LookSetting.LIGHT -> stringResource(R.string.tv_look_light)
            }
            SettingRow(
                label = stringResource(R.string.tv_visual_quality),
                value = lookLabel,
                onClick = onCycleLook,
            )
            SettingRow(
                label = "Dynamic Blur",
                value = if (state.dynamicBlur) "On" else "Off",
                onClick = onToggleDynamicBlur,
            )

            Spacer(Modifier.height(16.dp))
            TvPillButton(label = stringResource(R.string.tv_back), onClick = onBack)
        }
    }
}

@Composable
private fun TvPillButton(
    label: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val interaction = remember { MutableInteractionSource() }
    val focused by interaction.collectIsFocusedAsState()
    Box(
        contentAlignment = Alignment.Center,
        modifier = modifier
            .clip(CircleShape)
            .background(if (focused) Color.White else Color.White.copy(alpha = 0.14f))
            .border(
                width = if (focused) 2.dp else 1.dp,
                color = if (focused) Color.White else Color.White.copy(alpha = 0.22f),
                shape = CircleShape,
            )
            .clickable(interactionSource = interaction, indication = null, onClick = onClick)
            .padding(horizontal = 32.dp, vertical = 12.dp),
    ) {
        Text(
            text = label,
            color = if (focused) Color.Black else Color.White,
            fontSize = 17.sp,
            fontWeight = FontWeight.SemiBold,
        )
    }
}

@Composable
private fun SettingRow(
    label: String,
    value: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val interaction = remember { MutableInteractionSource() }
    val focused by interaction.collectIsFocusedAsState()
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.SpaceBetween,
        modifier = modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(14.dp))
            .background(if (focused) Color.White else Color.White.copy(alpha = 0.08f))
            .clickable(interactionSource = interaction, indication = null, onClick = onClick)
            .padding(horizontal = 22.dp, vertical = 16.dp),
    ) {
        Text(
            text = label,
            color = if (focused) Color.Black else Color.White,
            fontSize = 18.sp,
            fontWeight = FontWeight.Medium,
        )
        Spacer(Modifier.width(16.dp))
        Text(
            text = value,
            color = if (focused) Color.Black.copy(alpha = 0.72f) else Color.White.copy(alpha = 0.65f),
            fontSize = 18.sp,
            fontWeight = FontWeight.SemiBold,
        )
    }
}
