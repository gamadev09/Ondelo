package com.music.ondelo.ui.screens

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.QrCodeScanner
import androidx.compose.material.icons.rounded.Tv
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.music.ondelo.auth.PhoneTizenBridgeServer
import com.music.ondelo.auth.TvPairingCrypto
import com.music.ondelo.ui.components.AlertAction
import com.music.ondelo.ui.components.AlertRule
import com.music.ondelo.ui.components.AlertScaffold
import dev.chrisbanes.haze.HazeState
import kotlinx.coroutines.launch

/**
 * Encrypted pairing confirmation for Sonora TV.
 *
 * There is no scanner in the app: the TV's QR code is a `sonora://tv-pair?...`
 * link, so the phone's own camera opens it straight into this dialog with the
 * request filled in. Opened from Settings → Account → Pair with TV instead, it
 * says how to do that, and keeps the Wi-Fi bridge a Samsung TV pairs through.
 */
@Composable
fun TvPairDialog(
    initialRequest: TvPairingCrypto.TvPairRequest?,
    accountLabel: String?,
    signedIn: Boolean,
    onDismiss: () -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()

    val request = initialRequest
    var sending by remember { mutableStateOf(false) }
    var errorMessage by remember { mutableStateOf<String?>(null) }
    var pairedSuccess by remember { mutableStateOf(false) }

    // On-demand local Wi-Fi bridge for Samsung Tizen TVs (stays alive once paired so TV can stream audio)
    val phoneLanIp = remember { PhoneTizenBridgeServer.getLocalIpv4() }
    DisposableEffect(signedIn) {
        if (signedIn) {
            PhoneTizenBridgeServer.start(context) {
                scope.launch { pairedSuccess = true }
            }
        }
        onDispose {
            if (!pairedSuccess) {
                PhoneTizenBridgeServer.stop()
            }
        }
    }

    val sendToTv: (TvPairingCrypto.TvPairRequest) -> Unit = { req ->
        sending = true
        errorMessage = null
        scope.launch {
            val result = TvPairingCrypto.sendActiveSessionToTv(context, req)
            sending = false
            result.onSuccess {
                PhoneTizenBridgeServer.markPaired(context)
                pairedSuccess = true
            }.onFailure { err ->
                errorMessage = err.message ?: "Could not reach Ondelo TV on your Wi-Fi."
            }
        }
    }

    Dialog(
        onDismissRequest = { if (!sending) onDismiss() },
        properties = DialogProperties(usePlatformDefaultWidth = false),
    ) {
        AlertScaffold(
            hazeState = remember { HazeState() },
            onDismiss = { if (!sending) onDismiss() },
            frosted = false,
        ) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 16.dp, vertical = 19.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Icon(
                    imageVector = Icons.Rounded.Tv,
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.onSurface,
                    modifier = Modifier.size(26.dp),
                )
                Text(
                    text = when {
                        pairedSuccess -> "Paired with Ondelo TV"
                        request != null -> "Sign In to Ondelo TV?"
                        else -> "Pair with Ondelo TV"
                    },
                    style = MaterialTheme.typography.bodyLarge.copy(fontWeight = FontWeight.W600),
                    color = MaterialTheme.colorScheme.onSurface,
                    textAlign = TextAlign.Center,
                )
                when {
                    pairedSuccess -> {
                        Text(
                            "Your account was sent securely to Ondelo TV over your local Wi-Fi.",
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            textAlign = TextAlign.Center,
                        )
                    }
                    !signedIn -> {
                        Text(
                            "Sign in to your YouTube Music account on this phone first, then scan the QR code on Ondelo TV.",
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            textAlign = TextAlign.Center,
                        )
                    }
                    request != null -> {
                        val who = accountLabel?.takeIf { it.isNotBlank() } ?: "your signed-in account"
                        Text(
                            "Sign in to Ondelo TV at ${request.host} as $who? Your session is encrypted end-to-end with a single-use key from the QR code.",
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            textAlign = TextAlign.Center,
                        )
                    }
                    else -> {
                        Icon(
                            imageVector = Icons.Rounded.QrCodeScanner,
                            contentDescription = null,
                            modifier = Modifier.size(38.dp),
                            tint = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                        Text(
                            "Scan the QR code on Ondelo TV with your phone's camera. Ondelo opens to confirm.",
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            textAlign = TextAlign.Center,
                        )
                        if (phoneLanIp != null) {
                            Text(
                                "Samsung TV? Keep this open and press Connect on Wi-Fi on the TV ($phoneLanIp).",
                                style = MaterialTheme.typography.labelMedium,
                                color = MaterialTheme.colorScheme.primary,
                                textAlign = TextAlign.Center,
                            )
                        }
                    }
                }
                if (sending) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        CircularProgressIndicator(modifier = Modifier.size(18.dp), strokeWidth = 2.dp)
                        Spacer(Modifier.width(10.dp))
                        Text(
                            "Encrypting and sending to TV…",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
                errorMessage?.let { err ->
                    Text(
                        text = err,
                        color = MaterialTheme.colorScheme.error,
                        style = MaterialTheme.typography.bodySmall,
                        textAlign = TextAlign.Center,
                    )
                }
            }
            AlertRule()
            when {
                pairedSuccess -> AlertAction(label = "Done", emphasised = true, onClick = onDismiss)
                !signedIn -> AlertAction(label = "OK", emphasised = true, onClick = onDismiss)
                request != null -> {
                    AlertAction(
                        label = "Sign In on TV",
                        emphasised = true,
                        enabled = !sending,
                        onClick = { sendToTv(request) },
                    )
                    AlertRule()
                    AlertAction(
                        label = "Cancel",
                        emphasised = false,
                        enabled = !sending,
                        onClick = onDismiss,
                    )
                }
                else -> AlertAction(
                    label = "Cancel",
                    emphasised = false,
                    enabled = !sending,
                    onClick = onDismiss,
                )
            }
        }
    }
}
