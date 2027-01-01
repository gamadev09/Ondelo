package com.music.ondelo.desktop

import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.runtime.Stable
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.music.ondelo.data.TopPicks
import com.music.ondelo.data.YtMusicRepository
import com.music.ondelo.data.innertube.InnerTubeXResolver
import com.music.ondelo.data.innertube.StreamResolver
import com.music.ondelo.data.model.ArtistPage
import com.music.ondelo.data.model.ArtistRef
import com.music.ondelo.data.model.BrowseItem
import com.music.ondelo.data.model.BrowseType
import com.music.ondelo.data.model.HomeShelf
import com.music.ondelo.data.model.KeyedMix
import com.music.ondelo.data.model.LibraryPage
import com.music.ondelo.data.model.LikeStatus
import com.music.ondelo.data.model.QueueTier
import com.music.ondelo.data.model.SearchFilter
import com.music.ondelo.data.model.SearchResult
import com.music.ondelo.data.model.ShelfItem
import com.music.ondelo.data.model.Song
import com.music.ondelo.data.model.TopPick
import com.music.ondelo.data.model.TopPickKind
import com.music.ondelo.data.model.UiState
import com.music.ondelo.playback.ListenerProfile
import com.music.ondelo.playback.PlayRecord
import com.music.ondelo.playback.QueueBuilder
import com.music.ondelo.playback.RecommendationEngine
import java.awt.Toolkit
import java.awt.datatransfer.StringSelection
import kotlin.math.abs
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.withContext
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.filterNotNull
import kotlinx.coroutines.launch
import java.io.File

/** Everywhere the window can be. Each one is a step in Back and Forward. */
internal sealed interface Page {
    data object Home : Page
    data object Explore : Page
    data object Search : Page
    data object Library : Page
    data object Liked : Page
    data object Downloads : Page
    data object Vault : Page
    data object History : Page
    data object Sources : Page
    data class Playlist(val id: String) : Page
    data class Collection(val id: String, val title: String, val subtitle: String, val thumbnailUrl: String?) : Page
    data class Artist(val id: String, val name: String, val thumbnailUrl: String?) : Page
    data class Mood(val id: String, val params: String?, val title: String) : Page
}

/** An album or playlist as far as it's loaded. [next] fetches the rest. */
internal data class CollectionSongs(
    val songs: List<Song>,
    val next: String?,
    val title: String? = null,
    val subtitle: String? = null,
    val thumbnailUrl: String? = null,
    val description: String? = null,
)

/**
 * An unfiltered search: what was asked for, then a few of each kind.
 * [top] is the artist or album whose name was typed, and [topSongs] its songs. Without one, the matching [songs] lead.
 */
internal data class SearchOverview(
    val top: BrowseItem?,
    val topSongs: List<Song>,
    val artists: List<BrowseItem>,
    val albums: List<BrowseItem>,
    val songs: List<Song>,
    val playlists: List<BrowseItem>,
    val videos: List<Song>,
) {
    val isEmpty: Boolean get() = listOf(artists, albums, songs, playlists, videos).all { it.isEmpty() }
}

internal enum class Drawer { Lyrics, Queue }

internal enum class RepeatMode { Off, All, One }

/** What the window shows and everything its buttons do. Screens read it and call it; they keep no copies. */
@Stable
internal class AppState(private val scope: CoroutineScope, val player: DesktopAudioPlayer) {
    val store = DesktopLocalStore
    val auth = DesktopAuthManager

    // region Navigation

    private var trail by mutableStateOf(listOf<Page>(Page.Home))
    private var step by mutableIntStateOf(0)

    val page: Page get() = trail[step]
    val canGoBack: Boolean get() = step > 0
    val canGoForward: Boolean get() = step < trail.lastIndex

    var sidebarShown by mutableStateOf(true)
    var fullPlayer by mutableStateOf(false)
    var drawer by mutableStateOf<Drawer?>(null)

    fun open(page: Page) {
        fullPlayer = false
        if (page == this.page) return
        trail = trail.take(step + 1) + page
        step = trail.lastIndex
        load(page)
    }

    fun back() {
        if (canGoBack) load(trail[--step])
    }

    fun forward() {
        if (canGoForward) load(trail[++step])
    }

    /** For pages that stop existing: a deleted playlist must not come back with Back. */
    private fun forget(gone: Page) {
        val kept = trail.filterIndexed { i, page -> i <= step && page != gone }.ifEmpty { listOf(Page.Library) }
        trail = kept
        step = kept.lastIndex
    }

    fun toggle(panel: Drawer) {
        drawer = if (drawer == panel) null else panel
    }

    fun open(item: ShelfItem) {
        val videoId = item.videoId
        val browseId = item.browseId
        when {
            videoId != null -> startRadio(item.toSong(videoId))
            browseId != null -> open(browsePage(browseId, item.title, item.subtitle, item.thumbnailUrl))
        }
    }

    fun browsePage(id: String, title: String, subtitle: String, thumbnailUrl: String?): Page = when {
        id.startsWith("UC") -> Page.Artist(id, title, thumbnailUrl)
        else -> Page.Collection(id, title, subtitle, thumbnailUrl)
    }

    fun openArtist(song: Song) {
        val id = song.artistId
        if (id != null) return open(Page.Artist(id, song.leadArtist, null))
        scope.launch {
            val found = findFirst(song.leadArtist, SearchFilter.ARTISTS)
            if (found != null) open(found) else message = "Couldn't find ${song.leadArtist}"
        }
    }

    fun openAlbum(song: Song) {
        val id = song.albumId
        if (id != null) return open(Page.Collection(id, song.albumName ?: song.title, song.artist, song.thumbnailUrl))
        scope.launch {
            val found = findFirst("${song.albumName ?: song.title} ${song.artist}", SearchFilter.ALBUMS)
            if (found != null) open(found) else message = "Couldn't find the album"
        }
    }

    private suspend fun findFirst(query: String, filter: SearchFilter): Page? {
        if (query.isBlank()) return null
        val item = YtMusicRepository.search(query.trim(), filter).getOrNull()
            ?.firstNotNullOfOrNull { (it as? SearchResult.Browse)?.item } ?: return null
        return browsePage(item.browseId, item.title, item.subtitle, item.thumbnailUrl)
    }

    // endregion

    // region Feeds

    val homeList = LazyListState()
    val exploreList = LazyListState()
    val mixesList = LazyListState()

    var home by mutableStateOf<UiState<List<HomeShelf>>>(UiState.Loading)
        private set
    var homeLoadingMore by mutableStateOf(false)
        private set
    private var homeNext: String? = null
    var topPicks by mutableStateOf<List<TopPick>>(emptyList())
        private set
    var explore by mutableStateOf<UiState<List<HomeShelf>>?>(null)
        private set
    var mixes by mutableStateOf<UiState<List<KeyedMix>>?>(null)
        private set
    var showsMixes by mutableStateOf(false)
        private set

    val collections = mutableStateMapOf<String, UiState<CollectionSongs>>()
    val artists = mutableStateMapOf<String, UiState<ArtistPage>>()
    val moods = mutableStateMapOf<String, UiState<List<HomeShelf>>>()

    fun loadHome() {
        home = UiState.Loading
        homeNext = null
        scope.launch {
            home = YtMusicRepository.home().asUiState { feed ->
                homeNext = feed.continuation
                feed.shelves
            }
            val shelves = (home as? UiState.Success)?.data ?: return@launch
            val picks = runCatching { TopPicks.build(shelves, localTaste()) }.getOrDefault(emptyList())
            // The list holds on to its first row, so a row arriving above it would stay out of sight.
            if (!homeList.canScrollBackward) homeList.requestScrollToItem(0)
            topPicks = picks
        }
    }

    fun loadMoreHome() {
        val token = homeNext ?: return
        val shown = (home as? UiState.Success)?.data ?: return
        if (homeLoadingMore) return
        homeLoadingMore = true
        scope.launch {
            YtMusicRepository.moreHome(token).onSuccess { feed ->
                homeNext = feed.continuation
                home = UiState.Success(shown + feed.shelves)
            }
            homeLoadingMore = false
        }
    }

    /** The artists played most here: all Top Picks has to go on while signed out. */
    private fun localTaste(): TopPicks.LocalTaste {
        val played = store.history.value.map { it.song }
        val artists = played.filter { it.artistId != null }.groupBy { it.artistId }.values.sortedByDescending { it.size }
        return TopPicks.LocalTaste(
            artists = artists.take(10).map { ArtistRef(name = it.first().artist, browseId = it.first().artistId) },
            songs = played.distinctBy { it.videoId }.take(5),
        )
    }

    private var topPickJob: Job? = null

    fun open(pick: TopPick) {
        val album = pick.browseId
        if (pick.kind == TopPickKind.LATEST_RELEASE && album != null) {
            return open(Page.Collection(album, pick.title, pick.subtitle, pick.images.firstOrNull()))
        }
        topPickJob?.cancel()
        topPickJob = scope.launch {
            var songs = TopPicks.queue(pick).getOrNull().orEmpty()
            if (songs.isEmpty() && pick.kind == TopPickKind.PERSONAL_STATION) {
                songs = (store.history.value.map { it.song } + store.liked.value + store.vaultSongs.value + store.downloads.value)
                    .distinctBy { it.videoId }
                    .shuffled()
            }
            if (songs.isEmpty()) {
                message = "Couldn't start ${pick.title.ifBlank { "that station" }}"
                return@launch
            }
            if (pick.kind == TopPickKind.PERSONAL_STATION || pick.kind == TopPickKind.DISCOVERY_STATION) {
                val currentId = player.currentSong.value?.videoId
                val shuffled = songs.shuffled()
                songs = if (shuffled.size > 1 && shuffled.first().videoId == currentId) {
                    shuffled.drop(1) + shuffled.first()
                } else {
                    shuffled
                }
            }
            play(songs)
        }
    }

    fun showExplore(mixes: Boolean) {
        showsMixes = mixes
        load(Page.Explore)
    }

    fun loadExplore() {
        explore = UiState.Loading
        scope.launch { explore = YtMusicRepository.homeSupplement("FEmusic_explore").asUiState { it } }
    }

    fun loadMixes() {
        mixes = UiState.Loading
        scope.launch { mixes = YtMusicRepository.mixedForYouKeyed().asUiState { it } }
    }

    /** Fetches what a page shows, unless it's already here. [again] is for Try Again. */
    fun load(page: Page, again: Boolean = false) {
        fun needed(state: UiState<*>?) = again || state == null || state is UiState.Error
        when (page) {
            Page.Home -> if (again) loadHome()
            Page.Explore -> if (showsMixes) { if (signedIn && needed(mixes)) loadMixes() } else if (needed(explore)) loadExplore()
            Page.Library, Page.Liked -> if (signedIn && needed(library)) loadLibrary()
            is Page.Collection -> if (needed(collections[page.id])) loadCollection(page.id)
            is Page.Artist -> if (needed(artists[page.id])) {
                artists[page.id] = UiState.Loading
                scope.launch { artists[page.id] = YtMusicRepository.artistPage(page.id).asUiState { it } }
            }
            is Page.Mood -> if (needed(moods[page.key])) {
                moods[page.key] = UiState.Loading
                scope.launch { moods[page.key] = YtMusicRepository.moodGenreShelves(page.id, page.params).asUiState { it } }
            }
            else -> Unit
        }
    }

    private fun loadCollection(id: String) {
        collections[id] = UiState.Loading
        scope.launch {
            collections[id] = YtMusicRepository.browseSongs(id).asUiState {
                CollectionSongs(it.songs, it.continuation, it.header?.title, it.header?.subtitle, it.header?.thumbnailUrl, it.description)
            }
        }
    }

    private var loadingMore: Job? = null

    /** Called as the last rows come into view. */
    fun loadMore(page: Page.Collection) {
        val shown = (collections[page.id] as? UiState.Success)?.data ?: return
        val token = shown.next ?: return
        if (loadingMore?.isActive == true) return
        loadingMore = scope.launch {
            val more = YtMusicRepository.moreSongs(token).getOrNull()
            collections[page.id] = UiState.Success(
                shown.copy(songs = shown.songs + more?.songs.orEmpty(), next = more?.continuation.takeIf { it != token }),
            )
        }
    }

    // endregion

    // region Search

    var query by mutableStateOf("")
    var filter by mutableStateOf(SearchFilter.ALL)
        private set
    var results by mutableStateOf<UiState<List<SearchResult>>?>(null)
        private set
    var overview by mutableStateOf<UiState<SearchOverview>?>(null)
        private set
    private var searching: Job? = null
    private var overviewFor: String? = null

    fun search(text: String = query, by: SearchFilter = filter) {
        query = text
        filter = by
        searching?.cancel()
        val wanted = text.trim()
        results = null
        if (wanted != overviewFor) overview = null
        if (wanted.isEmpty()) return
        if (by == SearchFilter.ALL) {
            // Coming back from one kind's full list, the overview is still here.
            if (overview is UiState.Success) return
            overview = UiState.Loading
            overviewFor = wanted
            searching = scope.launch { overview = lookUp(wanted) }
        } else {
            results = UiState.Loading
            searching = scope.launch { results = YtMusicRepository.search(wanted, by).asUiState { it } }
        }
    }

    /** Asks for every kind at once. One kind failing only leaves its section out. */
    private suspend fun lookUp(wanted: String): UiState<SearchOverview> = coroutineScope {
        val kinds = listOf(SearchFilter.ALL, SearchFilter.ARTISTS, SearchFilter.ALBUMS, SearchFilter.SONGS, SearchFilter.PLAYLISTS, SearchFilter.VIDEOS)
        val answers = kinds.map { kind -> async { kind to YtMusicRepository.search(wanted, kind) } }.awaitAll().toMap()
        if (answers.values.all { it.isFailure }) {
            return@coroutineScope UiState.Error(answers.values.first().exceptionOrNull()?.message ?: "Something went wrong")
        }
        fun of(kind: SearchFilter) = answers.getValue(kind).getOrNull().orEmpty()
        fun items(kind: SearchFilter) = of(kind).mapNotNull { (it as? SearchResult.Browse)?.item }.distinctBy { it.browseId }
        fun songs(kind: SearchFilter) = of(kind).mapNotNull { it.song }.distinctBy { it.videoId }

        val artists = items(SearchFilter.ARTISTS)
        val albums = items(SearchFilter.ALBUMS)
        val songs = songs(SearchFilter.SONGS)
        fun named(title: String) = title.trim().equals(wanted, ignoreCase = true)
        val top = artists.firstOrNull { named(it.title) } ?: albums.firstOrNull { named(it.title) && songs.none { song -> named(song.title) } }
        val topSongs = when (top?.type) {
            BrowseType.ARTIST -> YtMusicRepository.artistPage(top.browseId).getOrNull()?.songs
            BrowseType.ALBUM -> YtMusicRepository.browseSongs(top.browseId).getOrNull()?.songs
            else -> null
        }.orEmpty()
        UiState.Success(
            SearchOverview(top.takeIf { topSongs.isNotEmpty() }, topSongs, artists, albums, songs, items(SearchFilter.PLAYLISTS), songs(SearchFilter.VIDEOS)),
        )
    }

    // endregion

    // region Account, library and likes

    var signedIn by mutableStateOf(auth.isSignedIn.value)
        private set
    var library by mutableStateOf<UiState<LibraryPage>?>(null)
        private set
    private var accountLikes by mutableStateOf<List<Song>>(emptyList())
    private var localLikes by mutableStateOf(store.liked.value)

    /** Liked here and on the account, without repeats. */
    val liked: List<Song> by derivedStateOf { (localLikes + accountLikes).distinctBy { it.videoId } }
    private val likedIds by derivedStateOf { liked.mapTo(HashSet()) { it.videoId } }

    val accountPlaylists: List<ShelfItem> by derivedStateOf {
        (library as? UiState.Success)?.data?.shelves.orEmpty().filter { it.title.contains("Playlist", ignoreCase = true) }.flatMap { it.items }
    }

    fun isLiked(song: Song?): Boolean = song != null && song.videoId in likedIds

    fun loadLibrary() {
        library = UiState.Loading
        scope.launch {
            library = YtMusicRepository.library().asUiState {
                accountLikes = it.likedSongs
                it
            }
        }
    }

    fun toggleLike(song: Song) {
        val like = !isLiked(song)
        val before = accountLikes
        store.setLiked(song, like)
        if (like) {
            val artists = QueueBuilder.artistSet(song.artist)
            sessionBoostedArtists += artists
            sessionSkippedArtists -= artists
        }
        if (!like) accountLikes = accountLikes.filterNot { it.videoId == song.videoId }
        if (!signedIn || song.isLocalFile) return
        scope.launch {
            YtMusicRepository.rate(song.videoId, if (like) LikeStatus.LIKE else LikeStatus.INDIFFERENT).onFailure {
                store.setLiked(song, !like)
                accountLikes = before
                message = "Couldn't update your likes on YouTube Music"
            }
        }
    }

    /** Signing in, out or over to another account reloads everything the account has a say in. */
    private fun followAccount() {
        scope.launch {
            var shown = auth.account.value?.email
            combine(auth.account, auth.isSignedIn) { account, isIn -> isIn to account?.email }.distinctUntilChanged().collect { (isIn, email) ->
                val switched = shown != null && email != null && email != shown
                if (email != null || !isIn) shown = email
                if (isIn == signedIn && !switched) return@collect
                signedIn = isIn
                library = null
                accountLikes = emptyList()
                mixes = null
                collections.clear()
                loadHome()
                if (isIn) loadLibrary()
                load(page)
            }
        }
    }

    fun deletePlaylist(playlist: LocalPlaylist) {
        forget(Page.Playlist(playlist.id))
        store.deletePlaylist(playlist.id)
    }

    // endregion

    // region Playback

    var repeat by mutableStateOf(RepeatMode.Off)
        private set
    var shuffle by mutableStateOf(false)
        private set
    var autoplay by mutableStateOf(true)
        private set
    /** Kept between launches, as on the phone: this file is there while it's on. */
    private val autoMixFile = File(System.getProperty("user.home"), ".config/sonora/automix")
    var autoMix by mutableStateOf(autoMixFile.exists().also(player::setAutoMix))
        private set

    /** Requests YouTube Music Premium (~256 kbps Opus) when signed in; falls back gracefully on free accounts. */
    private val noPremiumAudioFile = File(System.getProperty("user.home"), ".config/sonora/no-premium-audio")
    var premiumAudio by mutableStateOf(!noPremiumAudioFile.exists())
        private set

    fun togglePremiumAudio() {
        premiumAudio = !premiumAudio
        runCatching {
            if (!premiumAudio) noPremiumAudioFile.apply { parentFile.mkdirs() }.writeText("off") else noPremiumAudioFile.delete()
        }
        StreamResolver.forgetResolved()
    }

    val lyrics = LyricsState()
    val vocals by lazy { DesktopVocalSeparation(player) }

    fun play(songs: List<Song>, index: Int = 0) {
        radioJob?.cancel()
        radioSeedVideoId = null
        songs.getOrNull(index)?.let { player.play(it, songs, index) }
    }

    fun play(song: Song) {
        radioJob?.cancel()
        radioSeedVideoId = null
        player.play(song)
    }

    fun playShuffled(songs: List<Song>) = play(songs.shuffled())

    private val sessionSkippedVideoIds = mutableSetOf<String>()
    private val sessionSkippedArtists = mutableSetOf<String>()
    private val sessionBoostedArtists = mutableSetOf<String>()

    fun next() {
        player.currentSong.value?.let { current ->
            val pos = player.positionMs.value
            val dur = player.durationMs.value
            if (dur > 45_000L && pos in 1L..20_000L) {
                sessionSkippedVideoIds += current.videoId
                sessionSkippedArtists += QueueBuilder.artistSet(current.artist)
            } else if (dur > 0L && pos >= (dur * 0.65).toLong()) {
                sessionBoostedArtists += QueueBuilder.artistSet(current.artist)
            }
        }
        player.next()
    }

    /** Back to the start first; the song before only from there. */
    fun previous() {
        if (player.positionMs.value > 3_000L) player.seekTo(0f) else player.previous()
    }

    fun seekBy(ms: Long) {
        val length = player.durationMs.value
        if (length > 0) player.seekTo(((player.positionMs.value + ms).toFloat() / length).coerceIn(0f, 1f))
    }

    fun seekToMs(ms: Long) {
        val length = player.durationMs.value
        if (length > 0) player.seekTo((ms.toFloat() / length).coerceIn(0f, 1f))
    }

    fun changeRepeat(mode: RepeatMode) {
        repeat = mode
        if (mode == RepeatMode.One && shuffle) {
            shuffle = false
            player.setShuffle(false)
        }
        player.setRepeatList(mode == RepeatMode.All)
        player.setRepeatSong(mode == RepeatMode.One)
    }

    fun toggleShuffle() {
        shuffle = !shuffle
        if (shuffle && repeat == RepeatMode.One) {
            repeat = RepeatMode.Off
            player.setRepeatSong(false)
        }
        player.setShuffle(shuffle)
    }

    fun toggleAutoplay() {
        autoplay = !autoplay
        player.setAutoPlay(autoplay)
        val atEnd = player.queueIndex.value == player.queue.value.lastIndex
        if (autoplay && atEnd) player.currentSong.value?.let { extendQueue(it, thenPlay = false) }
    }

    fun toggleAutoMix() {
        autoMix = !autoMix
        player.setAutoMix(autoMix)
        runCatching {
            if (autoMix) autoMixFile.apply { parentFile.mkdirs() }.writeText("on") else autoMixFile.delete()
        }
    }

    private var radioJob: Job? = null
    private var radioSeedVideoId: String? = null

    /** Starts on the song at once; what follows it arrives while it plays. */
    fun startRadio(song: Song) {
        play(song)
        if (radioSeedVideoId != song.videoId || radioJob?.isActive != true) {
            extendQueue(song, thenPlay = false)
        }
    }

    private fun listenerProfile(): ListenerProfile = ListenerProfile(
        likedSongs = liked,
        recentHistory = store.history.value.map { PlayRecord(it.song, it.playedAt) },
        sessionSkippedVideoIds = sessionSkippedVideoIds.toSet(),
        sessionSkippedArtists = sessionSkippedArtists.toSet(),
        sessionBoostedArtists = sessionBoostedArtists.toSet(),
    )

    private fun extendQueue(after: Song, thenPlay: Boolean) {
        if (after.isLocalFile) return
        if (!thenPlay && radioSeedVideoId == after.videoId && radioJob?.isActive == true) return
        radioJob?.cancel()
        radioSeedVideoId = after.videoId
        radioJob = scope.launch {
            val songs = RecommendationEngine.recommendNext(
                seed = after,
                existing = player.queue.value,
                profile = listenerProfile(),
                limit = 25,
                preferVideos = after.isVideo,
            ).getOrNull().orEmpty()
            val stillRelevant = player.currentSong.value?.videoId == after.videoId ||
                player.queue.value.lastOrNull()?.videoId == after.videoId
            if (!stillRelevant) return@launch
            player.appendToQueue(songs.map { it.copy(queueTier = QueueTier.AUTOPLAY) })
            if (thenPlay) player.next()
        }
    }

    // endregion

    // region Menus and dialogs

    var songMenu by mutableStateOf<Song?>(null)
    var songInfo by mutableStateOf<Song?>(null)
    var addingToPlaylist by mutableStateOf<Song?>(null)
    var namingPlaylist by mutableStateOf(false)
    var signingIn by mutableStateOf(false)
    var settingsOpen by mutableStateOf(false)

    /** The computer's output mpv plays to; "auto" follows the system's. */
    var output by mutableStateOf("auto")
        private set

    fun playThrough(device: String) {
        output = device
        player.setAudioDevice(device)
    }

    /** A line at the top of the window for a few seconds. */
    var message by mutableStateOf<String?>(null)

    fun copyLink(song: Song) = copy("https://music.youtube.com/watch?v=${song.videoId}", "Link copied")

    fun copy(text: String, confirmation: String) {
        runCatching { Toolkit.getDefaultToolkit().systemClipboard.setContents(StringSelection(text), null) }
            .onSuccess { message = confirmation }
    }

    fun download(song: Song) = store.downloadSong(song) { _, outcome -> scope.launch { message = outcome } }

    fun startSignIn() {
        auth.clearStatus()
        signingIn = true
    }

    /** What Escape does: closes the nearest thing on top. */
    var updateAvailable by mutableStateOf<DesktopUpdateInfo?>(null)

    fun dismissTop(): Boolean {
        when {
            updateAvailable != null -> updateAvailable = null
            songMenu != null -> songMenu = null
            settingsOpen -> settingsOpen = false
            fullPlayer -> fullPlayer = false
            drawer != null -> drawer = null
            canGoBack -> back()
            else -> return false
        }
        return true
    }

    // endregion

    fun start() {
        player.onAutoPlayRequest = { song, advance -> scope.launch { extendQueue(song, thenPlay = advance) } }
        scope.launch { store.liked.collect { localLikes = it } }
        scope.launch { player.currentSong.filterNotNull().distinctUntilChanged { a, b -> a.videoId == b.videoId }.collect(store::recordPlay) }
        scope.launch { updateAvailable = DesktopUpdateChecker.check() }
        // Restore saved session off the main thread so the window opens immediately,
        // initialize InnerTubeX (enabling remote cipher config + disk EJS player cache + prewarm),
        // then fetch personalized Home & Library as soon as the cookie is loaded.
        scope.launch {
            withContext(Dispatchers.IO) {
                DesktopAuthManager.restoreSavedSession()
                initDesktopInnerTubeX()
            }
            StreamResolver.premiumAudio = { premiumAudio && signedIn }
            loadHome()
            if (signedIn) loadLibrary()
            followAccount()
        }
    }

    private fun initDesktopInnerTubeX() {
        val cacheDir = File(System.getProperty("user.home"), ".cache/sonora/innertubex").apply { mkdirs() }
        val storeDir = File(cacheDir, "config").apply { mkdirs() }
        val lock = Any()
        fun fileFor(key: String) = File(storeDir, key.replace(Regex("[^a-zA-Z0-9._-]"), "_") + ".txt")
        val store = object : InnerTubeXResolver.ConfigStore {
            override fun getString(key: String): String? = synchronized(lock) {
                runCatching { fileFor(key).takeIf { it.isFile }?.readText() }.getOrNull()
            }
            override fun getLong(key: String): Long? = getString(key)?.trim()?.toLongOrNull()
            override fun putString(key: String, value: String) {
                synchronized(lock) {
                    runCatching {
                        val dest = fileFor(key)
                        val tmp = File(storeDir, "${dest.name}.tmp")
                        tmp.writeText(value)
                        if (!tmp.renameTo(dest)) {
                            dest.delete()
                            tmp.renameTo(dest)
                        }
                    }
                }
            }
            override fun putLong(key: String, value: Long) = putString(key, value.toString())
        }
        InnerTubeXResolver.init(cacheDir, store, poTokenProvider = null)
    }
}

internal val Page.Mood.key: String get() = "$id|${params.orEmpty()}"

internal val SearchResult.song: Song?
    get() = when (this) {
        is SearchResult.TopTrack -> song
        is SearchResult.Track -> song
        is SearchResult.Browse -> null
    }

internal val Song.isLocalFile: Boolean get() = videoId.startsWith("local:")

internal fun ShelfItem.toSong(videoId: String) = Song(videoId, title, artist = subtitle, thumbnailUrl = thumbnailUrl, isVideo = isVideo)

private inline fun <T, R> Result<T>.asUiState(transform: (T) -> R): UiState<R> =
    fold({ UiState.Success(transform(it)) }, { UiState.Error(it.message ?: "Something went wrong") })
