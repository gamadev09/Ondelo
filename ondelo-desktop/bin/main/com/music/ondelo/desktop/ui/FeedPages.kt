package com.music.ondelo.desktop.ui

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.AccountCircle
import androidx.compose.material.icons.rounded.CloudOff
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.pulltorefresh.rememberPullToRefreshState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import com.music.ondelo.data.model.ShelfItem
import com.music.ondelo.data.model.TopPickMood
import com.music.ondelo.data.model.UiState
import com.music.ondelo.desktop.AppState
import com.music.ondelo.desktop.Page
import com.music.ondelo.desktop.key
import com.music.ondelo.desktop.toSong
import com.music.ondelo.ui.screens.HomeScreen
import com.music.ondelo.ui.screens.MixesScreen
import com.music.ondelo.ui.screens.NewScreen
import com.music.ondelo.ui.screens.Shelf

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun HomePage(app: AppState, padding: PaddingValues) {
    val song by app.player.currentSong.collectAsState()
    val playing by app.player.isPlaying.collectAsState()
    val account by app.auth.account.collectAsState()
    val failed = app.home as? UiState.Error
    if (failed != null) return ErrorState(app, failed, padding, again = app::loadHome)
    Box(Modifier.fillMaxSize().smoothWheelScroll(app.homeList)) {
        HomeScreen(
            state = app.home,
            listState = app.homeList,
            onItemClick = { item, _ -> app.open(item) },
            onRetry = app::loadHome,
            refreshing = false,
            onRefresh = app::loadHome,
            pullState = rememberPullToRefreshState(),
            contentPadding = padding,
            title = null,
            onItemLongPress = { item -> songMenu(app, item) },
            onLoadMore = app::loadMoreHome,
            loadingMore = app.homeLoadingMore,
            currentSong = song,
            isPlaying = playing,
            topPicks = app.topPicks,
            listenerName = account?.name,
            onTopPickClick = { pick, _ -> app.open(pick) },
            onMoodClick = { mood, title -> app.open(Page.Mood(TopPickMood.CATEGORY_BROWSE_ID, mood.params, title)) },
            onMoodsShowAll = { app.open(Page.Search) },
        )
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun ExplorePage(app: AppState, padding: PaddingValues) {
    val failed = (if (app.showsMixes) app.mixes else app.explore) as? UiState.Error
    when {
        failed != null -> ErrorState(app, failed, padding, again = { app.load(Page.Explore, again = true) })
        !app.showsMixes -> Box(Modifier.fillMaxSize().smoothWheelScroll(app.exploreList)) {
            NewScreen(
                state = app.explore ?: UiState.Loading,
                globalShelves = emptyList(),
                listState = app.exploreList,
                onRetry = app::loadExplore,
                refreshing = false,
                onRefresh = app::loadExplore,
                pullState = rememberPullToRefreshState(),
                contentPadding = padding,
                onShelfItemClick = app::open,
                showTitle = false,
            )
        }
        !app.signedIn -> MessageState(
            Icons.Rounded.AccountCircle, "Log In to Your Account", "Your mixes come from what you play on YouTube Music.",
            Modifier.centred(padding), "Log In", app::startSignIn,
        )
        else -> Box(Modifier.fillMaxSize().smoothWheelScroll(app.mixesList)) {
            MixesScreen(
                title = null,
                state = app.mixes ?: UiState.Loading,
                signedIn = true,
                listState = app.mixesList,
                onItemClick = app::open,
                onRetry = app::loadMixes,
                onSignIn = app::startSignIn,
                refreshing = false,
                onRefresh = app::loadMixes,
                pullState = rememberPullToRefreshState(),
                contentPadding = padding,
            )
        }
    }
}

@Composable
internal fun MoodPage(app: AppState, page: Page.Mood, padding: PaddingValues) {
    when (val state = app.moods[page.key]) {
        is UiState.Success -> {
            val moodList = rememberLazyListState()
            LazyColumn(Modifier.fillMaxSize().smoothWheelScroll(moodList), state = moodList, contentPadding = padding) {
                itemsIndexed(state.data, key = { index, shelf -> "$index:${shelf.title}" }) { _, shelf ->
                    Shelf(shelf, onItemClick = app::open, onItemLongPress = { songMenu(app, it) })
                }
            }
        }
        is UiState.Error -> ErrorState(app, state, padding, again = { app.load(page, again = true) })
        else -> LoadingState(Modifier.centred(padding))
    }
}

/** Anything the account is needed for says so, and offers the way in. */
@Composable
internal fun ErrorState(app: AppState, error: UiState.Error, padding: PaddingValues, again: () -> Unit) {
    val msg = error.message.lowercase()
    val isOffline = "resolve host" in msg || "unable to resolve" in msg || "unknownhost" in msg ||
        "failed to connect" in msg || "network is unreachable" in msg || "no route to host" in msg ||
        "sockettimeout" in msg || "connectexception" in msg || "no internet" in msg
    if (("401" in error.message || "sign in" in msg) && !app.signedIn) {
        MessageState(Icons.Rounded.AccountCircle, "Log In to Your Account", "YouTube Music only shows this to people who are logged in.", Modifier.centred(padding), "Log In", app::startSignIn)
    } else if ("401" in error.message && app.signedIn) {
        MessageState(Icons.Rounded.AccountCircle, "Session Needs Refresh", "YouTube Music rejected this request (${error.message}). Try again or sign in again.", Modifier.centred(padding), "Try Again", again)
    } else if (isOffline) {
        MessageState(Icons.Rounded.CloudOff, "No internet connection", "Open your library to see Offline Vault and downloaded songs", Modifier.centred(padding), "Try Again", again)
    } else {
        MessageState(Icons.Rounded.CloudOff, "Couldn't Load This", error.message, Modifier.centred(padding), "Try Again", again)
    }
}

internal fun songMenu(app: AppState, item: ShelfItem) {
    item.videoId?.let { app.songMenu = item.toSong(it) }
}
