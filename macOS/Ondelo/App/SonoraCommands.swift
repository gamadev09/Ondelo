import AppKit
import SwiftUI

/// The menu bar: playback, going places, and the player's panels.
struct SonoraCommands: Commands {
    var navigation: NavigationModel
    @Environment(\.openWindow) private var openWindow
    private var player: PlayerController { .shared }
    private var library: LibraryStore { .shared }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {}
        SidebarCommands()
        CommandGroup(after: .sidebar) {
            Button("Now Playing") { navigation.showNowPlaying.toggle() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(player.currentSong == nil)
            Button("Mini Player") { openWindow(id: "mini") }
                .keyboardShortcut("m", modifiers: [.command, .shift])
            Button("Lyrics") { navigation.toggle(.lyrics) }.keyboardShortcut("l")
            Button("Queue") { navigation.toggle(.queue) }.keyboardShortcut("u")
            Divider()
            Button("Reload Page") { navigation.reload() }.keyboardShortcut("r")
            Divider()
        }
        CommandMenu("Go") {
            Button("Back") { navigation.back() }.keyboardShortcut("[")
                .disabled(!navigation.canGoBack && !navigation.showNowPlaying)
            Button("Forward") { navigation.forward() }.keyboardShortcut("]").disabled(!navigation.canGoForward)
            Divider()
            Button("Home") { navigation.tab = .home }.keyboardShortcut("1")
            Button("Explore") { navigation.tab = .explore }.keyboardShortcut("2")
            Button("Library") { navigation.tab = .library }.keyboardShortcut("3")
            Button("Search") { navigation.search() }.keyboardShortcut("f")
            Button("Quick Search") { navigation.search() }.keyboardShortcut("k")
        }
        CommandMenu("Playback") {
            // Space does this too, outside text fields (`SpaceBarMonitor`).
            Button(player.isPlaying ? "Pause" : "Play") { player.togglePlayPause() }
                .keyboardShortcut("p").disabled(player.currentSong == nil)
            Button("Next Song") { editing(#selector(NSResponder.moveToEndOfLine(_:))) { player.next() } }
                .keyboardShortcut(.rightArrow).disabled(!player.hasNext)
            Button("Previous Song") { editing(#selector(NSResponder.moveToBeginningOfLine(_:))) { player.previous() } }
                .keyboardShortcut(.leftArrow).disabled(player.currentSong == nil)
            Button("Forward 10 Seconds") { player.seek(to: min(player.currentTime + 10, player.duration)) }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option]).disabled(player.currentSong == nil)
            Button("Back 10 Seconds") { player.seek(to: max(player.currentTime - 10, 0)) }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option]).disabled(player.currentSong == nil)
            Divider()
            Button("Volume Up") { editing(#selector(NSResponder.moveToBeginningOfDocument(_:))) { player.outputVolume = min(player.outputVolume + 0.06, 1) } }
                .keyboardShortcut(.upArrow)
            Button("Volume Down") { editing(#selector(NSResponder.moveToEndOfDocument(_:))) { player.outputVolume = max(player.outputVolume - 0.06, 0) } }
                .keyboardShortcut(.downArrow)
            Divider()
            Toggle("Shuffle", isOn: Binding(get: { player.shuffleEnabled }, set: { player.shuffleEnabled = $0 }))
            Picker("Repeat", selection: Binding(get: { player.repeatMode }, set: { player.repeatMode = $0 })) {
                Text("Off").tag(RepeatMode.off)
                Text("All").tag(RepeatMode.all)
                Text("One").tag(RepeatMode.one)
            }
            Divider()
            Button(player.currentSong.map(library.isLiked) == true ? "Remove From Liked" : "Like Song") {
                if let song = player.currentSong { library.toggleLike(song) }
            }
            .keyboardShortcut("l", modifiers: [.command, .shift]).disabled(player.currentSong == nil)
        }
    }

    /// ⌘-arrows move the cursor while text is being edited; otherwise they run [action].
    private func editing(_ selector: Selector, else action: () -> Void) {
        if let text = NSApp.keyWindow?.firstResponder as? NSTextView { text.doCommand(by: selector) } else { action() }
    }
}

/// Space plays and pauses unless something is being typed.
@MainActor
enum SpaceBarMonitor {
    private static var monitor: Any?

    static func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let swallow = MainActor.assumeIsolated { () -> Bool in
                guard event.charactersIgnoringModifiers == " ", !event.isARepeat,
                      event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
                      let window = NSApp.keyWindow, window.identifier?.rawValue == "main", window.attachedSheet == nil,
                      !(window.firstResponder is NSTextView),
                      PlayerController.shared.currentSong != nil else { return false }
                PlayerController.shared.togglePlayPause()
                return true
            }
            return swallow ? nil : event
        }
    }
}
