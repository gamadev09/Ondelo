package com.music.ondelo.desktop

import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import com.music.ondelo.data.settings.LibrarySort
import com.music.ondelo.ui.AppUiHost
import kotlinx.coroutines.flow.MutableStateFlow

/** What the pages shared with the phone ask the app around them. Swiping, pins and sorting are the phone's own. */
internal object DesktopAppUiHost : AppUiHost {
    override val swipeToPlayNext = MutableStateFlow(false)
    override val pinnedPlaylists = MutableStateFlow(emptyList<String>())
    override val librarySort = MutableStateFlow(LibrarySort.DEFAULT)

    @Composable
    override fun downloadedIds(): Set<String> {
        val downloads by DesktopLocalStore.downloads.collectAsState()
        return remember(downloads) { downloads.mapTo(HashSet()) { it.videoId } }
    }
}
