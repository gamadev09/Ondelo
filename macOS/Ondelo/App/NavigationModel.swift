import SwiftUI

enum AppTab: Hashable {
    case home, explore, library, search
}

/// A sidebar entry: one of the main pages, or a page of its own (Liked Songs, a playlist…).
enum SidebarItem: Hashable {
    case tab(AppTab)
    case page(Route)
}

/// Where the window is: a sidebar entry and what's been opened from it.
struct Place: Hashable {
    var item: SidebarItem
    var path: [Route] = []
}

/// Navigation for the Mac window. Every move is kept, so Back and Forward work
/// like a browser's (the Kotlin app's `DesktopRoute` history), across sidebar entries too.
/// Shared screens use the same names as the iPhone's model.
@Observable
@MainActor
final class NavigationModel {
    enum Drawer { case lyrics, queue }

    private var places = [Place(item: .tab(.home))]
    private var index = 0

    var showNowPlaying = false
    var drawer: Drawer?
    var playlistPickerSongs: [Song]?
    var songInfo: Song?
    /// A query the Search page should run as soon as it's showing (deep links).
    var searchRequest: String?
    /// Bumped to put the cursor in the search field.
    var searchFocus = 0
    /// Bumped by Reload, to rebuild the page on screen.
    private(set) var reloads = 0

    var place: Place { places[index] }
    var canGoBack: Bool { index > 0 }
    var canGoForward: Bool { index < places.count - 1 }

    var tab: AppTab {
        get { if case .tab(let tab) = place.item { tab } else { .library } }
        set { go(to: Place(item: .tab(newValue))) }
    }

    /// The pages pushed on the current entry, for its `NavigationStack`.
    var path: Binding<[Route]> {
        Binding(get: { self.place.path }, set: { self.go(to: Place(item: self.place.item, path: $0)) })
    }

    func go(to place: Place) {
        showNowPlaying = false
        guard place != self.place else { return }
        places.removeSubrange((index + 1)...)
        places.append(place)
        if places.count > 100 { places.removeFirst(places.count - 100) }
        index = places.count - 1
    }

    /// Opens [route] over the page on screen, closing Now Playing if it's up.
    func open(_ route: Route) {
        if place.path.last == route || (place.path.isEmpty && place.item == .page(route)) {
            showNowPlaying = false
            return
        }
        go(to: Place(item: place.item, path: place.path + [route]))
    }

    func back() {
        if showNowPlaying { showNowPlaying = false } else if canGoBack { index -= 1 }
    }

    func forward() {
        showNowPlaying = false
        if canGoForward { index += 1 }
    }

    func search() {
        go(to: Place(item: .tab(.search)))
        searchFocus += 1
    }

    func toggle(_ target: Drawer) {
        withAnimation(.smooth(duration: 0.28)) { drawer = drawer == target ? nil : target }
    }

    func reload() {
        Task {
            await InnerTube.shared.forgetPages()
            reloads += 1
        }
    }
}
