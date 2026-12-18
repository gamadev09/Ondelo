import Foundation

/// Opens `sonora://` links and YouTube Music URLs inside the app — the iOS
/// side of Android's `PlayerDeepLink` / `MusicLink`.
///
/// - `sonora://play/<videoId>` · `music.youtube.com/watch?v=<id>`
/// - `sonora://playlist/<id>` · `music.youtube.com/playlist?list=<id>`
/// - `sonora://browse/<browseId>` · `music.youtube.com/browse/<id>` · `/channel/<id>`
/// - `sonora://search?q=<text>`
/// - `sonora://tab/<home|explore|library|search>`, `sonora://settings`, `sonora://nowplaying`
/// - `sonora://party/<code>` (Listen Together invite), `sonora://replay`,
///   `sonora://equalizer`, `sonora://sources`, `sonora://integrations`
@MainActor
enum DeepLinks {
    static func handle(_ url: URL, navigation: NavigationModel, player: PlayerController) {
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        func query(_ name: String) -> String? { components?.queryItems?.first { $0.name == name }?.value }
        let parts = url.pathComponents.filter { $0 != "/" }

        // sonora://<host>/<rest>, or https://music.youtube.com/<host>/<rest>
        let isWeb = url.scheme == "https" || url.scheme == "http"
        let head = isWeb ? parts.first ?? "" : url.host ?? ""
        let rest = isWeb ? Array(parts.dropFirst()) : parts

        switch head {
        case "watch", "play":
            guard let videoId = query("v") ?? rest.first else { return }
            if let list = query("list"), isWeb {
                player.playWatchTarget(WatchTarget(videoId: videoId, playlistId: list, params: nil), source: "Shared link")
            } else {
                play(videoId: videoId, player: player)
            }
            navigation.showNowPlaying = true
        case "playlist":
            guard let id = query("list") ?? rest.first else { return }
            navigation.open(.browse(BrowseItem(browseId: id.hasPrefix("VL") ? id : "VL" + id, title: "Playlist",
                                               subtitle: "", type: .playlist)))
        case "browse", "channel":
            guard let id = rest.first else { return }
            let type = BrowseType.of(browseId: id)
            navigation.open(.browse(BrowseItem(browseId: id, title: query("title") ?? "", subtitle: "",
                                               type: type == .other ? .playlist : type)))
        case "search":
            navigation.showNowPlaying = false
            navigation.tab = .search
            navigation.searchRequest = query("q")
        case "tab":
            navigation.showNowPlaying = false
            switch rest.first {
            case "explore": navigation.tab = .explore
            case "library": navigation.tab = .library
            case "search": navigation.tab = .search
            default: navigation.tab = .home
            }
        case "settings":
            navigation.open(.settings)
        case "party", "invite":
            if let code = rest.first {
                navigation.open(.listenTogether)
                Task { await ListenTogether.shared.join(code) }
            } else {
                navigation.open(.listenTogether)
            }
        case "replay":
            navigation.open(.replay)
        case "equalizer":
            navigation.open(.equalizer)
        case "sources":
            navigation.open(.sources)
        case "integrations":
            navigation.open(.integrations)
        case "nowplaying":
            if player.currentSong != nil { navigation.showNowPlaying = true }
        default:
            break
        }
    }

    /// Starts [videoId] and its radio; the watch queue supplies the title and art.
    private static func play(videoId: String, player: PlayerController) {
        Task {
            guard let queue = try? await InnerTube.shared.next(videoId: videoId) else { return }
            let songs = InnerTubeParser.parseWatchQueue(queue)
            guard let first = songs.first(where: { $0.videoId == videoId }) ?? songs.first else { return }
            player.play([first] + songs.filter { $0.videoId != first.videoId }, source: "\(first.title) Radio")
        }
    }
}
