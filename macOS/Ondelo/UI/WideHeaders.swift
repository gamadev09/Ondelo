import SwiftUI

/// An album or playlist's header on a wide page: the cover beside its details.
struct WideCollectionHeader: View {
    var title: String
    var subtitle: String
    var metaLine: String
    var artist: String?
    var artistId: String?
    var artwork: URL?
    var localArtwork: URL?
    var description: String?
    var isSaved: Bool
    var onPlay: () -> Void
    var onShuffle: () -> Void
    var onAdd: (() -> Void)?
    @Environment(NavigationModel.self) private var navigation
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .bottom, spacing: 28) {
                AnimatedArtworkView(title: artist == nil ? nil : title, artist: artist, album: title,
                                    artworkURL: artwork, localFile: localArtwork, cornerRadius: 12)
                    .frame(width: 240, height: 240)
                    .shadow(color: .black.opacity(0.35), radius: 20, y: 10)
                VStack(alignment: .leading, spacing: 8) {
                    Text(title).type(.displayLarge).lineLimit(2)
                    if let artistId, let artist, !artist.isEmpty {
                        Button(artist) {
                            navigation.open(.browse(BrowseItem(browseId: artistId, title: artist, subtitle: "", type: .artist)))
                        }
                        .buttonStyle(.plain).font(.inter(17, .medium)).foregroundStyle(.white.opacity(0.85))
                    } else if !subtitle.isEmpty {
                        Text(subtitle).font(.inter(15, .medium)).foregroundStyle(.white.opacity(0.72)).lineLimit(2)
                    }
                    if !metaLine.isEmpty { Text(metaLine).type(.bodySmall).foregroundStyle(.white.opacity(0.56)) }
                    HStack(spacing: 10) {
                        PlayPill(action: onPlay)
                        GlassDiscButton(systemImage: "shuffle", active: false, action: onShuffle).named("Shuffle")
                        if let onAdd {
                            GlassDiscButton(systemImage: isSaved ? "checkmark" : "plus", active: isSaved, action: onAdd).named("Add to Library")
                        }
                    }
                    .padding(.top, 6)
                }
                Spacer(minLength: 0)
            }
            // Under the cover, so opening it only pushes the songs down.
            if let description, !description.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(description).type(.bodyMedium).foregroundStyle(.white.opacity(0.65))
                        .lineLimit(expanded ? nil : 2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button(expanded ? "Less" : "More") { withAnimation(.smooth(duration: 0.25)) { expanded.toggle() } }
                        .buttonStyle(.plain).font(.inter(13, .semibold))
                }
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 24)
        .padding(.top, 72)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// An artist's header: a banner across the page with the name over its foot.
struct WideArtistHeader: View {
    var page: ArtistPage
    var art: ArtistArt?
    var moving = true
    var subscribed: Bool
    var canSubscribe: Bool
    var onPlay: () -> Void
    var onShuffle: () -> Void
    var onSubscribe: () -> Void

    var body: some View {
        // A square video still fills the banner when there's no wide one.
        ArtistHero(still: Artwork.url(page.thumbnailUrl, size: 1600), photo: art?.widePhoto, video: art?.wideVideo ?? art?.video, moving: moving)
            .frame(maxWidth: .infinity)
            .frame(height: 420)
            .clipped()
            .mask(LinearGradient(stops: [.init(color: .black, location: 0.55), .init(color: .clear, location: 1)],
                                 startPoint: .top, endPoint: .bottom))
            .overlay(LinearGradient(colors: [.clear, .black.opacity(0.5)], startPoint: .center, endPoint: .bottom))
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 10) {
                    ArtistName(name: page.name, art: art, logoSize: CGSize(width: 380, height: 150)) {
                        Text(page.name).font(.inter(52, .bold)).tracking(-1).lineLimit(2)
                    }
                    .shadow(color: .black.opacity(0.4), radius: 10)
                    if let subscribers = page.subscribers {
                        Text("\(subscribers) subscribers").type(.bodyMedium).foregroundStyle(.white.opacity(0.75))
                    }
                    HStack(spacing: 10) {
                        PlayPill(action: onPlay)
                        GlassDiscButton(systemImage: "shuffle", active: false, action: onShuffle).named("Shuffle")
                        if canSubscribe {
                            GlassDiscButton(systemImage: subscribed ? "star.fill" : "star", active: subscribed, action: onSubscribe)
                                .named(subscribed ? "Unsubscribe" : "Subscribe")
                        }
                    }
                }
                .foregroundStyle(.white)
                .padding(24)
            }
    }
}

struct PlayPill: View {
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Play", systemImage: "play.fill").font(.inter(15, .semibold)).foregroundStyle(.black)
                .padding(.horizontal, 26).frame(height: 42)
                .background(Capsule().fill(.white))
        }
        .buttonStyle(.plain)
    }
}
