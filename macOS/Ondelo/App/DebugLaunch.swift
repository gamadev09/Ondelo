#if DEBUG
import AppKit
import Network

/// Launch arguments for driving a debug build without touching the UI:
/// `-SonoraDebugPlay <query>`, `-SonoraDebugURL <link>`, `-SonoraDebugFull YES`,
/// `-SonoraDebugCast <host:port>`, `-SonoraDebugDlna <description URL>`,
/// `-SonoraDebugFolder <path>`, `-SonoraDebugWindow mini|settings|login`
/// (`-SonoraDebugParty YES` opens Listen Together there),
/// `-SonoraDebugOutput YES` (pictures the full player's output list),
/// `-SonoraDebugClick <x,y>` (clicks there, then pictures the menu or popover that opened;
/// with `-SonoraDebugWhole YES`, the window), 
/// `-SonoraDebugAlbum YES` (opens the playing song's album), `-SonoraDebugArtist YES`, `-SonoraDebugScroll <points>` (scrolls the page),
/// `-SonoraDebugFront YES` (comes to the front first), `-SonoraDebugDown YES` (then presses
/// the down arrow), `-SonoraDebugDrawer lyrics|queue`, `-SonoraDebugSeek <seconds>`, `-SonoraDebugMute YES`,
/// and `-SonoraDebugShot <name>`, which saves a picture of the window to the
/// app's temporary folder after `-SonoraDebugWait` seconds (default 8) and quits.
@MainActor
enum DebugLaunch {
    static func run(navigation: NavigationModel, player: PlayerController, open: (String) -> Void) async {
        let defaults = UserDefaults.standard
        if let path = defaults.string(forKey: "SonoraDebugFolder") {
            WatchedFolders.shared.add(URL(fileURLWithPath: path, isDirectory: true))
        }
        if defaults.bool(forKey: "SonoraDebugMute") { player.muteForTesting() }
        if let address = defaults.string(forKey: "SonoraDebugCast")?.split(separator: ":"), address.count == 2 {
            let endpoint = NWEndpoint.hostPort(host: .init(String(address[0])), port: .init(String(address[1]))!)
            SpeakerBrowser.shared.connect(to: NetworkSpeaker(id: "debug", name: "Test Cast", kind: .cast(endpoint)))
        }
        if let url = defaults.string(forKey: "SonoraDebugDlna").flatMap(URL.init),
           let (data, _) = try? await URLSession.shared.data(from: url),
           let speaker = Ssdp.speaker(String(decoding: data, as: UTF8.self), at: url) {
            SpeakerBrowser.shared.connect(to: speaker)
        }
        while SpeakerBrowser.shared.connecting != nil { try? await Task.sleep(for: .milliseconds(100)) }
        if let error = SpeakerBrowser.shared.error { playbackLog.error("debug speaker: \(error, privacy: .public)") }
        if let link = defaults.string(forKey: "SonoraDebugURL"), let url = URL(string: link) {
            try? await Task.sleep(for: .milliseconds(400))
            DeepLinks.handle(url, navigation: navigation, player: player)
        }
        if let query = defaults.string(forKey: "SonoraDebugPlay"),
           let page = try? await MusicRepository.search(query, filter: .songs), case .song(let song)? = page.results.first {
            player.startRadio(song)
            while player.currentTime < 0.5 && player.errorMessage == nil { try? await Task.sleep(for: .milliseconds(200)) }
            playbackLog.error("debug play: \(song.title, privacy: .public) playing=\(player.isPlaying) error=\(player.errorMessage ?? "none", privacy: .public)")
        }
        if defaults.bool(forKey: "SonoraDebugArtist"), let song = player.currentSong, let id = song.artistId {
            navigation.open(.browse(BrowseItem(browseId: id, title: song.artist, subtitle: "", type: .artist)))
        }
        if defaults.bool(forKey: "SonoraDebugAlbum"), let song = player.currentSong, let id = song.albumId {
            navigation.open(.browse(BrowseItem(browseId: id, title: song.albumName ?? "", subtitle: "", type: .album)))
        }
        navigation.showNowPlaying = defaults.bool(forKey: "SonoraDebugFull")
        switch defaults.string(forKey: "SonoraDebugDrawer") {
        case "lyrics"?: navigation.drawer = .lyrics
        case "queue"?: navigation.drawer = .queue
        default: break
        }
        if let window = defaults.string(forKey: "SonoraDebugWindow") { open(window) }
        let seek = defaults.double(forKey: "SonoraDebugSeek")
        if seek > 0 { player.seek(to: seek) }
        if let name = defaults.string(forKey: "SonoraDebugShot") {
            let wait = defaults.double(forKey: "SonoraDebugWait")
            try? await Task.sleep(for: .seconds(wait > 0 ? wait : 8))
            if let at = defaults.string(forKey: "SonoraDebugClick")?.split(separator: ",").compactMap({ Double($0) }), at.count == 2 {
                if defaults.bool(forKey: "SonoraDebugFront") {
                    NSApp.activate(ignoringOtherApps: true)
                    try? await Task.sleep(for: .milliseconds(500))
                }
                click(x: at[0], y: at[1])
                try? await Task.sleep(for: .seconds(1.5))
            }
            if defaults.bool(forKey: "SonoraDebugDown") {
                for down in [true, false] { CGEvent(keyboardEventSource: nil, virtualKey: 125, keyDown: down)?.postToPid(getpid()) }
                try? await Task.sleep(for: .milliseconds(700))
            }
            let down = defaults.double(forKey: "SonoraDebugScroll")
            if down > 0, let root = NSApp.windows.first(where: { $0.identifier?.rawValue.contains("main") == true })?.contentView {
                func all(_ view: NSView) -> [NSScrollView] { ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(all) }
                if let page = all(root).max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) {
                    page.contentView.scroll(to: NSPoint(x: page.contentView.bounds.origin.x, y: page.contentView.bounds.origin.y + down))
                    page.reflectScrolledClipView(page.contentView)
                    try? await Task.sleep(for: .milliseconds(700))
                }
            }
            shoot(name)
            playbackLog.error("debug state: page=\(String(describing: navigation.place.item), privacy: .public) full=\(navigation.showNowPlaying) at=\(player.currentTime) playing=\(player.isPlaying) lyrics=\(player.lyrics?.source ?? "none", privacy: .public) queue=\(player.queue.count) error=\(player.errorMessage ?? "none", privacy: .public)")
            // From the run loop, as the menu does: quitting may wait for main-queue work.
            NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0)
        }
    }

    /// Clicks the main window, measured from its top left. Only this app sees the click.
    private static func click(x: Double, y: Double) {
        guard let window = NSApp.windows.first(where: { $0.identifier?.rawValue.contains("main") == true }) else { return }
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: window.frame.height - y), modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                 context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return }
            NSApp.postEvent(event, atStart: false)
        }
    }

    /// An app may picture its own windows without Screen Recording access. The call is
    /// gone from recent SDKs but not from the system, so it's looked up by name.
    static func shoot(_ name: String) {
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let wanted = UserDefaults.standard.string(forKey: "SonoraDebugWindow")
        func find(_ part: String) -> NSWindow? {
            NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.localizedCaseInsensitiveContains(part) == true }
        }
        let defaults = UserDefaults.standard
        // What a click opened: a menu or a popover.
        let opened = defaults.bool(forKey: "SonoraDebugOutput") || (defaults.string(forKey: "SonoraDebugClick") != nil && !defaults.bool(forKey: "SonoraDebugWhole"))
        playbackLog.error("debug windows \(NSApp.windows.filter(\.isVisible).map(\.className).joined(separator: " "), privacy: .public)")
        guard let window = opened ? NSApp.windows.first(where: { $0.isVisible && ($0.className.contains("Popover") || $0.className.contains("NSPopupMenu") || $0.className.contains("AlertPanel")) }) : wanted == "login" ? find("main")?.attachedSheet : find(wanted ?? "main"),
              let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"),
              let image = unsafeBitCast(symbol, to: Capture.self)(.null, 1 << 3, UInt32(window.windowNumber), 1 << 0)?.takeRetainedValue(),
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            return playbackLog.error("debug shot failed")
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(name).png")
        try? png.write(to: file)
        playbackLog.error("debug shot \(file.path, privacy: .public)")
    }
}
#endif
