import SwiftUI

struct ArtistView: View {
    var browseId: String
    var title: String
    @State private var state: LoadState<ArtistPage> = .loading
    @State private var showAbout = false
    @State private var scrolled = false
    @State private var art: ArtistArt?
    #if os(iOS)
    @State private var glow = ArtworkGlow()
    #endif
    @Environment(PlayerController.self) private var player
    @Environment(AuthStore.self) private var auth
    @Environment(LibraryStore.self) private var library
    @Environment(AppSettings.self) private var settings
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        Group {
            switch state {
            case .loading: OndeloLoadingState().frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let message): ErrorStateView(message: message) { Task { await load() } }
            case .loaded(let page): content(page)
            }
        }
        .navigationTitle(scrolled ? title : "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(scrolled ? .visible : .hidden, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ShareLink(item: URL(string: "https://music.youtube.com/channel/\(browseId)")!) {
                    Image(systemName: "square.and.arrow.up")
                }
                .accessibilityLabel("Share")
            }
        }
        .task { await load() }
    }

    private func content(_ page: ArtistPage) -> some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    header(page)
                        .onGeometryChange(for: CGFloat.self, of: { $0.frame(in: .named("artist")).minY }) { minY in
                            let now = -minY > 280
                            if now != scrolled { withAnimation(.easeInOut(duration: 0.2)) { scrolled = now } }
                        }

                    if !page.songs.isEmpty {
                        topSongsSection(page, width: proxy.size.width)
                    }

                    ForEach(page.shelves) { shelf in
                        artistShelf(shelf)
                    }

                    if (page.description?.isEmpty == false) || (page.subscribers?.isEmpty == false) {
                        VStack(alignment: .leading, spacing: 10) {
                            if let about = page.description, !about.isEmpty {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("About")
                                        .font(.inter(15, .semibold))
                                        .foregroundStyle(.white.opacity(0.92))
                                    Text(about)
                                        .font(.subheadline)
                                        .foregroundStyle(.white.opacity(0.68))
                                        .lineLimit(showAbout ? nil : 3)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(14)
                                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.white.opacity(0.07)))
                                .onTapGesture { withAnimation { showAbout.toggle() } }
                                .accessibilityElement(children: .combine)
                                .accessibilityAddTraits(.isButton)
                                .accessibilityHint(showAbout ? "Shows less" : "Shows the full text")
                                .accessibilityAction { withAnimation { showAbout.toggle() } }
                            }
                            if let subscribers = page.subscribers, !subscribers.isEmpty {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(subscribers)
                                        .font(.inter(20, .bold))
                                        .foregroundStyle(.white)
                                    Text("Subscribers")
                                        .font(.inter(12, .medium))
                                        .foregroundStyle(.white.opacity(0.65))
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(14)
                                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.white.opacity(0.07)))
                            }
                        }
                        .padding(.horizontal)
                    }
                }
                .padding(.bottom, 24)
            }
            .coordinateSpace(name: "artist")
            .contentMargins(.bottom, FloatingBars.inset(hasMiniPlayer: player.currentSong != nil, tabBarAtTop: horizontalSizeClass == .regular), for: .scrollContent)
            .ignoresSafeArea(edges: .top)
        }
        #if os(macOS)
        .background {
            ArtworkView(url: heroPhoto(page) ?? Artwork.url(page.thumbnailUrl, size: 300), cornerRadius: 0)
                .scaledToFill()
                .blur(radius: 75)
                .overlay(Color.black.opacity(0.62))
                .ignoresSafeArea()
        }
        #else
        .background { ArtworkBackdrop(glow: glow) }
        .environment(\.artworkGlow, glow)
        .task(id: heroPhoto(page) ?? Artwork.url(page.thumbnailUrl, size: 300)) { await glow.show(still: heroPhoto(page) ?? Artwork.url(page.thumbnailUrl, size: 300)) }
        #endif
        .environment(\.colorScheme, .dark)
    }

    /// BitChord-style horizontal 4-row-per-column Top Songs grid (up to 20 songs).
    private func topSongsSection(_ page: ArtistPage, width: CGFloat) -> some View {
        let top = Array(page.songs.prefix(20))
        let columns = stride(from: 0, to: top.count, by: 4).map {
            Array(top[$0..<min($0 + 4, top.count)])
        }
        let columnWidth = max(min(width - 52, 420), 260)

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Top songs").font(.title3.bold())
                Spacer()
                if let more = page.moreSongsBrowseId {
                    NavigationLink(value: Route.browse(BrowseItem(browseId: more, title: "\(page.name) — Songs",
                                                                  subtitle: "", type: .playlist))) {
                        Text("See All")
                            .font(.inter(14, .semibold))
                            .foregroundStyle(.white.opacity(0.75))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(Array(columns.enumerated()), id: \.offset) { colIndex, column in
                        VStack(spacing: 4) {
                            ForEach(Array(column.enumerated()), id: \.offset) { rowIndex, song in
                                let flatIndex = colIndex * 4 + rowIndex
                                SongRow(song: song) {
                                    player.play(page.songs, startAt: flatIndex, source: page.name)
                                }
                            }
                        }
                        .frame(width: columnWidth)
                    }
                }
                .padding(.horizontal)
            }
        }
    }

    #if os(macOS)
    private func header(_ page: ArtistPage) -> some View {
        WideArtistHeader(page: page, art: art, moving: !scrolled, subscribed: subscribed, canSubscribe: auth.isSignedIn,
                         onPlay: { play(page) }, onShuffle: { shuffle(page) }, onSubscribe: { toggleSaved(page) })
    }
    #else
    private func artistShelf(_ shelf: HomeShelf) -> some View {
        let cap = horizontalSizeClass == .regular ? 12 : 5
        let capped = HomeShelf(
            title: shelf.title,
            strapline: shelf.strapline,
            items: Array(shelf.items.prefix(cap)),
            moreBrowseId: shelf.moreBrowseId,
            moreParams: shelf.moreParams
        )
        return VStack(alignment: .leading, spacing: 0) {
            if shelf.items.count > cap && shelf.moreBrowseId == nil {
                HStack {
                    Text(shelf.title).type(.headlineMedium)
                    Spacer()
                    NavigationLink {
                        ScrollView {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 12)], spacing: 18) {
                                ForEach(shelf.items) { ShelfCard(item: $0, size: nil) }
                            }
                            .padding(pageGutter)
                        }
                        .background(Color.sonoraBackground)
                        .navigationTitle(shelf.title)
                        .navigationBarTitleDisplayMode(.inline)
                    } label: {
                        Text("Show all").type(.titleSmall).foregroundStyle(.white.opacity(0.72))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, pageGutter)
                .padding(.vertical, 10)
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(capped.items) { item in
                            ShelfCard(item: item, size: item.isVideo ? 248 : 150)
                        }
                    }
                    .padding(.horizontal, pageGutter)
                }
                .scrollIndicators(.hidden)
                .padding(.bottom, 24)
            } else {
                ShelfView(shelf: capped)
            }
        }
    }

    private func header(_ page: ArtistPage) -> some View {
        Group {
            if horizontalSizeClass == .regular {
                // iPad: full-bleed widescreen banner matching widePhoto + wideVideo without cutting off the top.
                ArtistHero(still: Artwork.url(page.thumbnailUrl, size: 1200),
                           photo: art?.widePhoto ?? art?.photo,
                           video: settings.animatedCanvas ? (art?.wideVideo ?? art?.video) : nil,
                           moving: !scrolled)
                    .frame(maxWidth: .infinity)
                    .frame(height: 440)
                    .clipped()
                    .overlay {
                        LinearGradient(colors: [.clear, .black.opacity(0.45)], startPoint: .center, endPoint: .bottom)
                            .allowsHitTesting(false)
                    }
                    .mask {
                        LinearGradient(stops: [
                            .init(color: .black, location: 0.0),
                            .init(color: .black, location: 0.74),
                            .init(color: .clear, location: 1.0),
                        ], startPoint: .top, endPoint: .bottom)
                    }
                    .overlay(alignment: .bottom) {
                        HStack(alignment: .bottom, spacing: 16) {
                            VStack(alignment: .leading, spacing: 4) {
                                ArtistName(name: page.name, art: art, logoSize: CGSize(width: 280, height: 100)) {
                                    Text(page.name)
                                        .font(.inter(38, .bold))
                                        .lineLimit(2)
                                }
                                if let subscribers = page.subscribers {
                                    Text("\(subscribers) subscribers")
                                        .font(.inter(14, .medium))
                                        .foregroundStyle(.white.opacity(0.76))
                                }
                            }
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.4), radius: 10)

                            Spacer(minLength: 12)

                            HStack(spacing: 10) {
                                Button { play(page) } label: {
                                    Label("Play", systemImage: "play.fill")
                                        .font(.inter(15, .semibold))
                                        .foregroundStyle(.black)
                                        .padding(.horizontal, 22)
                                        .frame(height: 46)
                                        .background(Capsule().fill(.white))
                                        .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
                                }
                                .buttonStyle(.plain)
                                .disabled(page.songs.isEmpty && page.shuffle == nil)

                                Button { shuffle(page) } label: {
                                    Image(systemName: "shuffle")
                                        .font(.system(size: 18, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .frame(width: 46, height: 46)
                                        .glass(Circle())
                                }
                                .buttonStyle(.plain)
                                .disabled(page.shuffle == nil && page.songs.isEmpty)
                                .accessibilityLabel("Shuffle")

                                Button { toggleSaved(page) } label: {
                                    Image(systemName: subscribed ? "checkmark" : "plus")
                                        .font(.system(size: 18, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .contentTransition(.symbolEffect(.replace))
                                        .frame(width: 46, height: 46)
                                        .glass(Circle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(subscribed ? "Remove from Library" : "Add to Library")
                            }
                        }
                        .padding(.horizontal, pageGutter)
                        .padding(.bottom, 16)
                    }
            } else {
                VStack(spacing: 14) {
                    ArtistHero(still: Artwork.url(page.thumbnailUrl, size: 1200),
                               photo: art?.photo,
                               video: settings.animatedCanvas ? art?.video : nil,
                               moving: !scrolled)
                        .frame(maxWidth: .infinity)
                        .aspectRatio(1, contentMode: .fit)
                        .clipped()
                        .modifier(ArtworkFade())
                        .frame(maxWidth: .infinity)
                        .overlay(alignment: .bottom) {
                            VStack(spacing: 4) {
                                ArtistName(name: page.name, art: art, logoSize: CGSize(width: 260, height: 120)) {
                                    Text(page.name)
                                        .font(.inter(34, .bold))
                                        .multilineTextAlignment(.center)
                                }
                                if let subscribers = page.subscribers {
                                    Text("\(subscribers) subscribers")
                                        .font(.inter(14, .medium))
                                        .foregroundStyle(.white.opacity(0.72))
                                }
                            }
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.35), radius: 8)
                            .padding(.horizontal, 20)
                            .padding(.bottom, 8)
                        }
                    HStack(spacing: 24) {
                        Button { shuffle(page) } label: {
                            Image(systemName: "shuffle")
                                .font(.system(size: 19, weight: .semibold))
                                .foregroundStyle(.primary)
                                .frame(width: 52, height: 52)
                                .glass(Circle())
                        }
                        .buttonStyle(.plain)
                        .disabled(page.shuffle == nil && page.songs.isEmpty)
                        .accessibilityLabel("Shuffle")

                        Button { play(page) } label: {
                            Image(systemName: "play.fill")
                                .font(.system(size: 28, weight: .bold))
                                .foregroundStyle(.black)
                                .frame(width: 70, height: 70)
                                .background(Circle().fill(.white))
                                .shadow(color: .black.opacity(0.25), radius: 12, y: 6)
                        }
                        .buttonStyle(.plain)
                        .disabled(page.songs.isEmpty && page.shuffle == nil)
                        .accessibilityLabel("Play")

                        Button { toggleSaved(page) } label: {
                            Image(systemName: subscribed ? "checkmark" : "plus")
                                .font(.system(size: 20, weight: .semibold))
                                .foregroundStyle(.primary)
                                .contentTransition(.symbolEffect(.replace))
                                .frame(width: 52, height: 52)
                                .glass(Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(subscribed ? "Remove from Library" : "Add to Library")
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal)
                    .padding(.vertical, 4)
                }
            }
        }
    }
    #endif

    /// Apple's photograph, where the header shows it.
    private func heroPhoto(_ page: ArtistPage) -> URL? {
        #if os(macOS)
        art?.widePhoto
        #else
        horizontalSizeClass == .regular ? (art?.widePhoto ?? art?.photo) : art?.photo
        #endif
    }

    private func shuffle(_ page: ArtistPage) {
        if let shuffle = page.shuffle {
            player.playWatchTarget(shuffle, source: page.name)
        } else if !page.songs.isEmpty {
            player.play(page.songs, source: page.name, shuffle: true)
        }
    }

    private func play(_ page: ArtistPage) {
        if !page.songs.isEmpty {
            player.play(page.songs, source: page.name)
        } else if let shuffle = page.shuffle {
            player.playWatchTarget(shuffle, source: page.name)
        }
    }

    private var subscribed: Bool { library.isSaved(browseId) }

    /// Into the library here, and as a subscription on the account.
    private func toggleSaved(_ page: ArtistPage) {
        let value = library.toggleSaved(SavedPage(browseId: browseId, title: page.name, subtitle: "Artist",
                                                  thumbnailUrl: page.thumbnailUrl, kind: "artist"))
        guard auth.isSignedIn else { return }
        Task { try? await InnerTube.shared.subscribe(browseId, subscribed: value) }
    }

    private func load() async {
        do {
            let page = try await MusicRepository.artist(browseId)
            state = .loaded(page)
            let found = await ArtistArtService.shared.art(browseId: browseId, page: page)
            withAnimation(.easeInOut(duration: 0.5)) { art = found }
        } catch {
            state = .failed(error.localizedDescription)
        }
    }
}

/// An artist's picture: YouTube's at once, then Apple's photograph, then its looping video.
struct ArtistHero: View {
    var still: URL?
    var photo: URL?
    var video: URL?
    /// Off once it's scrolled away.
    var moving: Bool
    @Environment(NavigationModel.self) private var navigation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // The colour sets the size; the pictures fill it and are cropped.
        Color.clear
            .overlay { ArtworkView(url: still, cornerRadius: 0) }
            .overlay {
                // Cropped from the foot on a wide banner, so nobody loses the top of their head.
                GeometryReader { geo in
                    ZStack {
                        if let photo { ArtworkView(url: photo, cornerRadius: 0).transition(.opacity) }
                        if let video, !reduceMotion {
                            FullScreenArtworkVideo(url: video, isPlaying: moving && !navigation.showNowPlaying)
                        }
                    }
                    .frame(width: geo.size.width, height: max(geo.size.height, geo.size.width * 9 / 16))
                }
            }
            .clipped()
    }
}

/// The artist's name: Apple's drawn logo where there is one, the plain text until it has loaded.
struct ArtistName<Plain: View>: View {
    var name: String
    var art: ArtistArt?
    var logoSize: CGSize
    @ViewBuilder var plain: Plain

    var body: some View {
        if let logo = art?.logo, let aspect = art?.logoAspect {
            AsyncImage(url: logo, transaction: Transaction(animation: .easeInOut(duration: 0.3))) { phase in
                if let image = phase.image {
                    let height = min(logoSize.height, logoSize.width / aspect)
                    image.resizable().frame(width: height * aspect, height: height)
                } else {
                    plain
                }
            }
            .accessibilityLabel(name)
        } else {
            plain
        }
    }
}
