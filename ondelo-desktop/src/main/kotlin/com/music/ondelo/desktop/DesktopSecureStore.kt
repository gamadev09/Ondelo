package com.music.ondelo.desktop

import com.sun.jna.Memory
import com.sun.jna.Native
import com.sun.jna.Pointer
import com.sun.jna.Structure
import com.sun.jna.WString
import com.sun.jna.ptr.PointerByReference
import com.sun.jna.win32.StdCallLibrary
import java.io.File
import java.nio.charset.StandardCharsets
import java.util.Base64

/**
 * OS-native secure credential storage for the desktop YouTube Music session (no cookie files on disk):
 * - Windows: Windows Credential Manager (`advapi32.dll` `CredReadW` / `CredWriteW` / `CredDeleteW` via JNA),
 *   chunked cleanly across generic credentials when the session exceeds Windows' 2,560-byte blob limit.
 * - macOS: Login Keychain (`com.music.ondelo` / `session_cookie`) via `/usr/bin/security`.
 * - Linux: Secret Service (GNOME Keyring / KWallet) via `secret-tool`.
 */
internal object DesktopSecureStore {
    private const val SERVICE = "com.music.ondelo"
    private const val ACCOUNT = "session_cookie"
    private const val WIN_TARGET_PREFIX = "Ondelo:YouTubeMusicSession"
    private const val WIN_CHUNK_BYTES = 2000
    private const val WIN_MAX_CHUNKS = 16

    private val osName = System.getProperty("os.name").orEmpty().lowercase()
    private val isWindows = osName.contains("win")
    private val isMac = osName.contains("mac")

    private fun legacyPlaintextFile(configDir: File) = File(configDir, "session_cookie.txt")
    private fun legacyDpapiFile(configDir: File) = File(configDir, "session_cookie.dpapi")

    fun load(configDir: File): String? {
        val loaded = when {
            isWindows -> loadWindowsCredManager()
            isMac -> loadMacKeychain()
            else -> loadLinuxSecretService()
        }
        if (!loaded.isNullOrBlank()) {
            cleanupLegacyFiles(configDir)
            return loaded
        }

        // One-time migration from legacy cookie files into OS-native credential vault, then delete files.
        val legacy = (if (isWindows) loadLegacyWindowsDpapi(configDir) else null)
            ?: loadLegacyPlaintext(configDir)
            ?: return null

        if (save(configDir, legacy)) {
            cleanupLegacyFiles(configDir)
        }
        return legacy
    }

    fun save(configDir: File, secret: String): Boolean {
        val savedSecurely = when {
            isWindows -> saveWindowsCredManager(secret)
            isMac -> saveMacKeychain(secret)
            else -> saveLinuxSecretService(secret)
        }
        if (savedSecurely) {
            cleanupLegacyFiles(configDir)
        }
        return savedSecurely
    }

    fun clear(configDir: File) {
        cleanupLegacyFiles(configDir)
        when {
            isWindows -> clearWindowsCredManager()
            isMac -> runCatching {
                ProcessBuilder("/usr/bin/security", "delete-generic-password", "-s", SERVICE, "-a", ACCOUNT)
                    .redirectErrorStream(true).start().waitFor()
            }
            else -> runCatching {
                ProcessBuilder("secret-tool", "clear", "service", SERVICE, "account", ACCOUNT)
                    .redirectErrorStream(true).start().waitFor()
            }
        }
    }

    private fun cleanupLegacyFiles(configDir: File) {
        runCatching { legacyPlaintextFile(configDir).delete() }
        runCatching { legacyDpapiFile(configDir).delete() }
    }

    // --- Windows Credential Manager (native advapi32.dll via JNA — zero files on disk) ---

    private const val CRED_TYPE_GENERIC = 1
    private const val CRED_PERSIST_LOCAL_MACHINE = 2

    @Structure.FieldOrder(
        "Flags",
        "Type",
        "TargetName",
        "Comment",
        "LastWritten",
        "CredentialBlobSize",
        "CredentialBlob",
        "Persist",
        "AttributeCount",
        "Attributes",
        "TargetAlias",
        "UserName",
    )
    class CREDENTIAL : Structure {
        @JvmField var Flags: Int = 0
        @JvmField var Type: Int = CRED_TYPE_GENERIC
        @JvmField var TargetName: WString? = null
        @JvmField var Comment: WString? = null
        @JvmField var LastWritten: Long = 0
        @JvmField var CredentialBlobSize: Int = 0
        @JvmField var CredentialBlob: Pointer? = null
        @JvmField var Persist: Int = CRED_PERSIST_LOCAL_MACHINE
        @JvmField var AttributeCount: Int = 0
        @JvmField var Attributes: Pointer? = null
        @JvmField var TargetAlias: WString? = null
        @JvmField var UserName: WString? = null

        constructor() : super()
        constructor(p: Pointer) : super(p) {
            read()
        }
    }

    private interface Advapi32Cred : StdCallLibrary {
        fun CredWriteW(credential: CREDENTIAL, flags: Int): Boolean
        fun CredReadW(targetName: WString, type: Int, flags: Int, credential: PointerByReference): Boolean
        fun CredDeleteW(targetName: WString, type: Int, flags: Int): Boolean
        fun CredFree(buffer: Pointer)
    }

    private val advapi32: Advapi32Cred? by lazy {
        if (!isWindows) null else runCatching { Native.load("Advapi32", Advapi32Cred::class.java) }.getOrNull()
    }

    private fun winTarget(index: Int): String = "$WIN_TARGET_PREFIX:$index"

    private fun saveWindowsCredManager(secret: String): Boolean {
        val api = advapi32 ?: return false
        val bytes = secret.toByteArray(StandardCharsets.UTF_8)
        val chunks = mutableListOf<ByteArray>()
        var offset = 0
        while (offset < bytes.size) {
            val end = (offset + WIN_CHUNK_BYTES).coerceAtMost(bytes.size)
            chunks += bytes.copyOfRange(offset, end)
            offset = end
        }
        if (chunks.isEmpty() || chunks.size > WIN_MAX_CHUNKS) return false

        clearWindowsCredManager()

        // Store chunk count in :meta and each chunk in :0, :1, ...
        if (!writeWinCred(api, "$WIN_TARGET_PREFIX:meta", chunks.size.toString().toByteArray(StandardCharsets.UTF_8))) {
            return false
        }
        for ((index, chunk) in chunks.withIndex()) {
            if (!writeWinCred(api, winTarget(index), chunk)) {
                clearWindowsCredManager()
                return false
            }
        }
        return true
    }

    private fun writeWinCred(api: Advapi32Cred, target: String, payload: ByteArray): Boolean = runCatching {
        val mem = Memory(payload.size.toLong().coerceAtLeast(1L))
        mem.write(0, payload, 0, payload.size)
        val cred = CREDENTIAL().apply {
            Type = CRED_TYPE_GENERIC
            TargetName = WString(target)
            UserName = WString(ACCOUNT)
            Persist = CRED_PERSIST_LOCAL_MACHINE
            CredentialBlobSize = payload.size
            CredentialBlob = mem
        }
        api.CredWriteW(cred, 0)
    }.getOrDefault(false)

    private fun readWinCred(api: Advapi32Cred, target: String): ByteArray? = runCatching {
        val ref = PointerByReference()
        if (!api.CredReadW(WString(target), CRED_TYPE_GENERIC, 0, ref)) return@runCatching null
        val ptr = ref.value ?: return@runCatching null
        try {
            val cred = CREDENTIAL(ptr)
            val size = cred.CredentialBlobSize
            val blob = cred.CredentialBlob
            if (size <= 0 || blob == null) null else blob.getByteArray(0, size)
        } finally {
            api.CredFree(ptr)
        }
    }.getOrNull()

    private fun loadWindowsCredManager(): String? {
        val api = advapi32 ?: return null
        val metaBytes = readWinCred(api, "$WIN_TARGET_PREFIX:meta") ?: return null
        val count = String(metaBytes, StandardCharsets.UTF_8).trim().toIntOrNull() ?: return null
        if (count <= 0 || count > WIN_MAX_CHUNKS) return null
        val out = java.io.ByteArrayOutputStream()
        for (i in 0 until count) {
            val chunk = readWinCred(api, winTarget(i)) ?: return null
            out.write(chunk)
        }
        return out.toString(StandardCharsets.UTF_8.name()).trim().ifBlank { null }
    }

    private fun clearWindowsCredManager() {
        val api = advapi32 ?: return
        runCatching { api.CredDeleteW(WString("$WIN_TARGET_PREFIX:meta"), CRED_TYPE_GENERIC, 0) }
        for (i in 0 until WIN_MAX_CHUNKS) {
            runCatching { api.CredDeleteW(WString(winTarget(i)), CRED_TYPE_GENERIC, 0) }
        }
    }

    // --- One-time legacy Windows DPAPI migration (reads old file once so existing users stay signed in) ---

    private fun encodePowerShell(script: String): String =
        Base64.getEncoder().encodeToString(script.toByteArray(StandardCharsets.UTF_16LE))

    private fun loadLegacyWindowsDpapi(configDir: File): String? = runCatching {
        val file = legacyDpapiFile(configDir)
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
            "secret-tool", "store", "--label=Ondelo Session",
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

    private fun loadLegacyPlaintext(configDir: File): String? = runCatching {
        val f = legacyPlaintextFile(configDir)
        if (f.isFile) f.readText(StandardCharsets.UTF_8).trim().ifBlank { null } else null
    }.getOrNull()
}
