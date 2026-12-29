package com.music.ondelo.desktop

import com.music.ondelo.data.YtMusicRepository
import com.music.ondelo.data.innertube.Innertube
import com.music.ondelo.data.innertube.InnerTubeXResolver
import com.music.ondelo.data.model.Account
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import java.io.File
import java.net.ServerSocket
import java.net.URI
import java.net.http.HttpClient
import java.net.http.HttpRequest
import java.net.http.HttpResponse
import java.net.http.WebSocket
import java.time.Duration
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CompletionStage
import java.util.concurrent.TimeUnit

/**
 * Desktop Google / YouTube Music session manager.
 * The app shows Google's page itself and hands the login to [connect]. Where it can't, a Chromium window is opened
 * instead and its cookies read over localhost CDP. Either way the login is kept in [DesktopSecureStore].
 */
object DesktopAuthManager {
    /** Google's sign-in, which ends at YouTube Music. */
    const val SIGN_IN = "https://accounts.google.com/ServiceLogin?ltmpl=music&service=youtube&passive=true&continue=https%3A%2F%2Fmusic.youtube.com%2F"

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    private val configDir: File
        get() = File(System.getProperty("user.home"), ".config/sonora").apply { mkdirs() }

    private val prefs: java.util.prefs.Preferences
        get() = java.util.prefs.Preferences.userRoot().node("com/music/ondelo/auth")

    private val legacyAccountFile: File get() = File(configDir, "account.txt")
    private val loginProfileDir: File get() = File(configDir, "browser-login-profile").apply { mkdirs() }

    private var loginProcess: Process? = null
    private var pollJob: Job? = null

    private val _account = MutableStateFlow<Account?>(null)
    val account: StateFlow<Account?> = _account.asStateFlow()

    private val _isSignedIn = MutableStateFlow(false)
    val isSignedIn: StateFlow<Boolean> = _isSignedIn.asStateFlow()

    private val _expired = MutableStateFlow(false)

    /** The saved login stopped working, and [account] is whose it was, where that's known. */
    val expired: StateFlow<Boolean> = _expired.asStateFlow()

    private val _busy = MutableStateFlow(false)
    val busy: StateFlow<Boolean> = _busy.asStateFlow()

    private val _statusMessage = MutableStateFlow<String?>(null)
    val statusMessage: StateFlow<String?> = _statusMessage.asStateFlow()

    init {
        Innertube.onCookieUpdated = { updated ->
            DesktopSecureStore.save(configDir, updated)
        }
        restoreSavedSession()
    }

    fun restoreSavedSession() {
        val saved = DesktopSecureStore.load(configDir) ?: return

        Innertube.cookie = saved
        _account.value = rememberedAccount()
        _expired.value = false
        _isSignedIn.value = true
        scope.launch {
            // Verify account metadata in the background; retry once on transient failure
            // and never wipe a working session just because account_menu failed once.
            var result = YtMusicRepository.account()
            if (result.isFailure) {
                delay(1500)
                if (Innertube.cookie != saved) return@launch
                result = YtMusicRepository.account()
            }
            result.onSuccess { acc ->
                remember(acc)
                _expired.value = false
                _isSignedIn.value = true
            }
        }
    }

    /** Shows the name and picture at once at the next launch, before YouTube answers. */
    private fun remember(account: Account) {
        _account.value = account
        runCatching {
            prefs.put("name", account.name)
            prefs.put("email", account.email)
            prefs.put("thumbnailUrl", account.thumbnailUrl.orEmpty())
            prefs.flush()
            legacyAccountFile.delete()
        }
    }

    private fun rememberedAccount(): Account? = runCatching {
        val name = prefs.get("name", null)
        if (!name.isNullOrBlank()) {
            val email = prefs.get("email", "")
            val picture = prefs.get("thumbnailUrl", "").ifBlank { null }
            return@runCatching Account(name, email, picture)
        }
        // One-time migration from legacy account.txt
        if (legacyAccountFile.isFile) {
            val lines = legacyAccountFile.readLines()
            if (lines.size >= 2) {
                val migrated = Account(lines[0], lines[1], lines.getOrNull(2)?.ifBlank { null })
                remember(migrated)
                return@runCatching migrated
            }
        }
        null
    }.getOrNull()

    /**
     * One-click Google Sign-In: opens a clean Chromium/Brave window straight to Google Sign-In -> YouTube Music,
     * automatically captures the session cookie the moment sign-in finishes, and closes the window.
     */
    fun startBrowserSignIn(onSuccess: () -> Unit = {}) {
        cancelSignIn()
        val browserBin = findChromiumBrowser()
        if (browserBin == null) {
            _statusMessage.value = "No Chromium-based browser found (Brave, Chrome, Chromium, Vivaldi, or Edge)."
            return
        }

        val port = ServerSocket(0).use { it.localPort }
        val loginUrl =
            "https://accounts.google.com/ServiceLogin" +
                "?ltmpl=music&service=youtube&prompt=select_account" +
                "&continue=https%3A%2F%2Fmusic.youtube.com%2F"

        _busy.value = true
        _statusMessage.value = "Sign in with Google in the window that just opened — Ondelo will connect automatically."

        pollJob = scope.launch {
            val proc = runCatching {
                ProcessBuilder(
                    browserBin,
                    "--app=$loginUrl",
                    "--user-data-dir=${loginProfileDir.absolutePath}",
                    "--remote-debugging-port=$port",
                    "--remote-allow-origins=*",
                    "--no-first-run",
                    "--no-default-browser-check",
                    "--window-size=520,720",
                ).redirectErrorStream(true).start()
            }.getOrNull()

            if (proc == null) {
                _statusMessage.value = "Failed to launch browser ($browserBin)."
                _busy.value = false
                return@launch
            }
            loginProcess = proc

            val http = HttpClient.newBuilder()
                .connectTimeout(Duration.ofSeconds(2))
                .build()

            var everConnected = false
            var missedAfterConnect = 0
            repeat(240) {
                if (!isActive) return@launch
                delay(1200)
                val wsUrl = fetchCdpWebSocketUrl(http, port)
                if (wsUrl == null) {
                    if (everConnected) {
                        missedAfterConnect++
                        if (missedAfterConnect >= 3) {
                            _statusMessage.value = "Sign-in window closed before completing."
                            _busy.value = false
                            return@launch
                        }
                    }
                    return@repeat
                }
                everConnected = true
                missedAfterConnect = 0
                val cookieHeader = fetchYouTubeCookiesViaCdp(http, wsUrl) ?: return@repeat
                if (hasAuthCookie(cookieHeader)) {
                    _statusMessage.value = "Verifying YouTube Music session…"
                    if (applyAndVerifyCookie(cookieHeader, onSuccess)) {
                        runCatching { proc.destroy() }
                        loginProcess = null
                        // Wipe temporary browser login profile so no leftover cookies remain on disk
                        scope.launch {
                            delay(500)
                            runCatching { loginProfileDir.deleteRecursively() }
                        }
                        return@launch
                    }
                }
            }

            if (_busy.value) {
                _statusMessage.value = "Sign-in window closed before completing."
                _busy.value = false
            }
        }
    }

    /**
     * macOS Safari sign-in: opens Google Sign-In -> YouTube Music in Safari and polls
     * Safari's binary cookie store (`Cookies.binarycookies`) for YouTube/Google auth
     * cookies (including HttpOnly tokens like SID/HSID/SSID/SAPISID) — automatic like Chromium.
     */
    fun startSafariSignIn(onSuccess: () -> Unit = {}) {
        cancelSignIn()
        val loginUrl =
            "https://accounts.google.com/ServiceLogin" +
                "?ltmpl=music&service=youtube&prompt=select_account" +
                "&continue=https%3A%2F%2Fmusic.youtube.com%2F"

        val safariCookieFile = File(
            System.getProperty("user.home"),
            "Library/Containers/com.apple.Safari/Data/Library/Cookies/Cookies.binarycookies",
        )

        _busy.value = true
        _statusMessage.value = "Opened YouTube Music in Safari. Sign in there — Ondelo will capture your session automatically."

        runCatching {
            ProcessBuilder("open", "-a", "Safari", loginUrl).start()
        }.onFailure {
            _statusMessage.value = "Failed to open Safari."
            _busy.value = false
            return
        }

        pollJob = scope.launch {
            var permissionWarned = false
            repeat(180) {
                if (!isActive) return@launch
                delay(1500)
                if (!safariCookieFile.exists()) return@repeat
                if (!safariCookieFile.canRead()) {
                    if (!permissionWarned) {
                        permissionWarned = true
                        _statusMessage.value = "Grant Full Disk Access to Terminal / Ondelo in System Settings -> Privacy & Security so Safari cookies can be read automatically (or paste Cookie below)."
                    }
                    return@repeat
                }
                val cookieHeader = parseSafariBinaryCookies(safariCookieFile) ?: return@repeat
                if (hasAuthCookie(cookieHeader)) {
                    _statusMessage.value = "Verifying YouTube Music session…"
                    if (applyAndVerifyCookie(cookieHeader, onSuccess)) {
                        return@launch
                    }
                }
            }
            if (_busy.value) {
                _busy.value = false
            }
        }
    }

    /**
     * Pure-Kotlin parser for macOS Safari's `Cookies.binarycookies` format.
     * Extracts all cookies (including HttpOnly) for youtube.com.
     */
    private fun parseSafariBinaryCookies(file: File): String? = runCatching {
        val bytes = file.readBytes()
        if (bytes.size < 8) return@runCatching null
        if (String(bytes, 0, 4, Charsets.US_ASCII) != "cook") return@runCatching null

        fun readBE32(off: Int): Int =
            ((bytes[off].toInt() and 0xFF) shl 24) or
                ((bytes[off + 1].toInt() and 0xFF) shl 16) or
                ((bytes[off + 2].toInt() and 0xFF) shl 8) or
                (bytes[off + 3].toInt() and 0xFF)

        fun readLE32(off: Int): Int =
            (bytes[off].toInt() and 0xFF) or
                ((bytes[off + 1].toInt() and 0xFF) shl 8) or
                ((bytes[off + 2].toInt() and 0xFF) shl 16) or
                ((bytes[off + 3].toInt() and 0xFF) shl 24)

        fun readCString(start: Int, limit: Int): String {
            var end = start
            while (end < limit && bytes[end] != 0.toByte()) end++
            return String(bytes, start, end - start, Charsets.UTF_8)
        }

        val numPages = readBE32(4)
        if (numPages <= 0 || 8 + numPages * 4 > bytes.size) return@runCatching null
        val pageSizes = IntArray(numPages) { i -> readBE32(8 + i * 4) }

        val pairs = LinkedHashMap<String, String>()
        var pageOffset = 8 + numPages * 4
        for (pageSize in pageSizes) {
            if (pageOffset + pageSize > bytes.size || pageSize < 12) break
            // Page header: 0x00000100 (4 bytes), numCookies LE32 (4 bytes)
            val numCookies = readLE32(pageOffset + 4)
            for (c in 0 until numCookies) {
                val cookieRelOffset = readLE32(pageOffset + 8 + c * 4)
                val cOff = pageOffset + cookieRelOffset
                if (cOff + 48 > pageOffset + pageSize) continue
                val cookieSize = readLE32(cOff)
                val cEnd = (cOff + cookieSize).coerceAtMost(pageOffset + pageSize)
                val urlOff = readLE32(cOff + 16)
                val nameOff = readLE32(cOff + 20)
                val valueOff = readLE32(cOff + 28)
                val domain = readCString(cOff + urlOff, cEnd).lowercase()
                if (isYouTube(domain)) {
                    val name = readCString(cOff + nameOff, cEnd)
                    val value = readCString(cOff + valueOff, cEnd)
                    if (name.isNotEmpty()) pairs[name] = value
                }
            }
            pageOffset += pageSize
        }
        pairs.entries.joinToString("; ") { "${it.key}=${it.value}" }.takeIf { it.isNotBlank() }
    }.getOrNull()

    /**
     * Signs in using a pasted Cookie header (or a "Copy as cURL" snippet from Safari Web Inspector).
     */
    fun signInWithCookie(rawInput: String, onSuccess: () -> Unit = {}) {
        val cleaned = extractCookieHeader(rawInput)
        if (cleaned.isBlank() || !hasAuthCookie(cleaned)) {
            _statusMessage.value = "Cookie is missing YouTube Music auth tokens (SAPISID). Make sure you copied the Cookie header from music.youtube.com."
            return
        }
        cancelSignIn()
        _busy.value = true
        _statusMessage.value = "Verifying YouTube Music session…"
        pollJob = scope.launch {
            val ok = applyAndVerifyCookie(cleaned, onSuccess)
            if (!ok) {
                _statusMessage.value = "Could not verify session cookie. Please sign in to music.youtube.com and copy a fresh Cookie header."
                _busy.value = false
            }
        }
    }

    private fun extractCookieHeader(raw: String): String {
        val trimmed = raw.trim()
        // Support pasting "Copy as cURL" directly from Safari/Chrome DevTools
        val curlMatch = Regex("""(?i)(?:-H|--header)\s+['"]cookie:\s*([^'"]+)['"]""").find(trimmed)
        if (curlMatch != null) return curlMatch.groupValues[1].trim()
        return trimmed.removePrefix("Cookie:").removePrefix("cookie:").trim()
    }

    /** Takes the login the sign-in page ended with. False when YouTube doesn't accept it. */
    suspend fun connect(cookies: String, onSuccess: () -> Unit): Boolean {
        _statusMessage.value = "Connecting…"
        return applyAndVerifyCookie(cookies, onSuccess).also { if (!it) _statusMessage.value = "YouTube Music hasn't accepted the sign-in yet." }
    }

    fun cancelSignIn() {
        pollJob?.cancel()
        pollJob = null
        runCatching { loginProcess?.destroy() }
        loginProcess = null
        _busy.value = false
        _statusMessage.value = null
    }

    fun signOut(onDone: () -> Unit = {}) {
        cancelSignIn()
        Innertube.cookie = null
        InnerTubeXResolver.onSessionChanged()
        _account.value = null
        _expired.value = false
        _isSignedIn.value = false
        _statusMessage.value = null
        runCatching {
            prefs.remove("name")
            prefs.remove("email")
            prefs.remove("thumbnailUrl")
            prefs.flush()
            legacyAccountFile.delete()
        }
        DesktopSecureStore.clear(configDir)
        runCatching { loginProfileDir.deleteRecursively() }
        onDone()
    }

    fun clearStatus() {
        _statusMessage.value = null
    }

    private fun findChromiumBrowser(): String? {
        val defaultExec = runCatching {
            val desktopFile = ProcessBuilder("xdg-settings", "get", "default-web-browser")
                .start().inputStream.bufferedReader().readText().trim()
            if (desktopFile.isNotBlank()) {
                val paths = listOf(
                    File(System.getProperty("user.home"), ".local/share/applications/$desktopFile"),
                    File("/usr/share/applications/$desktopFile"),
                    File("/usr/local/share/applications/$desktopFile"),
                )
                val execLine = paths.firstOrNull { it.exists() }
                    ?.readLines()
                    ?.firstOrNull { it.startsWith("Exec=") }
                    ?.removePrefix("Exec=")
                    ?.trim()
                execLine?.split(Regex("\\s+"))?.firstOrNull()?.takeIf {
                    !it.contains("firefox", ignoreCase = true) && !it.contains("zen", ignoreCase = true)
                }
            } else null
        }.getOrNull()

        val isMacOs = System.getProperty("os.name").orEmpty().lowercase().contains("mac")
        if (isMacOs) {
            val macCandidates = listOf(
                "/Applications/Brave Browser.app/Contents/MacOS/Brave Browser",
                "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
                "/Applications/Chromium.app/Contents/MacOS/Chromium",
                "/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge",
                "/Applications/Vivaldi.app/Contents/MacOS/Vivaldi",
                "/Applications/Arc.app/Contents/MacOS/Arc",
            )
            return macCandidates.firstOrNull { File(it).canExecute() }
        }

        val isWindows = System.getProperty("os.name").orEmpty().lowercase().contains("win")
        if (isWindows) {
            val programFiles = System.getenv("ProgramFiles").orEmpty()
            val programFilesX86 = System.getenv("ProgramFiles(x86)").orEmpty()
            val localAppData = System.getenv("LOCALAPPDATA").orEmpty()
            val winCandidates = listOf(
                "$programFiles\\BraveSoftware\\Brave-Browser\\Application\\brave.exe",
                "$localAppData\\BraveSoftware\\Brave-Browser\\Application\\brave.exe",
                "$programFiles\\Google\\Chrome\\Application\\chrome.exe",
                "$programFilesX86\\Google\\Chrome\\Application\\chrome.exe",
                "$localAppData\\Google\\Chrome\\Application\\chrome.exe",
                "$programFilesX86\\Microsoft\\Edge\\Application\\msedge.exe",
                "$programFiles\\Microsoft\\Edge\\Application\\msedge.exe",
                "$localAppData\\Vivaldi\\Application\\vivaldi.exe",
                "$localAppData\\Chromium\\Application\\chrome.exe",
            )
            return winCandidates.firstOrNull { it.isNotBlank() && File(it).isFile }
        }

        val candidates = listOfNotNull(defaultExec) + listOf(
            "brave-origin",
            "brave",
            "brave-browser",
            "google-chrome",
            "google-chrome-stable",
            "chromium",
            "chromium-browser",
            "vivaldi",
            "microsoft-edge",
            "/usr/bin/brave-origin",
            "/usr/bin/brave",
            "/usr/bin/google-chrome",
            "/usr/bin/chromium",
        )
        return candidates.firstOrNull { bin ->
            if (bin.startsWith("/")) {
                File(bin).canExecute()
            } else {
                runCatching { ProcessBuilder("which", bin).start().waitFor() == 0 }.getOrDefault(false)
            }
        }
    }

    private fun fetchCdpWebSocketUrl(http: HttpClient, port: Int): String? {
        // Prefer /json/version (browser-level WebSocket, stays valid across Google -> YouTube redirects),
        // falling back to /json (page-level target).
        for (endpoint in listOf("/json/version", "/json")) {
            val url = runCatching {
                val req = HttpRequest.newBuilder(URI("http://127.0.0.1:$port$endpoint"))
                    .timeout(Duration.ofSeconds(2))
                    .GET()
                    .build()
                val body = http.send(req, HttpResponse.BodyHandlers.ofString()).body()
                Regex(""""webSocketDebuggerUrl"\s*:\s*"([^"]+)"""").find(body)?.groupValues?.get(1)
            }.getOrNull()
            if (url != null) return url
        }
        return null
    }

    private fun fetchYouTubeCookiesViaCdp(http: HttpClient, wsUrl: String): String? {
        return runCatching {
            val responseFuture = CompletableFuture<String>()
            val buffer = StringBuilder()

            val ws = http.newWebSocketBuilder()
                .connectTimeout(Duration.ofSeconds(2))
                .buildAsync(
                    URI(wsUrl),
                    object : WebSocket.Listener {
                        override fun onText(webSocket: WebSocket, data: CharSequence, last: Boolean): CompletionStage<*>? {
                            buffer.append(data)
                            if (last) {
                                val full = buffer.toString()
                                buffer.clear()
                                if (full.contains(""""id":1""") || full.contains(""""cookies"""")) {
                                    responseFuture.complete(full)
                                }
                            }
                            webSocket.request(1)
                            return null
                        }
                    },
                )
                .get(3, TimeUnit.SECONDS)

            ws.sendText("""{"id":1,"method":"Storage.getCookies"}""", true).get(2, TimeUnit.SECONDS)
            val json = responseFuture.get(3, TimeUnit.SECONDS)
            runCatching { ws.sendClose(WebSocket.NORMAL_CLOSURE, "done") }

            parseCdpCookiesJson(json)
        }.getOrNull()
    }

    private fun parseCdpCookiesJson(json: String): String {
        val pairs = LinkedHashMap<String, String>()
        runCatching {
            val root = Json.parseToJsonElement(json).jsonObject
            val cookies = root["result"]?.jsonObject?.get("cookies")?.jsonArray ?: return ""
            cookies.forEach { el ->
                val obj = el.jsonObject
                val name = obj["name"]?.jsonPrimitive?.content.orEmpty()
                val value = obj["value"]?.jsonPrimitive?.content.orEmpty()
                val domain = obj["domain"]?.jsonPrimitive?.content.orEmpty().lowercase()
                if (name.isNotEmpty() && isYouTube(domain)) {
                    pairs[name] = value
                }
            }
        }
        return pairs.entries.joinToString("; ") { "${it.key}=${it.value}" }
    }

    private suspend fun applyAndVerifyCookie(cookieHeader: String, onSuccess: () -> Unit): Boolean {
        val previous = Innertube.cookie
        Innertube.cookie = cookieHeader
        val result = YtMusicRepository.account()
        return result.fold(
            onSuccess = { acc ->
                saveCookieFile(cookieHeader)
                remember(acc)
                InnerTubeXResolver.onSessionChanged()
                _expired.value = false
                _isSignedIn.value = true
                _statusMessage.value = "Signed in as ${acc.name}"
                _busy.value = false
                withContext(Dispatchers.Main) { onSuccess() }
                true
            },
            onFailure = {
                Innertube.cookie = previous
                false
            },
        )
    }

    private fun saveCookieFile(cookie: String) {
        DesktopSecureStore.save(configDir, cookie)
    }

    /** Only YouTube's own: Google's other sites use the same names for different values. */
    internal fun isYouTube(domain: String) = domain.trimStart('.').let { it == "youtube.com" || it.endsWith(".youtube.com") }

    internal fun hasAuthCookie(cookie: String): Boolean {
        return cookie.contains("SAPISID=") ||
            cookie.contains("__Secure-3PAPISID=") ||
            cookie.contains("__Secure-1PAPISID=")
    }
}
