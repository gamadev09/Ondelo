package com.music.ondelo.playback.chords

data class ChordEvent(val startMs: Long, val endMs: Long, val label: String, val simpleLabel: String? = null)

fun chordIndexAt(events: List<ChordEvent>, positionMs: Long): Int = -1

fun chordsAboveLines(events: List<ChordEvent>, lineStartsMs: List<Long>, offsetMs: Int = 0): List<List<ChordEvent>> = emptyList()
