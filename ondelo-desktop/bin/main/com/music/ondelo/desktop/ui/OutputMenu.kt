package com.music.ondelo.desktop.ui

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Cast
import androidx.compose.material.icons.rounded.Computer
import androidx.compose.material.icons.rounded.Speaker
import androidx.compose.material.icons.rounded.Tv
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntRect
import androidx.compose.ui.unit.dp
import kotlin.math.roundToInt
import com.music.ondelo.desktop.AppState
import com.music.ondelo.desktop.DesktopNetworkOutputDiscovery
import com.music.ondelo.desktop.NetworkOutputDevice
import com.music.ondelo.desktop.playback.airplay.AirPlayAuthRequiredException
import com.music.ondelo.desktop.playback.airplay.DesktopAirPlayController
import com.music.ondelo.desktop.playback.cast.DesktopCastController
import com.music.ondelo.desktop.playback.dlna.DesktopDlnaController
import com.music.ondelo.desktop.playback.dlna.DlnaDevice
import com.music.ondelo.desktop.playback.dlna.SonoraTvBridge
import com.music.ondelo.ui.icons.BitChordIcons

/** Where the sound goes: this computer's outputs, then whatever answers on the network. */
@Composable
internal fun OutputButton(app: AppState, size: Dp, showsVolume: Boolean = false) {
    var open by remember { mutableStateOf(false) }
    var anchorBounds by remember { mutableStateOf(IntRect.Zero) }
    var outputs by remember { mutableStateOf<List<Pair<String, String>>>(emptyList()) }
    var found by remember { mutableStateOf<List<NetworkOutputDevice>>(emptyList()) }
    var searching by remember { mutableStateOf(false) }
    val airPlay by DesktopAirPlayController.state.collectAsState()
    val dlna by DesktopDlnaController.state.collectAsState()
    val cast by DesktopCastController.state.collectAsState()
    val sonoraTvs by SonoraTvBridge.tvs.collectAsState()
    val away = airPlay.connected || dlna.connected || cast.connected

    LaunchedEffect(open) {
        if (!open) return@LaunchedEffect
        outputs = app.player.audioDevices()
        searching = true
        found = DesktopNetworkOutputDiscovery.discoverDevices()
        searching = false
    }

    Box(
        Modifier.onGloballyPositioned { coords ->
            val r = coords.boundsInRoot()
            anchorBounds = IntRect(r.left.roundToInt(), r.top.roundToInt(), r.right.roundToInt(), r.bottom.roundToInt())
        },
    ) {
        IconAction(BitChordIcons.AirPlay, "Output", size = size, active = away || open) { open = true }
        GlassMenu(open, onDismiss = { open = false }, anchorBounds = anchorBounds, width = 270.dp) {
            if (showsVolume) {
                VolumeSlider(app, Modifier.fillMaxWidth().padding(horizontal = 12.dp))
                MenuDivider()
            }
            MenuRow("This Computer", Icons.Rounded.Computer, checked = !away && app.output == "auto") { app.playThrough("auto"); open = false }
            outputs.forEach { (name, label) ->
                MenuRow(label, Icons.Rounded.Speaker, checked = !away && app.output == name) { app.playThrough(name); open = false }
            }
            MenuDivider()
            // Sonora TV on a paired Samsung TV: lyrics and animated artwork on its screen.
            val tvs = sonoraTvs.filter { it.online }
            tvs.forEach { tv ->
                val udn = "sonora-tv:${tv.host}"
                val isConnected = dlna.connectedUdn == udn
                val isConnecting = dlna.connectingUdn == udn
                MenuRow(tv.name, Icons.Rounded.Tv, detail = if (isConnecting) "Connecting…" else "Ondelo TV", checked = isConnected) {
                    if (isConnected) {
                        app.player.disconnectNetworkOutput()
                    } else {
                        app.player.castToNetworkDevice(
                            NetworkOutputDevice(
                                id = udn,
                                name = tv.name,
                                protocol = "DLNA",
                                host = tv.host,
                                port = SonoraTvBridge.PORT,
                                dlnaDevice = DlnaDevice(
                                    udn = udn,
                                    name = tv.name,
                                    host = tv.host,
                                    avControlUrl = "",
                                    rcControlUrl = null,
                                    location = "",
                                    sonoraTv = true,
                                ),
                            ),
                        )
                    }
                    open = false
                }
            }
            if (tvs.isNotEmpty()) MenuDivider()
            val problem = airPlay.error ?: dlna.error ?: cast.error
            MenuCaption(
                problem ?: if (searching) "Looking for speakers and TVs…" else if (found.isEmpty()) "No AirPlay, Cast or DLNA devices found" else "On your network",
                color = if (problem != null) Danger else ink(0.55f),
            )
            found.forEach { device ->
                val connected = when (device.protocol) {
                    "AirPlay" -> airPlay.connectedHost == device.host
                    "DLNA" -> dlna.connectedUdn != null && dlna.connectedUdn == device.dlnaDevice?.udn
                    else -> cast.connectedId != null && cast.connectedId == device.castDevice?.id
                }
                val connecting = when (device.protocol) {
                    "AirPlay" -> airPlay.connectingHost == device.host
                    "DLNA" -> dlna.connectingUdn != null && dlna.connectingUdn == device.dlnaDevice?.udn
                    else -> cast.connectingId != null && cast.connectingId == device.castDevice?.id
                }
                val icon = when (device.protocol) {
                    "AirPlay" -> BitChordIcons.AirPlay
                    "DLNA" -> Icons.Rounded.Tv
                    else -> Icons.Rounded.Cast
                }
                MenuRow(device.name, icon, detail = if (connecting) "Connecting…" else device.protocol, checked = connected) {
                    app.player.castToNetworkDevice(device)
                    open = false
                }
            }
        }
    }
}

/** An AirPlay speaker asking for the code on its screen, or its password. */
@Composable
internal fun AirPlayPrompt() {
    val prompt = DesktopAirPlayController.pairingPrompt.collectAsState().value ?: return
    val pin = prompt.kind == AirPlayAuthRequiredException.Kind.PIN
    var secret by remember(prompt) { mutableStateOf("") }
    val connect = { if (secret.isNotBlank()) DesktopAirPlayController.submitPairingSecret(secret) }
    Panel(prompt.name, onDismiss = DesktopAirPlayController::cancelPairingPrompt) {
        Text(if (pin) "Enter the code it shows." else "Enter its password.", style = MaterialTheme.typography.bodyMedium, color = ink(0.7f))
        InputField(secret, { secret = it }, if (pin) "Code" else "Password", Modifier.fillMaxWidth(), focusAtStart = true, hidden = !pin, onSubmit = connect)
        PillButton("Connect", Modifier.fillMaxWidth(), primary = true, enabled = secret.isNotBlank(), onClick = connect)
    }
}
