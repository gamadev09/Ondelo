// In-app Siri media intents exist on iOS only; the Mac app has the App Intents in `Shared/`.
#if os(iOS)
import Intents
import UIKit

/// Ports BitChord-iOS's `PlayMediaIntentHandler`: handles "Hey Siri, play <song/artist> on Sonora"
/// and "Hey Siri, play music on Sonora" directly in-app with no separate Intents extension.
final class SiriMediaHandler: NSObject, INPlayMediaIntentHandling {
    func handle(intent: INPlayMediaIntent) async -> INPlayMediaIntentResponse {
        let query = Self.query(of: intent)

        // "Hey Siri, play music on Sonora" -> resume current track or shuffle liked songs.
        guard let query else {
            let resumed = await MainActor.run { () -> Bool in
                if PlayerController.shared.currentSong != nil {
                    if !PlayerController.shared.isPlaying {
                        PlayerController.shared.togglePlayPause()
                    }
                    return true
                }
                let liked = LibraryStore.shared.liked
                if !liked.isEmpty {
                    PlayerController.shared.play(liked, source: "Siri", shuffle: true)
                    return true
                }
                return false
            }
            return INPlayMediaIntentResponse(code: resumed ? .success : .failureNoUnplayedContent, userActivity: nil)
        }

        let results = (try? await MusicRepository.search(query, filter: .songs))?.results ?? []
        let songs = results.compactMap { result -> Song? in
            if case .song(let song) = result { return song }
            return nil
        }
        guard !songs.isEmpty else {
            return INPlayMediaIntentResponse(code: .failureNoUnplayedContent, userActivity: nil)
        }

        let shuffle = intent.playShuffled ?? false
        await MainActor.run {
            PlayerController.shared.play(songs, startAt: 0, source: "Siri", shuffle: shuffle)
        }
        return INPlayMediaIntentResponse(code: .success, userActivity: nil)
    }

    private static func query(of intent: INPlayMediaIntent) -> String? {
        let search = intent.mediaSearch
        let candidates = [search?.mediaName, search?.artistName, search?.albumName]
        let named = candidates.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard var query = named.first else { return nil }
        if search?.mediaName != nil, let artist = search?.artistName, !artist.isEmpty, !query.localizedCaseInsensitiveContains(artist) {
            query += " \(artist)"
        }
        return query
    }
}

final class SonoraAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // Siri learns the names of playlists and artists when it's told they may have changed.
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            SonoraShortcuts.updateAppShortcutParameters()
        }
        return true
    }

    func application(_ application: UIApplication, handlerFor intent: INIntent) -> Any? {
        intent is INPlayMediaIntent ? SiriMediaHandler() : nil
    }
}
#endif
