package com.music.ondelo.desktop

import java.io.File

/**
 * Resolves external desktop binaries (`mpv`, `ffmpeg`), preferring executables bundled
 * via Compose Desktop's `appResourcesRootDir` (`sonora-desktop/resources/<os>/`) and
 * falling back to `PATH`.
 */
internal object DesktopBinaries {
    private val osName = System.getProperty("os.name").orEmpty().lowercase()
    private val isWindows = osName.contains("win")
    private val isMacOs = osName.contains("mac")

    val mpv: String by lazy { resolve("mpv") }
    val ffmpeg: String by lazy { resolve("ffmpeg") }

    private fun resolve(name: String): String {
        val exeName = if (isWindows) "$name.exe" else name
        val candidates = buildList {
            System.getProperty("compose.application.resources.dir")
                ?.takeIf { it.isNotBlank() }
                ?.let { dir ->
                    add(File(dir, exeName))
                    add(File(dir, "bin/$exeName"))
                    if (isMacOs) {
                        add(File(dir, "mpv.app/Contents/MacOS/$exeName"))
                    }
                }
            if (isWindows) {
                add(File("sonora-desktop/resources/windows/$exeName"))
                add(File("sonora-desktop/resources/windows/bin/$exeName"))
                add(File("resources/windows/$exeName"))
                add(File("resources/windows/bin/$exeName"))
            } else if (isMacOs) {
                val arch = System.getProperty("os.arch").orEmpty().lowercase()
                val archDir = if (arch.contains("aarch64") || arch.contains("arm64")) "macos-arm64" else "macos-x64"
                for (prefix in listOf("sonora-desktop/resources", "resources")) {
                    add(File("$prefix/$archDir/$exeName"))
                    add(File("$prefix/$archDir/bin/$exeName"))
                    add(File("$prefix/$archDir/mpv.app/Contents/MacOS/$exeName"))
                    add(File("$prefix/macos/$exeName"))
                    add(File("$prefix/macos/bin/$exeName"))
                    add(File("$prefix/macos/mpv.app/Contents/MacOS/$exeName"))
                }
                add(File("/opt/homebrew/bin/$exeName"))
                add(File("/usr/local/bin/$exeName"))
                add(File("/Applications/mpv.app/Contents/MacOS/$exeName"))
            }
        }
        val found = candidates.firstOrNull { it.isFile && it.canExecute() }
            ?: candidates.firstOrNull { it.isFile }?.also { file ->
                if (!isWindows && !file.canExecute()) {
                    runCatching { file.setExecutable(true, false) }
                }
            }
        return found?.absolutePath ?: name
    }
}
