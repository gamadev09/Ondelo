package com.music.ondelo.auth

/**
 * Picks the identity to send as `onBehalfOfUser`.
 *
 * The raw value may be a single id, or two ids joined by `||` where the right
 * one is the identity actually in use (a brand account) and the left one the
 * Google account behind it. The right side wins when present.
 */
fun normalizeDataSyncId(raw: String?): String? {
    if (raw.isNullOrBlank()) return null
    val parts = raw.split("||", limit = 2)
    if (parts.size == 1) return raw
    return listOf(parts[1], parts[0]).firstOrNull { it.isNotBlank() }
}
