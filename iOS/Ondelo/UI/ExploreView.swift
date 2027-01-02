import SwiftUI

/// The Explore tab as Android lays it out: a New | Mixes switch at the top,
/// the page's big title, then its shelves. Moods and genres live on Search.
struct ExploreView: View {
    enum Page: Hashable { case new, mixes }
    @Environment(AuthStore.self) private var auth
    @State private var page: Page = .new
    @State private var newShelves: LoadState<[HomeShelf]> = .loading
    @State private var charts: [HomeShelf] = []
    @State private var mixes: LoadState<[ShelfItem]> = .loading
    @State private var showLogin = false

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                Text(page == .new ? "New" : "Mixes")
                    .type(.displayLarge)
                    .padding(.horizontal, pageGutter)
                    .padding(.top, 40)
                    .padding(.bottom, 30)
                    .id(page)
                switch page {
                case .new: newPage
                case .mixes: mixesPage
                }
            }
        }
        .scrollIndicators(.hidden)
        .safeAreaInset(edge: .top, spacing: 0) { header }
        .background(Color.sonoraBackground)
        .toolbar(.hidden, for: .navigationBar)
        .task { await loadNew() }
        .task(id: page) { if page == .mixes, case .loading = mixes { await loadMixes() } }
        .refreshable { page == .new ? await loadNew() : await loadMixes() }
        .sheet(isPresented: $showLogin) { LoginView() }
    }

    private var header: some View {
        ZStack {
            PillSegmentedControl(options: [(Page.new, String(localized: "New")), (Page.mixes, String(localized: "Mixes"))],
                                 selection: $page, stretch: false)
            HStack { Spacer(); AccountButton() }
        }
        .padding(.horizontal, pageGutter)
        .padding(.bottom, 6)
        .background(alignment: .top) {
            LinearGradient(colors: [Color.sonoraBackground, Color.sonoraBackground.opacity(0)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
        }
    }

    @ViewBuilder private var newPage: some View {
        switch newShelves {
        case .loading: FeedSkeleton()
        case .failed(let message): ErrorStateView(message: message) { Task { await loadNew() } }
        case .loaded(let shelves):
            ForEach(shelves) { FeedShelf(shelf: $0) }
            if !charts.isEmpty {
                Text("Global charts").type(.titleMedium)
                    .padding(.horizontal, pageGutter).padding(.top, 20).padding(.bottom, 4)
                ForEach(charts) { FeedShelf(shelf: $0) }
            }
        }
    }

    @ViewBuilder private var mixesPage: some View {
        if !auth.isSignedIn {
            SignInBanner { showLogin = true }
                .padding(.horizontal, pageGutter)
        } else {
            switch mixes {
            case .loading: FeedSkeleton()
            case .failed(let message): ErrorStateView(message: message) { Task { await loadMixes() } }
            case .loaded(let items):
                if items.isEmpty {
                    ContentUnavailableView("No mixes yet", systemImage: "sparkles",
                                           description: Text("Listen a little more and YouTube Music will make some."))
                        .frame(maxWidth: .infinity)
                        .padding(.top, 40)
                } else {
                    let signatureNames = [
                        "my supermix", "discover mix", "new release mix",
                        "replay mix", "archive mix", "liked music"
                    ]
                    let signature = items.filter { signatureNames.contains($0.title.lowercased()) }
                    let others = items.filter { !signatureNames.contains($0.title.lowercased()) }

                    if !signature.isEmpty {
                        LazyVGrid(columns: [
                            GridItem(.flexible(), spacing: 12),
                            GridItem(.flexible(), spacing: 12),
                            GridItem(.flexible(), spacing: 12),
                        ], spacing: 12) {
                            ForEach(signature) { item in
                                stationCard(item)
                            }
                        }
                        .padding(.horizontal, pageGutter)
                        .padding(.bottom, 24)
                    }

                    let carouselItems = signature.isEmpty ? items : others
                    if !carouselItems.isEmpty {
                        SectionHeader(title: "Your Mixes")
                        ScrollView(.horizontal) {
                            LazyHStack(alignment: .top, spacing: 14) {
                                ForEach(carouselItems) { item in
                                    featureMixCard(item)
                                }
                            }
                            .padding(.horizontal, pageGutter)
                        }
                        .scrollIndicators(.hidden)
                        .padding(.bottom, 24)
                    }
                }
            }
        }
    }

    private func stationCard(_ item: ShelfItem) -> some View {
        Button {
            if let song = item.asSong { PlayerController.shared.startRadio(song) }
        } label: {
            stationCardBody(item)
        }
        .buttonStyle(.plain)
        .overlay {
            if let browse = item.asBrowse {
                NavigationLink(value: Route.browse(browse)) {
                    stationCardBody(item)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func stationCardBody(_ item: ShelfItem) -> some View {
        ZStack {
            ArtworkView(url: Artwork.url(item.thumbnailUrl, size: 240), cornerRadius: 12)
                .blur(radius: 18)
                .scaleEffect(1.35)
            Color.black.opacity(0.28)
            Image(systemName: "waveform")
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(.white.opacity(0.92))
            VStack {
                Spacer()
                Text(item.title)
                    .font(.inter(12, .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .padding(.horizontal, 6)
                    .padding(.bottom, 10)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(.white.opacity(0.08))
        }
    }

    private func featureMixCard(_ item: ShelfItem) -> some View {
        let body = VStack(alignment: .leading, spacing: 0) {
            ArtworkView(url: Artwork.url(item.thumbnailUrl, size: 480), cornerRadius: 0)
                .frame(width: 240, height: 240)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).font(.inter(15, .bold)).foregroundStyle(.white).lineLimit(1)
                Text(item.subtitle.isEmpty ? "YouTube Music" : item.subtitle)
                    .font(.inter(12))
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(2)
            }
            .padding(12)
            .frame(width: 240, alignment: .leading)
            .background(Color.sonoraSurfaceVariant)
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(.primary.opacity(0.08))
        }

        return Group {
            if let browse = item.asBrowse {
                NavigationLink(value: Route.browse(browse)) { body }.buttonStyle(.plain)
            } else {
                Button {
                    if let song = item.asSong { PlayerController.shared.startRadio(song) }
                } label: { body }.buttonStyle(.plain)
            }
        }
    }

    private func loadNew() async {
        async let releases = MusicRepository.newReleases()
        async let chartShelves = MusicRepository.charts()
        do {
            newShelves = .loaded(try await releases)
        } catch {
            newShelves = .failed(error.localizedDescription)
        }
        charts = (try? await chartShelves) ?? []
    }

    private func loadMixes() async {
        do { mixes = .loaded(try await MusicRepository.mixes()) }
        catch { mixes = .failed(error.localizedDescription) }
    }
}

/// A mood or genre button: a solid stripe down the left and the category's
/// cover tinted to match it (Android `MoodGenreSleeve`).
struct MoodGenreCard: View {
    var mood: MoodGenre
    var cover: String?

    private var base: Color {
        if let argb = mood.color { return Color(hex: argb & 0xFFFFFF) }
        let fallback: [UInt32] = [0xCC6A55, 0xC07A92, 0x9C8AC0, 0x8090C8, 0xD0A060, 0x6A88B0, 0x7AAED0, 0x86B890]
        let hash = mood.title.unicodeScalars.reduce(UInt32(5381)) { ($0 &* 33) &+ $1.value }
        return Color(hex: fallback[Int(hash % 8)])
    }

    var body: some View {
        let stripe = base.blended(with: .black, 0.08)
        let shadow = base.blended(with: .black, 0.68)
        let highlight = base.blended(with: .white, 0.32)
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                stripe
                ZStack {
                    shadow.blended(with: highlight, 0.45)
                    if let url = Artwork.url(cover, size: 360) {
                        AsyncImage(url: url) { image in
                            image.resizable().scaledToFill()
                                .grayscale(1)
                                .colorMultiply(highlight)
                                .blendMode(.normal)
                        } placeholder: { Color.clear }
                        .overlay(shadow.blendMode(.screen).opacity(0.55))
                    }
                }
                .frame(width: geo.size.width * 0.72, height: geo.size.height)
                .clipped()
                .frame(maxWidth: .infinity, alignment: .trailing)
                LinearGradient(stops: [.init(color: .black.opacity(0.24), location: 0), .init(color: .clear, location: 0.62)],
                               startPoint: .top, endPoint: .bottom)
                Text(mood.title)
                    .font(.inter(16, .bold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
                    .lineLimit(2)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
            }
        }
        .aspectRatio(1.72, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}
