import SwiftUI

private enum CollectionSort: String, CaseIterable {
    case `default` = "Default"
    case title = "Title"
    case artist = "Artist"
    case duration = "Duration"
}

private enum CollectionFilter: String, CaseIterable {
    case all = "All"
    case favourites = "Favourites"
    case downloaded = "Downloaded"
}

/// An album or playlist page, styled after BitChord's DetailScreen with Sonora's button layout.
struct CollectionView: View {
    var item: BrowseItem
    @State private var state: LoadState<CollectionPage> = .loading
    @State private var loadingMore = false
    @State private var scrolled = false
    @State private var searching = false
    @State private var query = ""
    @State private var sort: CollectionSort = .default
    @State private var filter: CollectionFilter = .all
    @FocusState private var searchFocused: Bool
    @Environment(PlayerController.self) private var player
    @Environment(DownloadManager.self) private var downloads
    @Environment(LibraryStore.self) private var library
    @Environment(NavigationModel.self) private var navigation
    @Environment(AuthStore.self) private var auth
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var renaming = false
    @State private var newTitle = ""
    @State private var confirmDelete = false
    @State private var editError: String?
    #if os(iOS)
    @State private var glow = ArtworkGlow()
    #endif

    var body: some View {
        Group {
            switch state {
            case .loading: OndeloLoadingState().frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let message): ErrorStateView(message: message) { Task { await load() } }
            case .loaded(let page): content(page)
            }
        }
        .navigationTitle(scrolled ? item.title : "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(scrolled ? .visible : .hidden, for: .navigationBar)
        .task { await load() }
        .alert("Rename Playlist", isPresented: $renaming) {
            TextField("Name", text: $newTitle)
            Button("Cancel", role: .cancel) {}
            Button("Save") { Task { await rename() } }
        }
        .confirmationDialog("Delete this playlist from your YouTube Music account?", isPresented: $confirmDelete,
                            titleVisibility: .visible) {
            Button("Delete Playlist", role: .destructive) { Task { await deletePlaylist() } }
        }
        .alert("Couldn't change the playlist", isPresented: Binding(get: { editError != nil },
                                                                    set: { if !$0 { editError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(editError ?? "") }
    }

    /// Where the cover, the filters and the songs all start.
    private var edge: CGFloat {
        #if os(macOS)
        24
        #else
        16
        #endif
    }

    private func filteredSongs(_ songs: [Song]) -> [Song] {
        var result = songs
        switch filter {
        case .all: break
        case .favourites:
            result = result.filter { library.isLiked($0) }
        case .downloaded:
            result = result.filter { downloads.isDownloaded($0) }
        }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty {
            result = result.filter {
                $0.title.localizedCaseInsensitiveContains(q) || $0.artist.localizedCaseInsensitiveContains(q)
            }
        }
        switch sort {
        case .default: break
        case .title: result.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        case .artist: result.sort { $0.artist.localizedCaseInsensitiveCompare($1.artist) == .orderedAscending }
        case .duration: result.sort { ($0.durationSeconds ?? 0) > ($1.durationSeconds ?? 0) }
        }
        return result
    }

    private func playtimeString(for songs: [Song]) -> String? {
        let total = songs.compactMap(\.durationSeconds).reduce(0, +)
        guard total > 0 else { return nil }
        let mins = Int(total / 60)
        if mins >= 60 { return "\(mins / 60) hr \(mins % 60) min" }
        return "\(mins) min"
    }

    private func content(_ page: CollectionPage) -> some View {
        let displayed = filteredSongs(page.songs)
        let firstArtist = page.songs.first
        let metaParts: [String] = [
            item.type == .album ? "Album" : "Playlist",
            "\(page.songs.count) \(page.songs.count == 1 ? "Track" : "Tracks")",
            playtimeString(for: page.songs)
        ].compactMap { $0 }

        let artworkURL = Artwork.url(page.thumbnailUrl ?? item.thumbnailUrl, size: 1200)
        let metaLine = metaParts.joined(separator: " · ")
        let onPlayAction = { player.play(displayed.isEmpty ? page.songs : displayed, source: page.title) }
        let onShuffleAction = { player.play(displayed.isEmpty ? page.songs : displayed, source: page.title, shuffle: true) }
        let onAddAction = {
            let saved = library.toggleSaved(SavedPage(
                browseId: item.browseId, title: page.title, subtitle: page.subtitle,
                thumbnailUrl: page.thumbnailUrl ?? item.thumbnailUrl, kind: item.type == .album ? "album" : "playlist"))
            // On the account too, unless it's already the account's own.
            if let playlistId = page.playlistId, auth.isSignedIn, !page.isOwned {
                Task { try? await InnerTube.shared.savePlaylist(playlistId, saved: saved) }
            }
        }

        return Group {
            if horizontalSizeClass == .regular {
                // iPad Proposal B: Sticky left hero column + independent scrolling tracklist.
                HStack(alignment: .top, spacing: 28) {
                    ScrollView(showsIndicators: false) {
                        CollectionSidePanel(
                            title: page.title,
                            subtitle: page.subtitle,
                            metaLine: metaLine,
                            artistId: item.type == .album ? firstArtist?.artistId : nil,
                            artwork: artworkURL,
                            description: page.description,
                            animatedArtist: item.type == .album ? firstArtist?.artist : nil,
                            isSaved: library.isSaved(item.browseId),
                            onPlay: onPlayAction,
                            onShuffle: onShuffleAction,
                            onAdd: onAddAction
                        )
                        .padding(.bottom, FloatingBars.inset(hasMiniPlayer: player.currentSong != nil, tabBarAtTop: true) + 16)
                    }
                    .frame(width: 310)

                    List {
                        trackRowsContent(page: page, displayed: displayed)
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .scrollDismissesKeyboard(.interactively)
                    .contentMargins(.bottom, FloatingBars.inset(hasMiniPlayer: player.currentSong != nil, tabBarAtTop: true), for: .scrollContent)
                }
                .padding(.horizontal, pageGutter)
                .padding(.top, 12)
            } else {
                List {
                    CollectionHeader(
                        title: page.title,
                        subtitle: page.subtitle,
                        metaLine: metaLine,
                        artistId: item.type == .album ? firstArtist?.artistId : nil,
                        artwork: artworkURL,
                        description: page.description,
                        animatedArtist: item.type == .album ? firstArtist?.artist : nil,
                        isSaved: library.isSaved(item.browseId),
                        onPlay: onPlayAction,
                        onShuffle: onShuffleAction,
                        onAdd: onAddAction
                    )
                    .onGeometryChange(for: CGFloat.self, of: { $0.frame(in: .named("collection")).minY }) { minY in
                        let now = -minY > 300
                        if now != scrolled { withAnimation(.easeInOut(duration: 0.2)) { scrolled = now } }
                    }
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)

                    trackRowsContent(page: page, displayed: displayed)
                }
                .coordinateSpace(name: "collection")
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .scrollDismissesKeyboard(.interactively)
                .contentMargins(.bottom, FloatingBars.inset(hasMiniPlayer: player.currentSong != nil, tabBarAtTop: false), for: .scrollContent)
                .ignoresSafeArea(edges: .top)
            }
        }
        #if os(macOS)
        .background {
            ArtworkView(url: Artwork.url(page.thumbnailUrl ?? item.thumbnailUrl, size: 300), cornerRadius: 0)
                .scaledToFill()
                .blur(radius: 75)
                .overlay(Color.black.opacity(0.62))
                .ignoresSafeArea()
        }
        #else
        .background { ArtworkBackdrop(glow: glow) }
        .environment(\.artworkGlow, glow)
        .task(id: Artwork.url(page.thumbnailUrl ?? item.thumbnailUrl, size: 300)) { await glow.show(still: Artwork.url(page.thumbnailUrl ?? item.thumbnailUrl, size: 300)) }
        #endif
        .environment(\.colorScheme, .dark)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        searching.toggle()
                        if searching { searchFocused = true } else { query = "" }
                    }
                } label: {
                    Image(systemName: "magnifyingglass")
                }
                .accessibilityLabel(searching ? "Close search" : "Search this list")

                Menu {
                    ForEach(CollectionSort.allCases, id: \.self) { option in
                        Button {
                            sort = option
                        } label: {
                            if sort == option {
                                Label(option.rawValue, systemImage: "checkmark")
                            } else {
                                Text(option.rawValue)
                            }
                        }
                    }
                } label: {
                    Image(systemName: "line.3.horizontal.decrease")
                }

                Menu {
                    Button { player.addToQueue(page.songs) } label: { Label("Add to Queue", systemImage: "text.line.last.and.arrowtriangle.forward") }
                    Button { navigation.playlistPickerSongs = page.songs } label: { Label("Add to Playlist…", systemImage: "text.badge.plus") }
                    Button { downloads.download(page.songs) } label: { Label("Download All", systemImage: "arrow.down.circle") }
                    if page.isOwned {
                        Divider()
                        Button { newTitle = page.title; renaming = true } label: { Label("Rename", systemImage: "pencil") }
                        Button(role: .destructive) { confirmDelete = true } label: { Label("Delete Playlist", systemImage: "trash") }
                    }
                    if let playlistId = page.playlistId {
                        if auth.isSignedIn && !page.isOwned {
                            Button { Task { try? await InnerTube.shared.savePlaylist(playlistId, saved: true) } } label: {
                                Label("Save to Library", systemImage: "plus.circle")
                            }
                        }
                        ShareLink(item: URL(string: "https://music.youtube.com/playlist?list=\(playlistId)")!) {
                            Label("Share", systemImage: "square.and.arrow.up")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                }
            }
        }
    }

    private func load() async {
        do {
            let page = item.type == .album
                ? try await MusicRepository.album(item.browseId)
                : try await MusicRepository.playlist(item.browseId)
            state = .loaded(page)
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    private var editablePlaylistId: String? {
        guard case .loaded(let page) = state, page.isOwned else { return nil }
        return page.playlistId ?? (item.browseId.hasPrefix("VL") ? String(item.browseId.dropFirst(2)) : item.browseId)
    }

    private func remove(_ song: Song) async {
        guard let playlistId = editablePlaylistId, let setVideoId = song.setVideoId,
              case .loaded(var page) = state else { return }
        let backup = page
        page.songs.removeAll { $0.setVideoId == setVideoId }
        state = .loaded(page)
        do {
            try await InnerTube.shared.removeFromPlaylist(playlistId, videoId: song.videoId, setVideoId: setVideoId)
        } catch {
            state = .loaded(backup)
            editError = error.localizedDescription
        }
    }

    private func rename() async {
        let title = newTitle.trimmingCharacters(in: .whitespaces)
        guard let playlistId = editablePlaylistId, !title.isEmpty, case .loaded(var page) = state else { return }
        do {
            try await InnerTube.shared.renamePlaylist(playlistId, title: title)
            page.title = title
            state = .loaded(page)
        } catch {
            editError = error.localizedDescription
        }
    }

    private func deletePlaylist() async {
        guard let playlistId = editablePlaylistId else { return }
        do {
            try await InnerTube.shared.deletePlaylist(playlistId)
            dismiss()
        } catch {
            editError = error.localizedDescription
        }
    }

    @ViewBuilder
    private func trackRowsContent(page: CollectionPage, displayed: [Song]) -> some View {
        if searching {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.white.opacity(0.6))
                TextField("Search in \(page.title)", text: $query)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .clearTextEditor(focused: searchFocused)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.white.opacity(0.6))
                    }.buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(0.10)))
            #if os(macOS)
            .padding(.bottom, 10)
            #endif
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 4, leading: edge, bottom: 8, trailing: edge))
            .listRowBackground(Color.clear)
        }

        if !page.songs.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(CollectionFilter.allCases, id: \.self) { option in
                        let selected = filter == option
                        Button {
                            withAnimation(.easeInOut(duration: 0.18)) { filter = option }
                        } label: {
                            Text(option.rawValue)
                                .font(.inter(13, .semibold))
                                .foregroundStyle(selected ? .black : .white.opacity(0.82))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .background(Capsule().fill(selected ? Color.white : Color.white.opacity(0.12)))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, edge)
                #if os(macOS)
                .padding(.bottom, 10)
                #endif
            }
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 8, trailing: 0))
            .listRowBackground(Color.clear)
        }

        ForEach(Array(displayed.enumerated()), id: \.offset) { index, song in
            SongRow(song: song, index: index + 1, showArtwork: item.type != .album,
                    onRemove: page.isOwned && song.setVideoId != nil ? { Task { await remove(song) } } : nil) {
                player.play(displayed, startAt: index, source: page.title)
            }
            .onAppear {
                if index == displayed.count - 1 && filter == .all && query.isEmpty {
                    Task { await loadMore() }
                }
            }
            .swipeActions {
                if page.isOwned, song.setVideoId != nil {
                    Button("Remove", role: .destructive) { Task { await remove(song) } }
                }
            }
            #if os(macOS)
            .listRowInsets(EdgeInsets(top: 6, leading: edge, bottom: 6, trailing: edge))
            .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
            #endif
            .listRowBackground(Color.clear)
        }
        if loadingMore { OndeloLoadingMark(size: 24).frame(maxWidth: .infinity).listRowBackground(Color.clear) }
    }

    private func loadMore() async {
        guard case .loaded(var page) = state, let token = page.continuation, !loadingMore else { return }
        loadingMore = true
        defer { loadingMore = false }
        guard let more = try? await MusicRepository.playlistMore(token) else { return }
        let known = Set(page.songs.map(\.videoId))
        page.songs += more.songs.filter { !known.contains($0.videoId) }
        page.continuation = more.continuation
        state = .loaded(page)
    }
}

private struct CollectionSidePanel: View {
    var title: String
    var subtitle: String
    var metaLine: String = ""
    var artistId: String? = nil
    var artwork: URL?
    var localArtwork: URL? = nil
    var description: String? = nil
    var animatedArtist: String? = nil
    var isSaved: Bool = false
    var onPlay: () -> Void
    var onShuffle: () -> Void
    var onAdd: (() -> Void)? = nil
    @Environment(NavigationModel.self) private var navigation
    @State private var expanded = false

    var body: some View {
        let cleanArtist = animatedArtist ?? subtitle.components(separatedBy: " • ").first?.trimmingCharacters(in: .whitespaces)
        VStack(spacing: 14) {
            AnimatedArtworkView(
                title: cleanArtist == nil ? nil : title,
                artist: cleanArtist,
                album: title,
                artworkURL: artwork,
                localFile: localArtwork,
                cornerRadius: 16
            )
            .frame(width: 240, height: 240)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .shadow(color: .black.opacity(0.42), radius: 18, y: 8)

            VStack(spacing: 4) {
                Text(title)
                    .font(.inter(24, .bold))
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                if !subtitle.isEmpty {
                    if let artistId, let artistName = cleanArtist, !artistName.isEmpty {
                        Button {
                            navigation.open(Route.browse(BrowseItem(browseId: artistId, title: artistName, subtitle: "", type: .artist)))
                        } label: {
                            Text(artistName)
                                .font(.inter(15, .medium))
                                .foregroundStyle(.white.opacity(0.78))
                        }
                        .buttonStyle(.plain)
                    } else {
                        Text(subtitle)
                            .font(.inter(14, .medium))
                            .foregroundStyle(.white.opacity(0.72))
                            .multilineTextAlignment(.center)
                    }
                }
                if !metaLine.isEmpty {
                    Text(metaLine)
                        .font(.inter(12, .medium))
                        .foregroundStyle(.white.opacity(0.56))
                        .multilineTextAlignment(.center)
                        .padding(.top, 2)
                }
            }

            HStack(spacing: 12) {
                Button(action: onShuffle) {
                    Image(systemName: "shuffle")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 48, height: 48)
                        .glass(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Shuffle")

                Button(action: onPlay) {
                    Label("Play", systemImage: "play.fill")
                        .font(.inter(16, .semibold))
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        .background(Capsule().fill(.white))
                }
                .buttonStyle(.plain)

                Button(action: onAdd ?? onPlay) {
                    Image(systemName: isSaved ? "checkmark" : "plus")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(.white)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 48, height: 48)
                        .glass(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isSaved ? "Remove from Library" : "Add to Library")
            }

            if let description, !description.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("About")
                        .font(.inter(14, .semibold))
                        .foregroundStyle(.white.opacity(0.9))
                    Text(description)
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.68))
                        .lineLimit(expanded ? nil : 4)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.white.opacity(0.07)))
                .onTapGesture { withAnimation { expanded.toggle() } }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 12)
    }
}

struct CollectionHeader: View {
    var title: String
    var subtitle: String
    var metaLine: String = ""
    var artistId: String? = nil
    var artwork: URL?
    var localArtwork: URL? = nil
    var description: String? = nil
    var animatedArtist: String? = nil
    var isSaved: Bool = false
    var onPlay: () -> Void
    var onShuffle: () -> Void
    var onAdd: (() -> Void)? = nil
    @Environment(NavigationModel.self) private var navigation
    @State private var expanded = false

    var body: some View {
        let cleanArtist = animatedArtist ?? subtitle.components(separatedBy: " • ").first?.trimmingCharacters(in: .whitespaces)
        #if os(macOS)
        WideCollectionHeader(title: title, subtitle: subtitle, metaLine: metaLine, artist: cleanArtist, artistId: artistId,
                             artwork: artwork, localArtwork: localArtwork, description: description, isSaved: isSaved,
                             onPlay: onPlay, onShuffle: onShuffle, onAdd: onAdd)
        #else
        VStack(spacing: 14) {
            AnimatedArtworkView(
                title: cleanArtist == nil ? nil : title,
                artist: cleanArtist,
                album: title,
                artworkURL: artwork,
                localFile: localArtwork,
                cornerRadius: 0
            )
            .frame(maxWidth: .infinity)
            .aspectRatio(1, contentMode: .fit)
            .clipped()
            .modifier(ArtworkFade())

            VStack(spacing: 4) {
                Text(title)
                    .font(.inter(24, .bold))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                if !subtitle.isEmpty {
                    if let artistId, let artistName = cleanArtist, !artistName.isEmpty {
                        Button {
                            navigation.open(Route.browse(BrowseItem(browseId: artistId, title: artistName, subtitle: "", type: .artist)))
                        } label: {
                            Text(artistName)
                                .font(.inter(15, .medium))
                                .foregroundStyle(.white.opacity(0.78))
                        }
                        .buttonStyle(.plain)
                    } else {
                        Text(subtitle)
                            .font(.inter(14, .medium))
                            .foregroundStyle(.white.opacity(0.72))
                            .multilineTextAlignment(.center)
                    }
                }
                if !metaLine.isEmpty {
                    Text(metaLine)
                        .font(.inter(12, .medium))
                        .foregroundStyle(.white.opacity(0.56))
                        .lineLimit(1)
                        .padding(.top, 2)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, -12)

            HStack(spacing: 14) {
                Button(action: onShuffle) {
                    Image(systemName: "shuffle")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 50, height: 50)
                        .glass(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Shuffle")

                Button(action: onPlay) {
                    Label("Play", systemImage: "play.fill")
                        .font(.inter(16, .semibold))
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .frame(height: 50)
                        .background(Capsule().fill(.white))
                }
                .buttonStyle(.plain)

                Button(action: onAdd ?? onPlay) {
                    Image(systemName: isSaved ? "checkmark" : "plus")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.white)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 50, height: 50)
                        .glass(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isSaved ? "Remove from Library" : "Add to Library")
            }
            .padding(.horizontal, 20)
            if let description, !description.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("About")
                        .font(.inter(14, .semibold))
                        .foregroundStyle(.white.opacity(0.9))
                    Text(description)
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.68))
                        .lineLimit(expanded ? nil : 2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.white.opacity(0.07)))
                .padding(.horizontal, 16)
                .onTapGesture { withAnimation { expanded.toggle() } }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityHint(expanded ? "Shows less" : "Shows the full text")
                .accessibilityAction { withAnimation { expanded.toggle() } }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 12)
        #endif
    }
}
