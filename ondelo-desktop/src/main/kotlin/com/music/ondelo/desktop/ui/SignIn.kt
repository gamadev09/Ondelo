package com.music.ondelo.desktop.ui

import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.music.ondelo.desktop.AppState

/**
 * Lightweight YouTube Music sign-in dialog: opens your system browser (Chrome, Edge, Brave,
 * Vivaldi, or Safari on macOS) and captures the session automatically, or lets you paste a
 * Cookie / cURL header directly — no heavy embedded WebView required.
 */
@Composable
internal fun SignInDialog(app: AppState) {
    val done = { app.signingIn = false }
    val status by app.auth.statusMessage.collectAsState()
    val busy by app.auth.busy.collectAsState()
    var pasting by remember { mutableStateOf(false) }
    var cookie by remember { mutableStateOf("") }

    Panel(
        "Sign In to YouTube Music",
        onDismiss = { app.auth.cancelSignIn(); done() },
        width = 430.dp,
    ) {
        Text(
            if (busy) {
                "Finish signing in in the browser window. Ondelo connects automatically."
            } else {
                "Sign in with your browser so your library, playlists, and Premium Quality audio stay in sync."
            },
            style = MaterialTheme.typography.bodyMedium,
            color = ink(0.7f),
        )
        PillButton(
            if (busy) "Open Browser Again" else "Sign In with Browser",
            Modifier.fillMaxWidth(),
            primary = true,
        ) {
            app.auth.startBrowserSignIn(done)
        }
        if (LocalChrome.current.macOs) {
            PillButton("Sign In with Safari", Modifier.fillMaxWidth()) {
                pasting = true
                app.auth.startSafariSignIn(done)
            }
        }
        if (pasting) {
            InputField(
                cookie,
                { cookie = it },
                "Paste Cookie header from music.youtube.com, or Copy as cURL",
                Modifier.fillMaxWidth().heightIn(min = 80.dp, max = 140.dp),
                singleLine = false,
            )
            PillButton("Connect", Modifier.fillMaxWidth(), enabled = cookie.isNotBlank()) {
                app.auth.signInWithCookie(cookie, done)
            }
        } else {
            PillButton("Paste Cookie Instead", Modifier.fillMaxWidth()) { pasting = true }
        }
        status?.takeIf { it.isNotBlank() }?.let {
            Text(it, style = MaterialTheme.typography.bodySmall, color = ink(0.75f))
        }
    }
}
