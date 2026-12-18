#if canImport(CarPlay) && os(iOS)
import CarPlay
import Foundation
import UIKit

/// Native Apple CarPlay scene delegate for Ondelo 1.0.
/// Exposes a 4-tab CPTabBarTemplate (Home, Library, Downloads, Now Playing)
/// backed directly by PlayerController.shared and LibraryStore.shared.
@MainActor
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private var interfaceController: CPInterfaceController?

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didConnect interfaceController: CPInterfaceController
    ) {
        self.interfaceController = interfaceController
        configureNowPlayingTemplate()

        let homeTab = makeHomeTemplate()
        homeTab.tabTitle = "Home"
        homeTab.tabImage = UIImage(systemName: "house.fill")

        let libraryTab = makeLibraryTemplate()
        libraryTab.tabTitle = "Library"
        libraryTab.tabImage = UIImage(systemName: "music.note.list")

        let downloadsTab = makeDownloadsTemplate()
        downloadsTab.tabTitle = "Downloads"
        downloadsTab.tabImage = UIImage(systemName: "arrow.down.circle.fill")

        let tabBar = CPTabBarTemplate(templates: [homeTab, libraryTab, downloadsTab])
        interfaceController.setRootTemplate(tabBar, animated: false, completion: nil)
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didDisconnectInterfaceController interfaceController: CPInterfaceController
    ) {
        self.interfaceController = nil
    }

    // MARK: - Tabs

    private func makeHomeTemplate() -> CPListTemplate {
        let recentSongs = LibraryStore.shared.history.prefix(20).map(\.song)
        let items = recentSongs.enumerated().map { idx, song in
            makeSongItem(song, queue: Array(recentSongs), index: idx, source: "Recent")
        }
        let section = CPListSection(items: items, header: "Recently Played", sectionIndexTitle: nil)
        let template = CPListTemplate(title: "Home", sections: [section])
        template.emptyViewTitleVariants = ["Ondelo"]
        template.emptyViewSubtitleVariants = ["Play music on your iPhone to populate Quick Picks."]
        return template
    }

    private func makeLibraryTemplate() -> CPListTemplate {
        let liked = LibraryStore.shared.liked
        let likedItem = CPListItem(text: "Liked Songs", detailText: "\(liked.count) songs")
        likedItem.handler = { [weak self] _, completion in
            guard let self else { completion(); return }
            let list = self.makeSongListTemplate(title: "Liked Songs", songs: liked)
            self.interfaceController?.pushTemplate(list, animated: true) { _, _ in completion() }
        }

        let playlistItems = LibraryStore.shared.playlists.map { playlist -> CPListItem in
            let item = CPListItem(text: playlist.name, detailText: "\(playlist.songs.count) songs")
            item.handler = { [weak self] _, completion in
                guard let self else { completion(); return }
                let list = self.makeSongListTemplate(title: playlist.name, songs: playlist.songs)
                self.interfaceController?.pushTemplate(list, animated: true) { _, _ in completion() }
            }
            return item
        }

        let sections = [
            CPListSection(items: [likedItem], header: "Favorites", sectionIndexTitle: nil),
            CPListSection(items: playlistItems, header: "Playlists", sectionIndexTitle: nil),
        ]
        return CPListTemplate(title: "Library", sections: sections)
    }

    private func makeDownloadsTemplate() -> CPListTemplate {
        let offline = LibraryStore.shared.liked.filter { !$0.isYouTube }
        let items = offline.enumerated().map { idx, song in
            makeSongItem(song, queue: offline, index: idx, source: "Downloads")
        }
        let section = CPListSection(items: items, header: "Offline Ready", sectionIndexTitle: nil)
        let template = CPListTemplate(title: "Downloads", sections: [section])
        template.emptyViewTitleVariants = ["No Offline Tracks"]
        template.emptyViewSubtitleVariants = ["Download songs in Ondelo for tunnel-proof playback."]
        return template
    }

    private func makeSongListTemplate(title: String, songs: [Song]) -> CPListTemplate {
        let items = songs.enumerated().map { idx, song in
            makeSongItem(song, queue: songs, index: idx, source: title)
        }
        return CPListTemplate(title: title, sections: [CPListSection(items: items)])
    }

    private func makeSongItem(_ song: Song, queue: [Song], index: Int, source: String) -> CPListItem {
        let item = CPListItem(text: song.title, detailText: song.artist)
        item.isPlaying = PlayerController.shared.currentSong?.videoId == song.videoId
        item.handler = { [weak self] _, completion in
            PlayerController.shared.play(queue, startAt: index, source: source)
            self?.interfaceController?.pushTemplate(CPNowPlayingTemplate.shared, animated: true) { _, _ in
                completion()
            }
        }
        return item
    }

    // MARK: - Now Playing

    private func configureNowPlayingTemplate() {
        let nowPlaying = CPNowPlayingTemplate.shared
        nowPlaying.isUpNextButtonEnabled = true
        nowPlaying.isAlbumArtistButtonEnabled = false

        let likeButton = CPNowPlayingImageButton(image: UIImage(systemName: "heart") ?? UIImage()) { _ in
            if let song = PlayerController.shared.currentSong {
                LibraryStore.shared.toggleLike(song)
            }
        }
        let shuffleButton = CPNowPlayingShuffleButton { _ in
            PlayerController.shared.shuffleEnabled.toggle()
        }
        let repeatButton = CPNowPlayingRepeatButton { _ in
            PlayerController.shared.repeatMode = PlayerController.shared.repeatMode.next
        }
        nowPlaying.updateNowPlayingButtons([likeButton, shuffleButton, repeatButton])
    }
}
#endif
