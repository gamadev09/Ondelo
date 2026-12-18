package com.music.ondelo.desktop

import java.io.File
import java.nio.charset.StandardCharsets
import java.util.Base64

/**
 * OS-native secure storage for the desktop YouTube Music session cookie:
 * - Windows: DPAPI (`ProtectedData`, `CurrentUser` scope) stored as Base64 in `session_cookie.dpapi`
 * - macOS: Login Keychain (`com.music.ondelo` / `session_cookie`) via `/usr/bin/security`
 * - Linux: Secret Service (GNOME Keyring / KWallet) via `secret-tool`, falling back to `0600` file
 */
internal object DesktopSecureStore {
    private const val SERVICE = "com.music.ondelo"
    private const val ACCOUNT = "session_cookie"

    private val osName = System.getProperty("os.name").orEmpty().lowercase()
    private val isWindows = osName.contains("win")
    private val isMac = osName.contains("mac")

    private fun legacyPlaintextFile(configDir: File) = File(configDir, "session_cookie.txt")
    private fun dpapiFile(configDir: File) = File(configDir, "session_cookie.dpapi")

    fun load(configDir: File): String? {
        val loaded = when {
            isWindows -> loadWindowsDpapi(configDir)
            isMac -> loadMacKeychain()
            else -> loadLinuxSecretService() ?: loadLegacyPlaintext(configDir)
        }
        if (!loaded.isNullOrBlank()) return loaded

        // One-time migration from legacy plaintext file into OS-native encrypted store
        val legacy = loadLegacyPlaintext(configDir) ?: return null
        if (save(configDir, legacy)) {
            runCatching { legacyPlaintextFile(configDir).delete() }
        }
        return legacy
    }

    fun save(configDir: File, secret: String): Boolean {
        val savedSecurely = when {
            isWindows -> saveWindowsDpapi(configDir, secret)
            isMac -> saveMacKeychain(secret)
            else -> saveLinuxSecretService(secret)
        }
        if (savedSecurely) {
            runCatching { legacyPlaintextFile(configDir).delete() }
            return true
        }
        // Fallback if the OS keystore/DPAPI is unavailable so the session is never silently lost.
        return saveLegacyPlaintext(configDir, secret)
    }

    fun clear(configDir: File) {
        runCatching { legacyPlaintextFile(configDir).delete() }
        runCatching { dpapiFile(configDir).delete() }
        if (isMac) {
            runCatching {
                ProcessBuilder("/usr/bin/security", "delete-generic-password", "-s", SERVICE, "-a", ACCOUNT)
                    .redirectErrorStream(true).start().waitFor()
            }
        } else if (!isWindows) {
            runCatching {
                ProcessBuilder("secret-tool", "clear", "service", SERVICE, "account", ACCOUNT)
                    .redirectErrorStream(true).start().waitFor()
            }
        }
    }

    // --- Windows DPAPI (CurrentUser scope, secret passed via stdin, script via -EncodedCommand) ---

    private fun encodePowerShell(script: String): String =
        Base64.getEncoder().encodeToString(script.toByteArray(StandardCharsets.UTF_16LE))

    private fun saveWindowsDpapi(configDir: File, secret: String): Boolean = runCatching {
        val script = """
            Add-Type -AssemblyName System.Security
            ${'$'}plain = [Console]::In.ReadToEnd()
            ${'$'}bytes = [System.Text.Encoding]::UTF8.GetBytes(${'$'}plain)
            ${'$'}enc = [System.Security.Cryptography.ProtectedData]::Protect(${'$'}bytes, ${'$'}null, [System.Security.Cryptography.DataProtectionScope]::CurrentUser)
            [Console]::Out.Write([Convert]::ToBase64String(${'$'}enc))
        """.trimIndent()
        val proc = ProcessBuilder("powershell.exe", "-NoProfile", "-NonInteractive", "-EncodedCommand", encodePowerShell(script))
            .redirectErrorStream(false)
            .start()
        proc.outputStream.use { it.write(secret.toByteArray(StandardCharsets.UTF_8)) }
        val b64 = proc.inputStream.bufferedReader(StandardCharsets.UTF_8).readText().trim()
        if (proc.waitFor() == 0 && b64.isNotBlank()) {
            dpapiFile(configDir).writeText(b64, StandardCharsets.UTF_8)
            true
        } else {
            false
        }
    }.getOrDefault(false)

    private fun loadWindowsDpapi(configDir: File): String? = runCatching {
        val file = dpapiFile(configDir)
        if (!file.isFile) return null
        val b64 = file.readText(StandardCharsets.UTF_8).trim()
        if (b64.isBlank()) return null
        val script = """
            Add-Type -AssemblyName System.Security
            ${'$'}b64 = [Console]::In.ReadToEnd().Trim()
            ${'$'}enc = [Convert]::FromBase64String(${'$'}b64)
            ${'$'}dec = [System.Security.Cryptography.ProtectedData]::Unprotect(${'$'}enc, ${'$'}null, [System.Security.Cryptography.DataProtectionScope]::CurrentUser)
            [Console]::Out.Write([System.Text.Encoding]::UTF8.GetString(${'$'}dec))
        """.trimIndent()
        val proc = ProcessBuilder("powershell.exe", "-NoProfile", "-NonInteractive", "-EncodedCommand", encodePowerShell(script))
            .redirectErrorStream(false)
            .start()
        proc.outputStream.use { it.write(b64.toByteArray(StandardCharsets.UTF_8)) }
        val plain = proc.inputStream.bufferedReader(StandardCharsets.UTF_8).readText().trim()
        if (proc.waitFor() == 0 && plain.isNotBlank()) plain else null
    }.getOrNull()

    // --- macOS Keychain ---

    private fun saveMacKeychain(secret: String): Boolean = runCatching {
        val proc = ProcessBuilder(
            "/usr/bin/security", "add-generic-password",
            "-U", "-s", SERVICE, "-a", ACCOUNT, "-w", secret,
        ).redirectErrorStream(true).start()
        proc.waitFor() == 0
    }.getOrDefault(false)

    private fun loadMacKeychain(): String? = runCatching {
        val proc = ProcessBuilder(
            "/usr/bin/security", "find-generic-password",
            "-s", SERVICE, "-a", ACCOUNT, "-w",
        ).redirectErrorStream(false).start()
        val out = proc.inputStream.bufferedReader(StandardCharsets.UTF_8).readText().trim()
        if (proc.waitFor() == 0 && out.isNotBlank()) out else null
    }.getOrNull()

    // --- Linux Secret Service (GNOME Keyring / KWallet via secret-tool) ---

    private fun saveLinuxSecretService(secret: String): Boolean = runCatching {
        val proc = ProcessBuilder(
            "secret-tool", "store", "--label=Sonora Session",
            "service", SERVICE, "account", ACCOUNT,
        ).redirectErrorStream(true).start()
        proc.outputStream.use { it.write(secret.toByteArray(StandardCharsets.UTF_8)) }
        proc.waitFor() == 0
    }.getOrDefault(false)

    private fun loadLinuxSecretService(): String? = runCatching {
        val proc = ProcessBuilder(
            "secret-tool", "lookup",
            "service", SERVICE, "account", ACCOUNT,
        ).redirectErrorStream(false).start()
        val out = proc.inputStream.bufferedReader(StandardCharsets.UTF_8).readText().trim()
        if (proc.waitFor() == 0 && out.isNotBlank()) out else null
    }.getOrNull()

    // --- Legacy 0600 plaintext fallback (Linux headless only) ---

    private fun loadLegacyPlaintext(configDir: File): String? = runCatching {
        val f = legacyPlaintextFile(configDir)
        if (f.isFile) f.readText(StandardCharsets.UTF_8).trim().ifBlank { null } else null
    }.getOrNull()

    private fun saveLegacyPlaintext(configDir: File, secret: String): Boolean = runCatching {
        val f = legacyPlaintextFile(configDir)
        f.writeText(secret, StandardCharsets.UTF_8)
        f.setReadable(false, false)
        f.setReadable(true, true)
        f.setWritable(false, false)
        f.setWritable(true, true)
        true
    }.getOrDefault(false)
}
