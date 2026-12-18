package com.music.ondelo.desktop

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import java.io.File
import java.util.Locale
import java.util.Properties

/** How lyrics are shown, kept between launches. */
internal object LyricsSettings {
    private val file = File(System.getProperty("user.home"), ".config/sonora/lyrics.properties")
    private val saved = Properties().apply { runCatching { file.inputStream().use(::load) } }

    /** Multiplies the size that fits the window. */
    val textSizes = 0.7f..1.4f

    var textSize by mutableStateOf(saved.getProperty("textSize")?.toFloatOrNull()?.coerceIn(textSizes) ?: 1f)
        private set
    var wordByWord by mutableStateOf(saved.getProperty("wordByWord") != "false")
        private set
    var language by mutableStateOf(saved.getProperty("language")?.takeIf { code -> TranslationLanguages.any { it.first == code } } ?: systemLanguage())
        private set

    /** Milliseconds the lyrics are moved by, for the songs where they needed it. */
    private val offsets = mutableStateMapOf<String, Int>().apply {
        saved.stringPropertyNames().filter { it.startsWith("offset.") }.forEach { name ->
            saved.getProperty(name).toIntOrNull()?.let { put(name.removePrefix("offset."), it) }
        }
    }

    fun offset(songId: String): Int = offsets[songId] ?: 0

    fun changeOffset(songId: String, ms: Int) {
        val moved = ms.coerceIn(-5_000, 5_000)
        if (moved == 0) offsets.remove(songId) else offsets[songId] = moved
        save("offset.$songId", moved.takeIf { it != 0 })
    }

    fun changeTextSize(size: Float) {
        textSize = size
    }

    /** Apart from [changeTextSize], which a drag calls many times over. */
    fun keepTextSize() = save("textSize", textSize)

    fun changeWordByWord(on: Boolean) {
        wordByWord = on
        save("wordByWord", on)
    }

    fun changeLanguage(code: String) {
        language = code
        save("language", code)
    }

    private fun save(name: String, value: Any?) {
        if (value == null) saved.remove(name) else saved.setProperty(name, value.toString())
        runCatching {
            file.parentFile?.mkdirs()
            file.outputStream().use { saved.store(it, null) }
        }
    }

    private fun systemLanguage(): String {
        val locale = Locale.getDefault()
        if (locale.language == "zh") return if (locale.script == "Hant" || locale.country == "TW") "zh-TW" else "zh-CN"
        return locale.language.takeIf { code -> TranslationLanguages.any { it.first == code } } ?: "en"
    }
}

internal val TranslationLanguages = listOf(
    "en" to "English", "es" to "Español", "pt" to "Português", "fr" to "Français", "de" to "Deutsch",
    "it" to "Italiano", "nl" to "Nederlands", "pl" to "Polski", "ru" to "Русский", "uk" to "Українська",
    "tr" to "Türkçe", "ar" to "العربية", "he" to "עברית", "hi" to "हिन्दी", "bn" to "বাংলা", "id" to "Bahasa Indonesia",
    "ms" to "Bahasa Melayu", "vi" to "Tiếng Việt", "th" to "ไทย", "tl" to "Filipino", "ja" to "日本語", "ko" to "한국어",
    "zh-CN" to "简体中文", "zh-TW" to "繁體中文", "sv" to "Svenska", "no" to "Norsk", "da" to "Dansk", "fi" to "Suomi",
    "el" to "Ελληνικά", "cs" to "Čeština", "ro" to "Română", "hu" to "Magyar", "ca" to "Català", "fa" to "فارسی",
)
