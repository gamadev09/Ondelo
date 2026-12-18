import SwiftUI

struct Sidebar: View {
    @Environment(NavigationModel.self) private var navigation
    @Environment(LibraryStore.self) private var library
    @Environment(AuthStore.self) private var auth
    @State private var accountPlaylists: [ShelfItem] = []
    @State private var naming = false
    @State private var name = ""
    @State private var renaming: LocalPlaylist?
    @State private var showLogin = false

    private var selection: Binding<SidebarItem?> {
        Binding(get: { navigation.place.item }, set: { item in
            if let item { navigation.go(to: Place(item: item)) }
        })
    }

    var body: some View {
        List(selection: selection) {
            entry("Home", "house", .tab(.home))
            entry("Explore", "square.grid.2x2", .tab(.explore))
            entry("Search", "magnifyingglass", .tab(.search))

            Section("Library") {
                entry("Overview", "square.stack", .tab(.library))
                entry("Liked Songs", "heart", .page(.liked))
                entry("Downloads", "arrow.down.circle", .page(.downloads))
                entry("History", "clock", .page(.history))
                entry("Replay", "chart.bar", .page(.replay))
                entry("Files & Sources", "externaldrive", .page(.sources))
            }

            if auth.isSignedIn {
                Section("YouTube Music") {
                    entry("Mixes", "sparkles", .page(.mixes))
                    entry("Albums", "square.stack.3d.up", .page(.accountLibrary(.albums)))
                    entry("Artists", "music.mic", .page(.accountLibrary(.artists)))
                    entry("Subscriptions", "person.2", .page(.accountLibrary(.subscriptions)))
                }
            }

            Section("Playlists") {
                Button { name = ""; naming = true } label: { Label("New Playlist…", systemImage: "plus") }
                    .buttonStyle(.plain)
                ForEach(library.playlists) { playlist in
                    playlistRow(playlist.name, art: playlist.songs.first?.artwork(80))
                        .tag(SidebarItem.page(.localPlaylist(playlist.id)))
                        .contextMenu {
                            Button("Play") { PlayerController.shared.play(playlist.songs, source: playlist.name) }
                                .disabled(playlist.songs.isEmpty)
                            Button("Rename…") { name = playlist.name; renaming = playlist }
                            Divider()
                            Button("Delete Playlist", role: .destructive) { delete(playlist) }
                        }
                        .dropDestination(for: String.self) { ids, _ in add(ids, to: playlist) }
                }
                ForEach(accountPlaylists) { item in
                    if let browse = item.asBrowse {
                        playlistRow(item.title, art: Artwork.url(item.thumbnailUrl, size: 80))
                            .tag(SidebarItem.page(.browse(browse)))
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 320)
        .safeAreaInset(edge: .bottom, spacing: 0) { account }
        .task(id: "\(auth.isSignedIn)-\(navigation.reloads)") {
            accountPlaylists = auth.isSignedIn ? (try? await MusicRepository.libraryPlaylists()) ?? [] : []
        }
        .alert("New Playlist", isPresented: $naming) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Create") { if let name = trimmed { library.createPlaylist(name) } }
        }
        .alert("Rename Playlist", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Save") { if let name = trimmed, let playlist = renaming { library.renamePlaylist(playlist.id, to: name) } }
        }
        .sheet(isPresented: $showLogin) { LoginView().frame(width: 520, height: 680) }
    }

    private var trimmed: String? {
        let text = name.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : text
    }

    private func entry(_ title: LocalizedStringKey, _ icon: String, _ item: SidebarItem) -> some View {
        Label {
            Text(title).modifier(SelectedText())
        } icon: {
            Image(systemName: icon).modifier(SelectedText())
        }
        .tag(item)
    }

    private func playlistRow(_ title: String, art: URL?) -> some View {
        Label {
            Text(title).lineLimit(1).modifier(SelectedText())
        } icon: {
            ArtworkView(url: art, cornerRadius: 4).frame(width: 20, height: 20)
        }
    }

    /// Your account at the foot of the sidebar, or the way to connect one.
    private var account: some View {
        HStack(spacing: 10) {
            if auth.isSignedIn {
                SettingsLink {
                    HStack(spacing: 10) {
                        ArtworkView(url: Artwork.url(auth.account?.avatarUrl, size: 80), circle: true).frame(width: 26, height: 26)
                        Text(auth.account?.name ?? "Signed in").lineLimit(1)
                    }
                }
            } else {
                Button { showLogin = true } label: { Label("Sign In", systemImage: "person.crop.circle") }
            }
            Spacer(minLength: 0)
            SettingsLink { Image(systemName: "gearshape") }.help("Settings")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func delete(_ playlist: LocalPlaylist) {
        if navigation.place.item == .page(.localPlaylist(playlist.id)) { navigation.tab = .library }
        library.deletePlaylist(playlist.id)
    }

    /// A song dragged from the player bar.
    private func add(_ ids: [String], to playlist: LocalPlaylist) -> Bool {
        let songs = ([PlayerController.shared.currentSong].compactMap { $0 } + PlayerController.shared.queue.map(\.song))
        let dropped = ids.compactMap { id in songs.first { $0.videoId == id } }
        guard !dropped.isEmpty else { return false }
        library.add(dropped, to: playlist.id)
        return true
    }
}

/// The highlight is white in dark mode, where the list's own white text would vanish on it.
private struct SelectedText: ViewModifier {
    @Environment(\.backgroundProminence) private var prominence
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content
            .foregroundStyle(prominence == .increased ? (scheme == .dark ? Color.black : .white) : .primary)
    }
}
