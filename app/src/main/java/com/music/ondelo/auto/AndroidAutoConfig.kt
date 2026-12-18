package com.music.ondelo.auto

import android.os.Bundle
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata

/**
 * Dedicated Android Auto browse configuration for Ondelo 1.0.
 *
 * Android Auto renders up to 4 root tabs on the car head-unit bar; keeping
 * Quick Picks, Liked, Downloads (offline-safe), and Playlists/Library at the
 * root ensures instant one-tap access while driving.
 */
object AndroidAutoConfig {
    const val CONTENT_STYLE_SUPPORTED_KEY = "android.media.browse.CONTENT_STYLE_SUPPORTED"
    const val CONTENT_STYLE_BROWSABLE_HINT_KEY = "android.media.browse.CONTENT_STYLE_BROWSABLE_HINT"
    const val CONTENT_STYLE_PLAYABLE_HINT_KEY = "android.media.browse.CONTENT_STYLE_PLAYABLE_HINT"
    const val CONTENT_STYLE_LIST_HINT = 1
    const val CONTENT_STYLE_GRID_HINT = 2

    fun styleBundle(browsableHint: Int = CONTENT_STYLE_GRID_HINT, playableHint: Int = CONTENT_STYLE_LIST_HINT): Bundle =
        Bundle().apply {
            putBoolean(CONTENT_STYLE_SUPPORTED_KEY, true)
            putInt(CONTENT_STYLE_BROWSABLE_HINT_KEY, browsableHint)
            putInt(CONTENT_STYLE_PLAYABLE_HINT_KEY, playableHint)
        }

    fun folder(
        mediaId: String,
        title: String,
        folderType: Int = MediaMetadata.FOLDER_TYPE_MIXED,
        gridChildren: Boolean = false,
    ): MediaItem {
        val extras = styleBundle(
            browsableHint = if (gridChildren) CONTENT_STYLE_GRID_HINT else CONTENT_STYLE_LIST_HINT,
            playableHint = CONTENT_STYLE_LIST_HINT,
        )
        return MediaItem.Builder()
            .setMediaId(mediaId)
            .setMediaMetadata(
                MediaMetadata.Builder()
                    .setTitle(title)
                    .setIsBrowsable(true)
                    .setIsPlayable(false)
                    .setFolderType(folderType)
                    .setExtras(extras)
                    .build(),
            )
            .build()
    }
}
