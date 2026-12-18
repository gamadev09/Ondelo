package com.music.ondelo.data.lyrics

/** True for bracketed section labels such as `[Chorus]` or `[Verse 2: Name]`, which are not sung. */
fun isGeniusSectionHeader(text: String): Boolean {
    val t = text.trim()
    if (t.length < 3 || t.length > 60) return false
    return t.first() == '[' && t.last() == ']'
}
