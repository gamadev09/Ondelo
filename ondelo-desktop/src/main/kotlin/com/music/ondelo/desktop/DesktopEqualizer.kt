package com.music.ondelo.desktop

import com.music.ondelo.playback.EqLayout
import com.music.ondelo.playback.EqualizerPreset
import com.music.ondelo.playback.manualCurve
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import java.io.File
import java.util.Locale
import kotlin.math.abs

/**
 * Persistent 7-band parametric equaliser for Desktop, sharing the exact same
 * bands, shelves, and 16 presets as Android ([EqLayout], [EqualizerPreset]).
 * Drives mpv's live `af` filter graph without restarting playback.
 */
object DesktopEqualizer {
    val bandLabels = listOf("60 Hz", "150 Hz", "400 Hz", "1 kHz", "2.5 kHz", "6 kHz", "14 kHz")

    private val file: File
        get() = File(System.getProperty("user.home"), ".config/sonora/equalizer.txt")

    private val _enabled = MutableStateFlow(false)
    val enabled: StateFlow<Boolean> = _enabled.asStateFlow()

    private val _bands = MutableStateFlow(EqualizerPreset.FLAT.bands)
    val bands: StateFlow<List<Float>> = _bands.asStateFlow()

    private val _preset = MutableStateFlow(EqualizerPreset.FLAT)
    val preset: StateFlow<EqualizerPreset> = _preset.asStateFlow()

    var onChanged: ((String) -> Unit)? = null

    init {
        load()
    }

    fun setEnabled(on: Boolean) {
        if (_enabled.value == on) return
        _enabled.value = on
        save()
        onChanged?.invoke(mpvAfFilter())
    }

    fun applyPreset(preset: EqualizerPreset) {
        if (preset == EqualizerPreset.CUSTOM) return
        _bands.value = preset.bands
        _preset.value = preset
        if (!_enabled.value && preset != EqualizerPreset.FLAT) _enabled.value = true
        save()
        onChanged?.invoke(mpvAfFilter())
    }

    fun setBand(index: Int, db: Float) {
        if (index !in 0 until EqLayout.MANUAL_COUNT) return
        val clamped = db.coerceIn(-EqLayout.MANUAL_RANGE_DB, EqLayout.MANUAL_RANGE_DB)
        val updated = _bands.value.toMutableList()
        while (updated.size < EqLayout.MANUAL_COUNT) updated.add(0f)
        updated[index] = clamped
        _bands.value = updated
        _preset.value = EqualizerPreset.matching(updated)
        if (!_enabled.value) _enabled.value = true
        save()
        onChanged?.invoke(mpvAfFilter())
    }

    fun reset() {
        _bands.value = EqualizerPreset.FLAT.bands
        _preset.value = EqualizerPreset.FLAT
        save()
        onChanged?.invoke(mpvAfFilter())
    }

    /** Builds mpv's `lavfi=[...]` audio filter string, or empty when bypassed/flat. */
    fun mpvAfFilter(): String {
        if (!_enabled.value) return ""
        val current = _bands.value
        if (current.all { abs(it) < 0.05f }) return ""

        val filters = mutableListOf<String>()
        val curve = manualCurve(current)
        if (curve.preampDb < -0.05f) {
            filters += String.format(Locale.US, "volume=%.2fdB", curve.preampDb)
        }
        EqLayout.MANUAL_BANDS_HZ.forEachIndexed { i, hz ->
            val g = current.getOrElse(i) { 0f }
            if (abs(g) >= 0.05f) {
                filters += when (i) {
                    0 -> String.format(Locale.US, "lowshelf=f=%.0f:t=q:w=0.707:g=%.2f", hz, g)
                    EqLayout.MANUAL_BANDS_HZ.lastIndex -> String.format(Locale.US, "highshelf=f=%.0f:t=q:w=0.707:g=%.2f", hz, g)
                    else -> String.format(Locale.US, "equalizer=f=%.0f:t=q:w=%.2f:g=%.2f", hz, EqLayout.MANUAL_Q, g)
                }
            }
        }
        return if (filters.isEmpty()) "" else "lavfi=[${filters.joinToString(",")}]"
    }

    fun presetLabel(preset: EqualizerPreset): String = when (preset) {
        EqualizerPreset.FLAT -> "Flat"
        EqualizerPreset.ACOUSTIC -> "Acoustic"
        EqualizerPreset.BASS_BOOST -> "Bass Boost"
        EqualizerPreset.BASS_CUT -> "Bass Cut"
        EqualizerPreset.VOCAL -> "Vocal"
        EqualizerPreset.TREBLE_BOOST -> "Treble Boost"
        EqualizerPreset.TREBLE_CUT -> "Treble Cut"
        EqualizerPreset.LOUDNESS -> "Loudness"
        EqualizerPreset.SPOKEN_WORD -> "Spoken Word"
        EqualizerPreset.ELECTRONIC -> "Electronic"
        EqualizerPreset.ROCK -> "Rock"
        EqualizerPreset.HIP_HOP -> "Hip-Hop"
        EqualizerPreset.JAZZ -> "Jazz"
        EqualizerPreset.CLASSICAL -> "Classical"
        EqualizerPreset.SMALL_SPEAKERS -> "Small Speakers"
        EqualizerPreset.LATE_NIGHT -> "Late Night"
        EqualizerPreset.CUSTOM -> "Custom"
    }

    private fun load() {
        runCatching {
            if (!file.exists()) return
            val lines = file.readLines()
            _enabled.value = lines.getOrNull(0)?.trim() == "1"
            val parsed = lines.getOrNull(1)?.split(",")?.mapNotNull { it.trim().toFloatOrNull() }
            if (parsed != null && parsed.size == EqLayout.MANUAL_COUNT) {
                _bands.value = parsed
                _preset.value = EqualizerPreset.matching(parsed)
            }
        }
    }

    private fun save() {
        runCatching {
            file.parentFile?.mkdirs()
            val enabledFlag = if (_enabled.value) "1" else "0"
            val gains = _bands.value.joinToString(",") { String.format(Locale.US, "%.2f", it) }
            file.writeText("$enabledFlag\n$gains")
        }
    }
}
