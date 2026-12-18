package com.music.ondelo.data.model

/**
 * Rows of an imported Spotify playlist start with a placeholder id until a
 * matching YouTube Music track is found. Pending rows use the first prefix,
 * rows where the search found nothing use the second. Neither is playable.
 */
const val SPOTIFY_PENDING_PREFIX = "sp:"
const val SPOTIFY_MISSING_PREFIX = "sp-miss:"

val Song.isMatchPending: Boolean get() = videoId.startsWith(SPOTIFY_PENDING_PREFIX)

val Song.isMatchMissing: Boolean get() = videoId.startsWith(SPOTIFY_MISSING_PREFIX)

val Song.isUnresolvedSpotify: Boolean get() = isMatchPending || isMatchMissing
