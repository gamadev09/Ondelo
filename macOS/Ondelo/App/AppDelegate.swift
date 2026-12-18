import AppKit

/// The Dock menu, and staying open with the window closed so music carries on.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        _ = WatchedFolders.shared
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard SpeakerBrowser.shared.isConnected else { return .terminateNow }
        Task {
            await SpeakerBrowser.shared.stopForQuit()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let player = PlayerController.shared
        guard let song = player.currentSong else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        let title = NSMenuItem(title: "\(song.title) — \(song.artist)", action: nil, keyEquivalent: "")
        title.isEnabled = false
        menu.addItem(title)
        menu.addItem(.separator())
        func add(_ name: String, _ action: Selector, enabled: Bool = true) {
            let item = NSMenuItem(title: name, action: action, keyEquivalent: "")
            item.target = self
            item.isEnabled = enabled
            menu.addItem(item)
        }
        add(player.isPlaying ? String(localized: "Pause") : String(localized: "Play"), #selector(playPause))
        add(String(localized: "Next Song"), #selector(next), enabled: player.hasNext)
        add(String(localized: "Previous Song"), #selector(previous))
        return menu
    }

    @objc private func playPause() { PlayerController.shared.togglePlayPause() }
    @objc private func next() { PlayerController.shared.next() }
    @objc private func previous() { PlayerController.shared.previous() }
}
