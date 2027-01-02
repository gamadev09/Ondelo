import SwiftUI

/// Your listening, summed up from this iPhone's history — laid out as
/// Android's `ReplayScreen.kt` (4 periods, top-5 ranked charts with
/// `AccentRed` rank badges, and listening shape stats).
struct ReplayView: View {
    @Environment(PlayerController.self) private var player
    private var library: LibraryStore { LibraryStore.shared }
    @State private var period: Period = .year

    enum Period: String, CaseIterable, Identifiable {
        case week = "This Week", month = "This Month", year = "This Year", all = "All Time"
        var id: String { rawValue }
        var start: Date {
            let calendar = Calendar.current
            switch self {
            case .week: return calendar.dateInterval(of: .weekOfYear, for: Date())?.start ?? Date()
            case .month: return calendar.dateInterval(of: .month, for: Date())?.start ?? Date()
            case .year: return calendar.dateInterval(of: .year, for: Date())?.start ?? Date()
            case .all: return .distantPast
            }
        }
    }

    private var entries: [HistoryEntry] { library.history.filter { $0.playedAt >= period.start } }

    var body: some View {
        let entries = self.entries
        let minutes = Int(entries.reduce(0.0) { $0 + ($1.song.durationSeconds ?? 180) } / 60)
        let topSongs = Dictionary(grouping: entries, by: \.song.videoId)
            .map { (song: $0.value[0].song, plays: $0.value.count) }
            .sorted { $0.plays > $1.plays }.prefix(5)
        let topArtists = Dictionary(grouping: entries, by: { LyricsQuery.primaryArtist($0.song.artist) })
            .map { (name: $0.key, plays: $0.value.count, art: $0.value[0].song) }
            .sorted { $0.plays > $1.plays }.prefix(5)
        let topAlbums = Dictionary(grouping: entries.filter { ($0.song.albumName?.isEmpty == false) },
                                   by: { $0.song.albumName ?? "" })
            .map { (name: $0.key, artist: $0.value[0].song.artist, plays: $0.value.count, art: $0.value[0].song) }
            .sorted { $0.plays > $1.plays }.prefix(5)

        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Replay")
                    .type(.displayLarge)
                    .padding(.horizontal, pageGutter)
                    .padding(.top, 8)

                PillSegmentedControl(
                    options: Period.allCases.map { ($0, $0.rawValue) },
                    selection: $period
                )
                .padding(.horizontal, pageGutter)

                if entries.isEmpty {
                    ContentUnavailableView("Nothing played yet", systemImage: "chart.bar",
                                           description: Text("Replay fills in as you listen."))
                        .frame(maxWidth: .infinity)
                        .padding(.top, 40)
                } else {
                    // Listening shape (3 stat tiles)
                    HStack(spacing: 12) {
                        statTile("\(Set(entries.map(\.song.videoId)).count)", "Songs")
                        statTile("\(Set(entries.map { LyricsQuery.primaryArtist($0.song.artist) }).count)", "Artists")
                        statTile("\(minutes)", "Minutes")
                    }
                    .padding(.horizontal, pageGutter)

                    // Top Songs
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Top Songs").type(.titleMedium)
                            Spacer()
                            Button {
                                player.play(topSongs.map(\.song), source: "Replay")
                            } label: {
                                Label("Play", systemImage: "play.fill")
                                    .font(.inter(13, .semibold))
                                    .foregroundStyle(Color.onSonoraAccent)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 6)
                                    .background(Color.sonoraAccent, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, pageGutter)

                        VStack(spacing: 0) {
                            ForEach(Array(topSongs.enumerated()), id: \.offset) { index, entry in
                                if index > 0 { replayDivider }
                                Button {
                                    player.play(topSongs.map(\.song), startAt: index, source: "Replay")
                                } label: {
                                    HStack(spacing: 12) {
                                        rankBadge(index + 1)
                                        ArtworkView(url: entry.song.artwork(120), localFile: entry.song.offlineArtwork, cornerRadius: 8)
                                            .frame(width: 48, height: 48)
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(entry.song.title).type(.titleMedium).foregroundStyle(.primary).lineLimit(1)
                                            Text(entry.song.artist).type(.bodySmall).foregroundStyle(Color.sonoraSecondary).lineLimit(1)
                                        }
                                        Spacer()
                                        Text("\(entry.plays)").type(.labelMedium).foregroundStyle(Color.sonoraSecondary)
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 10)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .background(Color.sonoraSurfaceVariant, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .padding(.horizontal, pageGutter)
                    }

                    // Top Artists
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Top Artists").type(.titleMedium).padding(.horizontal, pageGutter)
                        VStack(spacing: 0) {
                            ForEach(Array(topArtists.enumerated()), id: \.offset) { index, artist in
                                if index > 0 { replayDivider }
                                HStack(spacing: 12) {
                                    rankBadge(index + 1)
                                    ArtworkView(url: artist.art.artwork(120), circle: true)
                                        .frame(width: 48, height: 48)
                                    Text(artist.name).type(.titleMedium).foregroundStyle(.primary).lineLimit(1)
                                    Spacer()
                                    Text("\(artist.plays) plays").type(.labelMedium).foregroundStyle(Color.sonoraSecondary)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                            }
                        }
                        .background(Color.sonoraSurfaceVariant, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .padding(.horizontal, pageGutter)
                    }

                    // Top Albums
                    if !topAlbums.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Top Albums").type(.titleMedium).padding(.horizontal, pageGutter)
                            VStack(spacing: 0) {
                                ForEach(Array(topAlbums.enumerated()), id: \.offset) { index, album in
                                    if index > 0 { replayDivider }
                                    HStack(spacing: 12) {
                                        rankBadge(index + 1)
                                        ArtworkView(url: album.art.artwork(120), cornerRadius: 8)
                                            .frame(width: 48, height: 48)
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(album.name).type(.titleMedium).foregroundStyle(.primary).lineLimit(1)
                                            Text(album.artist).type(.bodySmall).foregroundStyle(Color.sonoraSecondary).lineLimit(1)
                                        }
                                        Spacer()
                                        Text("\(album.plays) plays").type(.labelMedium).foregroundStyle(Color.sonoraSecondary)
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 10)
                                }
                            }
                            .background(Color.sonoraSurfaceVariant, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .padding(.horizontal, pageGutter)
                        }
                    }
                }
            }
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
        .background(Color.sonoraBackground)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var replayDivider: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.08))
            .frame(height: 0.5)
            .padding(.leading, 52)
    }

    private func rankBadge(_ rank: Int) -> some View {
        Text("\(rank)")
            .font(.inter(12, .bold).monospacedDigit())
            .foregroundStyle(.white)
            .frame(width: 24, height: 24)
            .background(Color.replayAccentRed, in: Circle())
    }

    private func statTile(_ value: String, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.inter(24, .bold).monospacedDigit()).foregroundStyle(.primary)
            Text(label).type(.bodySmall).foregroundStyle(Color.sonoraSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
        .background(Color.sonoraSurfaceVariant, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}
