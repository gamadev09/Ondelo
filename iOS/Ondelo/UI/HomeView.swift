import SwiftUI

/// Home, laid out as the Android app's (`HomeScreen.kt`): the account button
/// top right, Top Picks for You, then the feed — track shelves as pages of
/// four rows, the rest as carousels of square or 16:9 cards.
struct HomeView: View {
    @State private var state: LoadState<[HomeShelf]> = .loading
    @State private var continuation: String?
    @State private var loadingMore = false
    @State private var showLogin = false
    @Environment(AuthStore.self) private var auth
    @Environment(LibraryStore.self) private var library
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    private var topPicks: TopPicksStore { TopPicksStore.shared }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center) {
                    Text("Home").type(.displayLarge)
                    Spacer()
                    AccountButton()
                }
                .frame(minHeight: horizontalSizeClass == .regular ? FloatingBars.topTabBarHeight : nil)
                .padding(.horizontal, pageGutter)
                .padding(.top, horizontalSizeClass == .regular ? 6 : 12)
                .padding(.bottom, 12)

                if !auth.isSignedIn {
                    SignInBanner { showLogin = true }
                        .padding(.horizontal, pageGutter)
                        .padding(.bottom, 18)
                }

                switch state {
                case .loading:
                    FeedSkeleton()
                case .failed(let message):
                    ErrorStateView(message: message) { Task { await load() } }
                        .frame(minHeight: 400)
                case .loaded(let shelves):
                    if !topPicks.picks.isEmpty {
                        TopPicksShelf(picks: topPicks.picks)
                    }
                    if shelves.isEmpty || !auth.isSignedIn, let recent = recentShelf {
                        FeedShelf(shelf: recent)
                    }
                    ForEach(shelves) { shelf in
                        FeedShelf(shelf: shelf)
                            .onAppear {
                                if shelf.id == shelves.last?.id { Task { await loadMore() } }
                            }
                    }
                    if loadingMore { OndeloLoadingMark(size: 24).frame(maxWidth: .infinity).padding() }
                }
            }
        }
        .scrollIndicators(.hidden)
        .refreshable { await load(force: true) }
        .background(Color.sonoraBackground)
        .toolbar(.hidden, for: .navigationBar)
        .task(id: auth.isSignedIn) { await load() }
        .sheet(isPresented: $showLogin) { LoginView() }
    }

    /// On-device history, for when there's no account feed to show it.
    private var recentShelf: HomeShelf? {
        var seen = Set<String>()
        let songs = library.history.map(\.song).filter { seen.insert($0.videoId).inserted }.prefix(16)
        guard !songs.isEmpty else { return nil }
        return HomeShelf(title: String(localized: "Recently played"),
                         items: songs.map { ShelfItem(title: $0.title, subtitle: $0.artist,
                                                      thumbnailUrl: $0.thumbnailUrl, videoId: $0.videoId) })
    }

    private static let excludedHomeKeywords = [
        // Mixes live in Explore -> Mixes.
        "mixed for you", "your mixes", "mixes for you", "supermix",
        "archive mix", "replay mix", "discover mix", "new release mix",
        // New releases, charts, and trending live in Explore -> New.
        "new release", "new music", "new albums", "trending", "charts",
        "top 100", "viral", "popular right now", "global top", "worldwide",
        "top songs", "top music videos", "top episodes",
        // Moods & genres live in Search.
        "moods & genres", "moods and genres",
    ]

    /// Keeps only content tailored to what the user loves on Home.
    private func personalShelves(_ shelves: [HomeShelf]) -> [HomeShelf] {
        shelves.filter { shelf in
            let lower = shelf.title.lowercased()
            return !Self.excludedHomeKeywords.contains(where: { lower.contains($0) })
        }
    }

    private func load(force: Bool = false) async {
        if case .loaded = state {} else { state = .loading }
        do {
            let feed = try await MusicRepository.home()
            continuation = feed.continuation
            state = .loaded(personalShelves(feed.shelves))
            await topPicks.build(homeShelves: feed.shelves, force: force)
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    private func loadMore() async {
        guard let token = continuation, !loadingMore, case .loaded(let current) = state else { return }
        loadingMore = true
        defer { loadingMore = false }
        guard let more = try? await MusicRepository.homeMore(token) else { return }
        continuation = more.continuation
        state = .loaded(current + personalShelves(more.shelves))
    }
}

// MARK: - Shelves

/// One shelf of the feed, in whichever of Android's three layouts suits it.
struct FeedShelf: View {
    var shelf: HomeShelf

    var body: some View {
        // Music videos are 16:9 cards on Android, even though each is one track.
        if shelf.isTrackList, !shelf.items.allSatisfy(\.isVideo) {
            TrackPagerShelf(shelf: shelf)
        } else {
            CardShelf(shelf: shelf)
        }
    }
}

/// "Listen again", "Quick picks": columns of four rows that page sideways,
/// each column most of the screen wide so the next one peeks in.
struct TrackPagerShelf: View {
    var shelf: HomeShelf
    @Environment(PlayerController.self) private var player

    var body: some View {
        let songs = shelf.items.compactMap(\.asSong)
        let columns = stride(from: 0, to: songs.count, by: 4).map { Array(songs[$0..<min($0 + 4, songs.count)]) }
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: shelf.title, subtitle: shelf.strapline.uppercased())
            GeometryReader { geo in
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 24) {
                        ForEach(columns.indices, id: \.self) { column in
                            VStack(spacing: 8) {
                                ForEach(columns[column]) { song in
                                    CompactTrackRow(song: song) {
                                        player.play(songs, startAt: songs.firstIndex(of: song) ?? 0, source: shelf.title)
                                    }
                                }
                            }
                            .frame(width: min(geo.size.width * 0.88, 400), alignment: .top)
                        }
                    }
                    .scrollTargetLayout()
                    .padding(.horizontal, pageGutter)
                }
                .scrollTargetBehavior(.viewAligned)
                .scrollIndicators(.hidden)
                .runsUnderPanel()
            }
            .frame(height: CGFloat(min(columns.first?.count ?? 0, 4)) * 68)
        }
        .padding(.bottom, 24)
    }
}

/// A track row in a sideways pager (`CompactTrackRow`).
struct CompactTrackRow: View {
    var song: Song
    var action: () -> Void
    @Environment(PlayerController.self) private var player

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                ArtworkView(url: song.artwork(120), localFile: song.offlineArtwork, cornerRadius: 7)
                    .frame(width: song.isVideo ? 48 * 16 / 9 : 48, height: 48)
                    .overlay { if player.currentSong?.videoId == song.videoId && player.isPlaying { PlayingBars() } }
                VStack(alignment: .leading, spacing: 1) {
                    Text(song.title).type(.titleMedium).lineLimit(1)
                    Text(song.artist).type(.bodyMedium).foregroundStyle(Color.sonoraSecondary).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                SongMenu(song: song) {
                    Image(systemName: "ellipsis")
                        .rotationEffect(.degrees(90))
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(Color.sonoraSecondary)
                        .frame(width: 36, height: 44)
                        .contentShape(Rectangle())
                }
            }
            .padding(6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { SongMenuItems(song: song) }
    }
}

/// A carousel of cards: square covers, or 16:9 frames for music videos.
struct CardShelf: View {
    var shelf: HomeShelf

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: shelf.title, subtitle: shelf.strapline,
                          showAll: shelf.moreBrowseId.map { .shelves(title: shelf.title, browseId: $0, params: shelf.moreParams) })
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(shelf.items) { item in
                        ShelfCard(item: item, size: item.isVideo ? 248 : 150)
                    }
                }
                .padding(.horizontal, pageGutter)
            }
            .scrollIndicators(.hidden)
            .runsUnderPanel()
        }
        .padding(.bottom, 24)
    }
}

/// Three bars bouncing over the artwork of what's playing.
struct PlayingBars: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(0..<3) { i in
                    Capsule().fill(.white)
                        .frame(width: 3, height: 6 + 8 * abs(sin(t * 4 + Double(i) * 1.3)))
                }
            }
            .frame(width: 20, height: 16, alignment: .bottom)
            .padding(6)
            .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 6))
        }
    }
}

/// Grey blocks where the feed will be, at its size, so it doesn't jump.
struct FeedSkeleton: View {
    var body: some View {
        OndeloLoadingState()
    }
}

/// Any page that is just carousels: a mood, New releases, Charts, "See all".
struct ShelvesView: View {
    var title: String
    var browseId: String
    var params: String?
    @State private var state: LoadState<[HomeShelf]> = .loading

    var body: some View {
        Group {
            switch state {
            case .loading: OndeloLoadingState().frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let message): ErrorStateView(message: message) { Task { await load() } }
            case .loaded(let shelves):
                if shelves.count == 1, !shelves[0].isTrackList {
                    grid(shelves[0])
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(shelves) { FeedShelf(shelf: $0) }
                        }
                        .padding(.vertical)
                    }
                }
            }
        }
        .background(Color.sonoraBackground)
        .ondeloPageTitle(title)
        .task { await load() }
    }

    private func grid(_ shelf: HomeShelf) -> some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 12)], spacing: 18) {
                ForEach(shelf.items) { item in
                    ShelfCard(item: item, size: nil)
                }
            }
            .padding(pageGutter)
        }
    }

    private func load() async {
        do {
            state = .loaded(try await MusicRepository.shelves(browseId: browseId, params: params))
        } catch {
            state = .failed(error.localizedDescription)
        }
    }
}
