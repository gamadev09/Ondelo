import SwiftUI

/// Search, as Android lays it out (`SearchScreen.kt`): a pill field with the
/// account button beside it, a YouTube | Library switch (hidden while typing),
/// recent searches as rows with their artwork, and moods & genres as tinted cards.
struct SearchView: View {
    enum Scope: Hashable { case youtube, library }

    @State private var query = ""
    @State private var submitted = ""
    @State private var scope: Scope = .youtube
    @State private var filter: SearchFilter = .all
    @State private var suggestions: [String] = []
    @State private var state: LoadState<[SearchResult]>?
    #if os(macOS)
    @State private var findings: (text: String, state: LoadState<SearchFindings>)?
    #endif
    @State private var continuation: String?
    @State private var loadingMore = false
    @State private var localResults: [Song]?
    @State private var moods: LoadState<[MoodGenreSection]> = .loading
    @FocusState private var focused: Bool
    @Environment(LibraryStore.self) private var library
    @Environment(PlayerController.self) private var player
    @Environment(NavigationModel.self) private var navigation
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    private var recents: RecentSearches { RecentSearches.shared }
    private var covers: MoodCovers { MoodCovers.shared }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if scope == .youtube {
                    youtube
                } else {
                    local
                }
            }
            .padding(.top, 8)
        }
        // New results start at their top, wherever the page before them was scrolled to.
        .id("\(submitted)|\(filter.rawValue)")
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.immediately)
        .safeAreaInset(edge: .top, spacing: 0) { header }
        .background(Color.sonoraBackground)
        .toolbar(.hidden, for: .navigationBar)
        .task(id: query) { await loadSuggestions() }
        .task(id: "\(submitted)|\(filter.rawValue)|\(scope)") { await search() }
        .task { await loadMoods() }
        #if os(macOS)
        .onChange(of: navigation.searchFocus, initial: true) { focused = true }
        #endif
        .onChange(of: navigation.tab) { _, newTab in
            if newTab == .search {
                DispatchQueue.main.async { focused = true }
            } else {
                focused = false
            }
        }
        .onChange(of: navigation.searchFocusTick) { _, _ in
            guard navigation.tab == .search else { return }
            DispatchQueue.main.async { focused = true }
        }
        .onChange(of: navigation.searchRequest, initial: true) { _, request in
            guard let request else { return }
            navigation.searchRequest = nil
            submit(request)
        }
    }

    // MARK: Header

    private var header: some View {
        let isPad = horizontalSizeClass == .regular
        return VStack(spacing: 10) {
            if isPad {
                HStack(alignment: .center) {
                    Text("Search").type(.displayLarge)
                    Spacer()
                    AccountButton()
                }
                .frame(minHeight: FloatingBars.topTabBarHeight)
                .padding(.top, 6)

                HStack(spacing: 12) {
                    SearchField(text: $query, focused: $focused) { submit(query) }
                    if query.isEmpty {
                        PillSegmentedControl(options: [(Scope.youtube, String(localized: "YouTube")),
                                                       (Scope.library, String(localized: "Library"))],
                                             selection: $scope, stretch: false)
                            .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    }
                }
            } else {
                HStack(spacing: 10) {
                    SearchField(text: $query, focused: $focused) { submit(query) }
                    AccountButton()
                }
                if query.isEmpty {
                    PillSegmentedControl(options: [(Scope.youtube, String(localized: "YouTube")),
                                                   (Scope.library, String(localized: "Library"))],
                                         selection: $scope)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            if scope == .youtube, !submitted.isEmpty, query == submitted {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(SearchFilter.allCases) { option in
                            Button { filter = option } label: {
                                Text(LocalizedStringKey(option.rawValue)).type(.labelLarge)
                                    .padding(.horizontal, 14).frame(height: 32)
                                    .background(Capsule().fill(Color.primary.opacity(filter == option ? 0.9 : 0.1)))
                                    .foregroundStyle(filter == option ? Color.sonoraBackground : .primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: query.isEmpty)
        .padding(.horizontal, pageGutter)
        .padding(.top, isPad ? 0 : 4)
        .padding(.bottom, 10)
        .background {
            Color.sonoraBackground.ignoresSafeArea(edges: .top)
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 0.5)
        }
    }

    // MARK: YouTube

    @ViewBuilder private var youtube: some View {
        if !query.isEmpty, query != submitted {
            ForEach(suggestions, id: \.self) { suggestion in
                Button { submit(suggestion) } label: {
                    HStack(spacing: 14) {
                        Image(systemName: "magnifyingglass").foregroundStyle(Color.sonoraSecondary).frame(width: 24)
                        Text(suggestion).type(.bodyLarge).lineLimit(1)
                        Spacer()
                        Image(systemName: "arrow.up.left").foregroundStyle(Color.sonoraSecondary)
                            .onTapGesture { query = suggestion }
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, pageGutter).frame(height: 48).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                // The ↖ arrow's job, for VoiceOver: put the words in the box without searching.
                .accessibilityAction(named: "Edit in search field") { query = suggestion }
            }
        } else if submitted.isEmpty {
            if !recents.items.isEmpty { recentSection }
            moodGrid
        } else {
            #if os(macOS)
            if filter == .all { overview } else { results }
            #else
            results
            #endif
        }
    }

    #if os(macOS)
    /// A window has room to show each kind on its own shelf, where a phone lists them together.
    @ViewBuilder private var overview: some View {
        switch findings?.state {
        case .none, .loading?: OndeloLoadingState()
        case .failed(let message)?: ErrorStateView(message: message) { Task { await loadFindings(again: true) } }
        case .loaded(let found)?:
            if found.isEmpty {
                ContentUnavailableView.search(text: submitted).frame(maxWidth: .infinity).padding(.top, 40)
            } else {
                SearchOverview(found: found) { filter = $0 }
            }
        }
    }

    private func loadFindings(again: Bool = false) async {
        let text = submitted
        if !again, findings?.text == text, case .loaded? = findings?.state { return }
        findings = (text, .loading)
        do {
            let found = try await SearchFindings.load(text)
            guard !Task.isCancelled else { return }
            findings = (text, .loaded(found))
        } catch {
            guard !Task.isCancelled else { return }
            findings = (text, .failed(error.localizedDescription))
        }
    }
    #endif

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Recent searches").type(.headlineMedium)
                Spacer()
                Button("Clear") { recents.clear() }.buttonStyle(.plain).type(.titleMedium).foregroundStyle(.primary)
            }
            .padding(.horizontal, pageGutter).padding(.vertical, 10)
            ForEach(recents.items.prefix(8)) { entity in
                RecentSearchRow(entity: entity) { open(entity) } onRemove: { recents.remove(entity) }
            }
        }
        .padding(.bottom, 24)
    }

    private var moodColumns: [GridItem] {
        #if os(macOS)
        [GridItem(.adaptive(minimum: 190), spacing: 12)]
        #else
        if horizontalSizeClass == .regular {
            [GridItem(.adaptive(minimum: 180), spacing: 12)]
        } else {
            [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]
        }
        #endif
    }

    @ViewBuilder private var moodGrid: some View {
        switch moods {
        case .loading: OndeloLoadingState()
        case .failed(let message): ErrorStateView(message: message) { Task { await loadMoods() } }
        case .loaded(let sections):
            ForEach(sections) { section in
                Text(section.title).type(.headlineMedium).padding(.horizontal, pageGutter).padding(.top, 14).padding(.bottom, 12)
                LazyVGrid(columns: moodColumns, spacing: 12) {
                    ForEach(section.items) { mood in
                        NavigationLink(value: Route.shelves(title: mood.title, browseId: mood.browseId, params: mood.params)) {
                            MoodGenreCard(mood: mood, cover: covers.covers[mood.id])
                                .task { await covers.load(mood) }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, pageGutter)
                .padding(.bottom, 12)
            }
        }
    }

    @ViewBuilder private var results: some View {
        switch state {
        case .none, .loading?:
            OndeloLoadingState()
        case .failed(let message)?:
            ErrorStateView(message: message) { Task { await search() } }
        case .loaded(let results)?:
            if results.isEmpty {
                ContentUnavailableView.search(text: submitted).frame(maxWidth: .infinity).padding(.top, 40)
            } else if filter == .all {
                groupedResults(results)
            } else {
                let songs = results.compactMap { if case .song(let s) = $0 { return s } else { return nil } }
                ForEach(results) { result in
                    Group {
                        switch result {
                        case .song(let song):
                            SongRow(song: song) {
                                recents.record(song)
                                if filter == .songs || filter == .videos {
                                    player.play(songs, startAt: songs.firstIndex(of: song) ?? 0, source: "Search")
                                } else {
                                    player.startRadio(song)
                                }
                            }
                        case .browse(let item):
                            BrowseRow(item: item).simultaneousGesture(TapGesture().onEnded { recents.record(item) })
                        }
                    }
                    .padding(.horizontal, pageGutter)
                    .padding(.vertical, 6)
                    .onAppear { if result.id == results.last?.id { Task { await loadMore() } } }
                }
                if loadingMore { OndeloLoadingMark(size: 24).frame(maxWidth: .infinity).padding() }
            }
        }
    }

    @ViewBuilder
    private func groupedResults(_ results: [SearchResult]) -> some View {
        let songs = results.compactMap { if case .song(let s) = $0 { return s } else { return nil } }
        let browses = results.compactMap { if case .browse(let b) = $0 { return b } else { return nil } }
        let artists = browses.filter { $0.type == .artist }
        let albums = browses.filter { $0.type == .album }
        let playlists = browses.filter { $0.type == .playlist || $0.type == .other }
        let topArtist = artists.first
        let topSong = topArtist == nil ? songs.first : nil
        let isPad = horizontalSizeClass == .regular
        let cardSize: CGFloat = isPad ? 156 : 140
        let artistSize: CGFloat = isPad ? 124 : 96

        if isPad && (topArtist != nil || topSong != nil) && !songs.isEmpty {
            HStack(alignment: .top, spacing: 24) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Top Result").type(.headlineMedium)
                        .padding(.vertical, 10)
                    topResultCard(artist: topArtist, song: topSong, wide: true)
                }
                .frame(width: 340)

                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text("Songs").type(.headlineMedium)
                        Spacer()
                        Button { filter = .songs } label: {
                            Text("Show all").type(.titleSmall).foregroundStyle(Color.sonoraSecondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.vertical, 10)
                    ForEach(songs.prefix(6)) { song in
                        SongRow(song: song) {
                            recents.record(song)
                            player.startRadio(song)
                        }
                        .padding(.vertical, 5)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, pageGutter)
            .padding(.bottom, 14)
        } else {
            if topArtist != nil || topSong != nil {
                SectionHeader(title: "Top Result")
                topResultCard(artist: topArtist, song: topSong, wide: false)
                    .padding(.horizontal, pageGutter)
                    .padding(.bottom, 10)
            }
            if !songs.isEmpty {
                SectionHeader(title: "Songs")
                ForEach(songs.prefix(5)) { song in
                    SongRow(song: song) {
                        recents.record(song)
                        player.startRadio(song)
                    }
                    .padding(.horizontal, pageGutter)
                    .padding(.vertical, 5)
                }
            }
        }

        if !artists.isEmpty {
            filterSectionHeader(title: "Artists", filterTarget: .artists)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 16) {
                    ForEach(artists) { item in
                        NavigationLink(value: Route.browse(item)) {
                            VStack(spacing: 8) {
                                ArtworkView(url: Artwork.url(item.thumbnailUrl, size: 280), circle: true)
                                    .frame(width: artistSize, height: artistSize)
                                Text(item.title)
                                    .font(.inter(13, .semibold))
                                    .foregroundStyle(.primary)
                                    .multilineTextAlignment(.center)
                                    .lineLimit(2)
                            }
                            .frame(width: artistSize + 6)
                        }
                        .buttonStyle(.plain)
                        .simultaneousGesture(TapGesture().onEnded { recents.record(item) })
                    }
                }
                .padding(.horizontal, pageGutter)
            }
            .scrollIndicators(.hidden)
            .padding(.bottom, 14)
        }

        if !albums.isEmpty {
            filterSectionHeader(title: "Albums", filterTarget: .albums)
            searchCardShelf(items: albums, size: cardSize)
        }

        if !playlists.isEmpty {
            filterSectionHeader(title: "Playlists", filterTarget: .playlists)
            searchCardShelf(items: playlists, size: cardSize)
        }
    }

    private func filterSectionHeader(title: String, filterTarget: SearchFilter) -> some View {
        HStack(alignment: .center) {
            Text(title).type(.headlineMedium)
            Spacer(minLength: 8)
            Button { filter = filterTarget } label: {
                Text("Show all").type(.titleSmall).foregroundStyle(Color.sonoraSecondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, pageGutter)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private func topResultCard(artist: BrowseItem?, song: Song?, wide: Bool) -> some View {
        if let artist {
            NavigationLink(value: Route.browse(artist)) {
                Group {
                    if wide {
                        VStack(alignment: .leading, spacing: 18) {
                            ArtworkView(url: Artwork.url(artist.thumbnailUrl, size: 320), circle: true)
                                .frame(width: 120, height: 120)
                                .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
                            HStack(alignment: .bottom) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(artist.title).font(.inter(24, .bold)).lineLimit(2)
                                    Text("Artist").type(.bodySmall).foregroundStyle(Color.sonoraSecondary)
                                }
                                Spacer()
                                Image(systemName: "play.fill")
                                    .font(.system(size: 16, weight: .bold))
                                    .foregroundStyle(Color.onSonoraAccent)
                                    .frame(width: 44, height: 44)
                                    .background(Color.sonoraAccent, in: Circle())
                            }
                        }
                        .padding(20)
                        .frame(maxWidth: .infinity, minHeight: 260, alignment: .bottomLeading)
                    } else {
                        HStack(spacing: 12) {
                            ArtworkView(url: Artwork.url(artist.thumbnailUrl, size: 160), circle: true)
                                .frame(width: 56, height: 56)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(artist.title).type(.titleMedium).lineLimit(1)
                                Text("Artist").type(.bodySmall).foregroundStyle(Color.sonoraSecondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Color.sonoraSecondary)
                        }
                        .padding(12)
                    }
                }
                .background(Color.sonoraSurfaceVariant, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
            }
            .buttonStyle(.plain)
            .simultaneousGesture(TapGesture().onEnded { recents.record(artist) })
        } else if let song {
            Button {
                recents.record(song)
                player.startRadio(song)
            } label: {
                Group {
                    if wide {
                        VStack(alignment: .leading, spacing: 18) {
                            ArtworkView(url: song.artwork(320), cornerRadius: 14)
                                .frame(width: 120, height: 120)
                                .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
                            HStack(alignment: .bottom) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(song.title).font(.inter(24, .bold)).lineLimit(2)
                                    Text(song.artist).type(.bodySmall).foregroundStyle(Color.sonoraSecondary).lineLimit(1)
                                }
                                Spacer()
                                Image(systemName: "play.fill")
                                    .font(.system(size: 16, weight: .bold))
                                    .foregroundStyle(Color.onSonoraAccent)
                                    .frame(width: 44, height: 44)
                                    .background(Color.sonoraAccent, in: Circle())
                            }
                        }
                        .padding(20)
                        .frame(maxWidth: .infinity, minHeight: 260, alignment: .bottomLeading)
                    } else {
                        HStack(spacing: 12) {
                            ArtworkView(url: song.artwork(160), cornerRadius: 8)
                                .frame(width: 56, height: 56)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(song.title).type(.titleMedium).lineLimit(1)
                                Text(song.artist).type(.bodySmall).foregroundStyle(Color.sonoraSecondary).lineLimit(1)
                            }
                            Spacer()
                            Image(systemName: "play.fill")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(Color.onSonoraAccent)
                                .frame(width: 34, height: 34)
                                .background(Color.sonoraAccent, in: Circle())
                        }
                        .padding(12)
                    }
                }
                .background(Color.sonoraSurfaceVariant, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
            }
            .buttonStyle(.plain)
        }
    }

    private func searchCardShelf(items: [BrowseItem], size: CGFloat) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(items) { item in
                    NavigationLink(value: Route.browse(item)) {
                        VStack(alignment: .leading, spacing: 0) {
                            ArtworkView(url: Artwork.url(item.thumbnailUrl, size: 360), cornerRadius: 12)
                                .frame(width: size, height: size)
                            Text(item.title)
                                .type(.titleMedium)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .padding(.top, 8)
                            if !item.subtitle.isEmpty {
                                Text(item.subtitle)
                                    .type(.bodySmall)
                                    .foregroundStyle(Color.sonoraSecondary)
                                    .lineLimit(1)
                            }
                        }
                        .frame(width: size, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    .simultaneousGesture(TapGesture().onEnded { recents.record(item) })
                }
            }
            .padding(.horizontal, pageGutter)
        }
        .scrollIndicators(.hidden)
        .padding(.bottom, 16)
    }

    // MARK: Library

    @ViewBuilder private var local: some View {
        if submitted.isEmpty || query != submitted {
            ContentUnavailableView("Search your library",
                                   systemImage: "square.stack",
                                   description: Text("Liked songs, downloads, playlists and files on this \(DeviceName.short)."))
                .frame(maxWidth: .infinity)
                .padding(.top, 40)
        } else if let localResults {
            if localResults.isEmpty { ContentUnavailableView.search(text: submitted).frame(maxWidth: .infinity).padding(.top, 40) }
            ForEach(localResults) { song in
                SongRow(song: song) { player.play(localResults, startAt: localResults.firstIndex(of: song) ?? 0, source: "Search") }
                    .padding(.horizontal, pageGutter).padding(.vertical, 6)
            }
        } else {
            OndeloLoadingState()
        }
    }

    // MARK: Actions

    private func open(_ entity: RecentSearchEntity) {
        recents.record(entity)
        if let song = entity.song {
            player.startRadio(song)
        } else if let browse = entity.browse {
            navigation.open(.browse(browse))
        } else {
            submit(entity.title)
        }
    }

    private func submit(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        query = trimmed
        submitted = trimmed
        focused = false
        library.recordSearch(trimmed)
    }

    private func loadSuggestions() async {
        let text = query.trimmingCharacters(in: .whitespaces)
        if text.isEmpty { submitted = ""; suggestions = []; return }
        guard scope == .youtube, text != submitted else { suggestions = []; return }
        try? await Task.sleep(nanoseconds: 250_000_000)
        guard !Task.isCancelled else { return }
        suggestions = (try? await MusicRepository.suggestions(text)) ?? []
    }

    private func search() async {
        guard !submitted.isEmpty else { return }
        switch scope {
        case .youtube:
            #if os(macOS)
            if filter == .all { return await loadFindings() }
            #endif
            state = .loading
            do {
                let page = try await MusicRepository.search(submitted, filter: filter)
                guard !Task.isCancelled else { return }
                continuation = filter == .all ? nil : page.continuation
                state = .loaded(page.results)
            } catch is CancellationError {
            } catch {
                state = .failed(error.localizedDescription)
            }
        case .library:
            localResults = librarySearch(submitted)
        }
    }

    private func librarySearch(_ text: String) -> [Song] {
        let needle = text.lowercased()
        var seen = Set<String>()
        let pool = library.liked + DownloadManager.shared.downloaded + LocalLibrary.shared.songs
            + library.playlists.flatMap(\.songs) + library.history.map(\.song)
        return pool.filter { song in
            (song.title.lowercased().contains(needle) || song.artist.lowercased().contains(needle)
                || (song.albumName?.lowercased().contains(needle) ?? false)) && seen.insert(song.videoId).inserted
        }
    }

    private func loadMore() async {
        guard let token = continuation, !loadingMore, case .loaded(let current)? = state else { return }
        loadingMore = true
        defer { loadingMore = false }
        guard let page = try? await MusicRepository.searchMore(token, filter: filter) else { return }
        let known = Set(current.map(\.id))
        continuation = page.continuation
        state = .loaded(current + page.results.filter { !known.contains($0.id) })
    }

    private func loadMoods() async {
        guard case .loading = moods else { return }
        do { moods = .loaded(try await MusicRepository.moods()) }
        catch { moods = .failed(error.localizedDescription) }
    }
}

/// The pill search field (Android `SearchField`).
private struct SearchField: View {
    @Binding var text: String
    var focused: FocusState<Bool>.Binding
    var onSubmit: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(Color.sonoraSecondary)
                .frame(width: 32, height: 32)
            TextField("Artists, Songs, Lyrics and More", text: $text)
                .textFieldStyle(.plain)
                .type(.bodyLarge)
                .focused(focused)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .onSubmit(onSubmit)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark").font(.system(size: 13, weight: .bold))
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(Color.primary.opacity(0.12)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.leading, 8).padding(.trailing, 10)
        .frame(height: 46)
        .glass(Capsule())
    }
}

/// A searched item: its artwork, title, what it is, and a ✕ to forget it.
private struct RecentSearchRow: View {
    var entity: RecentSearchEntity
    var onTap: () -> Void
    var onRemove: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            ArtworkView(url: Artwork.url(entity.thumbnailUrl, size: 160), cornerRadius: 8, circle: entity.browseType == .artist)
                .frame(width: 52, height: 52)
            VStack(alignment: .leading, spacing: 2) {
                Text(entity.title).type(.titleMedium).lineLimit(1)
                Text(entity.subtitle).type(.bodyMedium).foregroundStyle(Color.sonoraSecondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: onRemove) {
                Image(systemName: "xmark").font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.sonoraSecondary).frame(width: 40, height: 40)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(entity.title) from recent searches")
        }
        .padding(.leading, pageGutter).padding(.trailing, 8).padding(.vertical, 6)
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onTap() }
        .contextMenu { if let song = entity.song { SongMenuItems(song: song) } }
    }
}

// MARK: - Stores

/// A song, album, artist or playlist picked from search results.
struct RecentSearchEntity: Codable, Identifiable, Hashable {
    var id: String
    var title: String
    var subtitle: String
    var thumbnailUrl: String?
    var song: Song?
    var browseId: String?
    var browseType: BrowseType?

    var browse: BrowseItem? {
        guard let browseId else { return nil }
        return BrowseItem(browseId: browseId, title: title, subtitle: subtitle, thumbnailUrl: thumbnailUrl,
                          type: browseType ?? BrowseType.of(browseId: browseId))
    }
}

@MainActor
@Observable
final class RecentSearches {
    static let shared = RecentSearches()
    private(set) var items: [RecentSearchEntity] = []
    private let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("recent-searches.json")

    private init() {
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode([RecentSearchEntity].self, from: data) {
            items = saved
        }
    }

    func record(_ song: Song) {
        let kind = song.isVideo ? String(localized: "Video") : String(localized: "Song")
        record(RecentSearchEntity(id: song.videoId, title: song.title, subtitle: "\(kind) • \(song.artist)",
                                  thumbnailUrl: song.thumbnailUrl, song: song))
    }

    func record(_ item: BrowseItem) {
        record(RecentSearchEntity(id: item.browseId, title: item.title, subtitle: item.subtitle,
                                  thumbnailUrl: item.thumbnailUrl, browseId: item.browseId, browseType: item.type))
    }

    func record(_ entity: RecentSearchEntity) {
        guard AppSettings.shared.saveSearchHistory else { return }
        items.removeAll { $0.id == entity.id }
        items.insert(entity, at: 0)
        if items.count > 30 { items.removeLast(items.count - 30) }
        save()
    }

    func remove(_ entity: RecentSearchEntity) {
        items.removeAll { $0.id == entity.id }
        save()
    }

    func clear() {
        items.removeAll()
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(items) { try? data.write(to: file, options: .atomic) }
    }
}

/// The first playlist cover in each mood or genre, fetched as its card shows.
@MainActor
@Observable
final class MoodCovers {
    static let shared = MoodCovers()
    private(set) var covers: [String: String] = [:]
    private var asked = Set<String>()

    func load(_ mood: MoodGenre) async {
        guard asked.insert(mood.id).inserted else { return }
        guard let shelves = try? await MusicRepository.shelves(browseId: mood.browseId, params: mood.params),
              let cover = shelves.flatMap(\.items).first(where: { $0.thumbnailUrl != nil })?.thumbnailUrl else { return }
        covers[mood.id] = cover
    }
}
