package com.music.ondelo.ui.screens

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.QrCodeScanner
import androidx.compose.material.icons.rounded.Tv
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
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
import androidx.compose.ui.unit.dp
import com.music.ondelo.auth.PhoneTizenBridgeServer
import com.music.ondelo.auth.TvPairingCrypto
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
                errorMessage = err.message ?: "Could not reach Sonora TV on your Wi-Fi."
            }
        }
    }

    AlertDialog(
        onDismissRequest = { if (!sending) onDismiss() },
        icon = { Icon(Icons.Rounded.Tv, contentDescription = null) },
        title = {
            Text(
                when {
                    pairedSuccess -> "Paired with Sonora TV"
                    request != null -> "Sign In to Sonora TV?"
                    else -> "Pair with Sonora TV"
                },
            )
        },
        text = {
            Column(
                verticalArrangement = Arrangement.spacedBy(12.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                when {
                    pairedSuccess -> {
                        Text(
                            "Your account was sent securely to Sonora TV over your local Wi-Fi.",
                            style = MaterialTheme.typography.bodyMedium,
                        )
                    }
                    !signedIn -> {
                        Text(
                            "Sign in to your YouTube Music account on this phone first, then scan the QR code on Sonora TV.",
                            style = MaterialTheme.typography.bodyMedium,
                        )
                    }
                    request != null -> {
                        val who = accountLabel?.takeIf { it.isNotBlank() } ?: "your signed-in account"
                        Text(
                            "Sign in to Sonora TV at ${request.host} as $who? Your session is encrypted end-to-end with a single-use key from the QR code.",
                            style = MaterialTheme.typography.bodyMedium,
                        )
                    }
                    else -> {
                        Icon(
                            imageVector = Icons.Rounded.QrCodeScanner,
                            contentDescription = null,
                            modifier = Modifier.size(40.dp),
                            tint = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                        Text(
                            "Scan the QR code on Sonora TV with your phone's camera. Sonora opens to confirm.",
                            style = MaterialTheme.typography.bodyMedium,
                        )
                        if (phoneLanIp != null) {
                            Text(
                                "Samsung TV? Keep this open and press Connect on Wi-Fi on the TV ($phoneLanIp).",
                                style = MaterialTheme.typography.labelMedium,
                                color = MaterialTheme.colorScheme.primary,
                            )
                        }
                    }
                }
                if (sending) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        CircularProgressIndicator(modifier = Modifier.size(18.dp), strokeWidth = 2.dp)
                        Spacer(Modifier.width(10.dp))
                        Text("Encrypting and sending to TV…", style = MaterialTheme.typography.bodySmall)
                    }
                }
                errorMessage?.let { err ->
                    Text(
                        text = err,
                        color = MaterialTheme.colorScheme.error,
                        style = MaterialTheme.typography.bodySmall,
                    )
                }
            }
        },
        confirmButton = {
            when {
                pairedSuccess -> TextButton(onClick = onDismiss) { Text("Done") }
                !signedIn -> TextButton(onClick = onDismiss) { Text("OK") }
                request != null -> TextButton(
                    enabled = !sending,
                    onClick = { sendToTv(request) },
                ) { Text("Sign In on TV") }
            }
        },
        dismissButton = {
            if (!pairedSuccess) {
                TextButton(enabled = !sending, onClick = onDismiss) { Text("Cancel") }
            }
        },
    )
}
