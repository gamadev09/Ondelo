import AppIntents
import Foundation

// Playback buttons for widgets, Siri and Shortcuts. Audio playback intents
// run in the app's process, so the widget's copies never do the work.

struct TogglePlaybackIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Play or Pause"
    static var description = IntentDescription("Plays or pauses Sonora.")

    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        await MainActor.run { PlayerController.shared.togglePlayPause() }
        #endif
        return .result()
    }
}

struct NextTrackIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Next Song"

    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        await MainActor.run { PlayerController.shared.next() }
        #endif
        return .result()
    }
}

struct PreviousTrackIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Previous Song"

    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        await MainActor.run { PlayerController.shared.previous() }
        #endif
        return .result()
    }
}

struct PlaySongIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Play Song"
    static var description = IntentDescription("Searches and plays a song or artist on Sonora.")

    @Parameter(title: "Song or Artist", requestValueDialog: "What would you like to listen to?")
    var query: String

    static var parameterSummary: some ParameterSummary {
        Summary("Play \(\.$query) on Sonora")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        #if !WIDGET_EXTENSION
        let results = (try? await MusicRepository.search(query, filter: .songs))?.results ?? []
        let songs = results.compactMap { result -> Song? in
            if case .song(let song) = result { return song }
            return nil
        }
        guard let first = songs.first else {
            return .result(dialog: "I couldn't find \(query) on Sonora.")
        }
        await MainActor.run {
            PlayerController.shared.play(songs, startAt: 0, source: "Siri")
        }
        await PlayerController.shared.waitUntilPlaying()
        return .result(dialog: "Playing \(first.title) by \(first.artist).")
        #else
        return .result(dialog: "Opening Sonora.")
        #endif
    }
}

struct PlayLikedSongsIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Play Liked Songs"
    static var description = IntentDescription("Shuffles your liked songs on Sonora.")

    func perform() async throws -> some IntentResult & ProvidesDialog {
        #if !WIDGET_EXTENSION
        let liked = await MainActor.run { LibraryStore.shared.liked }
        guard !liked.isEmpty else {
            return .result(dialog: "You don't have any liked songs yet.")
        }
        await MainActor.run {
            PlayerController.shared.play(liked, source: "Liked Songs", shuffle: true)
        }
        await PlayerController.shared.waitUntilPlaying()
        return .result(dialog: "Shuffling your liked songs on Sonora.")
        #else
        return .result(dialog: "Opening Sonora.")
        #endif
    }
}

/// Something Siri can be asked for by name: one of your playlists, or an artist you listen to.
struct PlayableEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Playlist or Artist"
    static var defaultQuery = PlayableQuery()

    /// `playlist:<uuid>` or `artist:<name>`.
    var id: String
    var name: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: id.hasPrefix("playlist:") ? "Playlist" : "Artist")
    }
}

struct PlayableQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [PlayableEntity] {
        let known = await suggestions()
        return identifiers.compactMap { id in
            known.first { $0.id == id } ?? (id.hasPrefix("artist:") ? PlayableEntity(id: id, name: String(id.dropFirst(7))) : nil)
        }
    }

    func entities(matching string: String) async throws -> [PlayableEntity] {
        let found = await suggestions().filter { $0.name.localizedCaseInsensitiveContains(string) }
        return found.isEmpty ? [PlayableEntity(id: "artist:\(string)", name: string)] : found
    }

    func suggestedEntities() async throws -> [PlayableEntity] { await suggestions() }

    private func suggestions() async -> [PlayableEntity] {
        #if !WIDGET_EXTENSION
        await MainActor.run {
            let library = LibraryStore.shared
            let playlists = library.playlists.map { PlayableEntity(id: "playlist:\($0.id.uuidString)", name: $0.name) }
            var plays: [String: Int] = [:]
            for artist in library.history.map(\.song.artist) + library.liked.map(\.artist) where !artist.isEmpty { plays[artist, default: 0] += 1 }
            let artists = plays.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(60)
            return playlists + artists.map { PlayableEntity(id: "artist:\($0.key)", name: $0.key) }
        }
        #else
        []
        #endif
    }
}

struct PlayByNameIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Play Playlist or Artist"
    static var description = IntentDescription("Plays one of your playlists, or an artist you listen to.")

    @Parameter(title: "Playlist or Artist", requestValueDialog: "Which playlist or artist?")
    var target: PlayableEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Play \(\.$target) on Sonora")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        #if !WIDGET_EXTENSION
        var songs: [Song] = []
        if target.id.hasPrefix("playlist:"), let id = UUID(uuidString: String(target.id.dropFirst(9))) {
            songs = await MainActor.run { LibraryStore.shared.playlist(id)?.songs ?? [] }
            if songs.isEmpty { return .result(dialog: "\(target.name) is empty.") }
        } else {
            songs = ((try? await MusicRepository.search(target.name, filter: .songs))?.results ?? []).compactMap {
                if case .song(let song) = $0 { song } else { nil }
            }
            if songs.isEmpty { return .result(dialog: "I couldn't find \(target.name) on Sonora.") }
        }
        let found = songs
        await MainActor.run { PlayerController.shared.play(found, source: target.name) }
        await PlayerController.shared.waitUntilPlaying()
        return .result(dialog: "Playing \(target.name).")
        #else
        return .result(dialog: "Opening Sonora.")
        #endif
    }
}

struct LikeSongIntent: AppIntent {
    static var title: LocalizedStringResource = "Like This Song"
    static var description = IntentDescription("Adds what's playing to your liked songs.")

    func perform() async throws -> some IntentResult & ProvidesDialog {
        #if !WIDGET_EXTENSION
        let title = await MainActor.run { () -> String? in
            guard let song = PlayerController.shared.currentSong else { return nil }
            if !LibraryStore.shared.isLiked(song) { LibraryStore.shared.toggleLike(song) }
            return song.title
        }
        guard let title else { return .result(dialog: "Nothing is playing on Sonora.") }
        return .result(dialog: "Added \(title) to your liked songs.")
        #else
        return .result(dialog: "Opening Sonora.")
        #endif
    }
}

struct WhatsPlayingIntent: AppIntent {
    static var title: LocalizedStringResource = "What's Playing"
    static var description = IntentDescription("Tells you the song and artist.")

    func perform() async throws -> some IntentResult & ProvidesDialog {
        #if !WIDGET_EXTENSION
        guard let song = await MainActor.run(body: { PlayerController.shared.currentSong }) else {
            return .result(dialog: "Nothing is playing on Sonora.")
        }
        return .result(dialog: "This is \(song.title) by \(song.artist).")
        #else
        return .result(dialog: "Opening Sonora.")
        #endif
    }
}

#if !WIDGET_EXTENSION
struct SonoraShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: PlaySongIntent(),
            phrases: [
                "\(.applicationName) play a song",
                "Search \(.applicationName)",
                "Find a song on \(.applicationName)",
                "Listen on \(.applicationName)"
            ],
            shortTitle: "Play Song",
            systemImageName: "play.circle.fill"
        )
        AppShortcut(
            intent: PlayByNameIntent(),
            phrases: [
                "Play \(\.$target) on \(.applicationName)",
                "Play \(\.$target) in \(.applicationName)",
                "Play my \(\.$target) playlist on \(.applicationName)",
                "Play a playlist on \(.applicationName)"
            ],
            shortTitle: "Play Playlist or Artist",
            systemImageName: "music.note.list"
        )
        AppShortcut(
            intent: PlayLikedSongsIntent(),
            phrases: [
                "\(.applicationName) liked songs",
                "Play my liked songs on \(.applicationName)",
                "Shuffle my liked songs on \(.applicationName)"
            ],
            shortTitle: "Play Liked Songs",
            systemImageName: "heart.fill"
        )
        AppShortcut(
            intent: NextTrackIntent(),
            phrases: [
                "Next song on \(.applicationName)",
                "Skip song on \(.applicationName)"
            ],
            shortTitle: "Next Song",
            systemImageName: "forward.fill"
        )
        AppShortcut(
            intent: TogglePlaybackIntent(),
            phrases: [
                "Pause \(.applicationName)",
                "Resume \(.applicationName)"
            ],
            shortTitle: "Play or Pause",
            systemImageName: "playpause.fill"
        )
        AppShortcut(
            intent: PreviousTrackIntent(),
            phrases: ["Previous song on \(.applicationName)", "Go back a song on \(.applicationName)"],
            shortTitle: "Previous Song",
            systemImageName: "backward.fill"
        )
        AppShortcut(
            intent: LikeSongIntent(),
            phrases: ["Like this song on \(.applicationName)", "Add this to my liked songs on \(.applicationName)"],
            shortTitle: "Like This Song",
            systemImageName: "heart"
        )
        AppShortcut(
            intent: WhatsPlayingIntent(),
            phrases: ["What's playing on \(.applicationName)", "What song is this on \(.applicationName)"],
            shortTitle: "What's Playing",
            systemImageName: "waveform"
        )
    }
}
#endif
