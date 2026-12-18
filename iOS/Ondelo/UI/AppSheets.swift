import SwiftUI

extension View {
    /// The app-wide sheets (Add to Playlist, Song Info). Presented from Now
    /// Playing while it's up — a sheet on the root can't appear over a full-screen cover.
    func appSheets(active: Bool) -> some View {
        modifier(AppSheets(active: active))
    }
}

private struct AppSheets: ViewModifier {
    var active: Bool
    @Environment(NavigationModel.self) private var navigation

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: Binding(get: { active && navigation.playlistPickerSongs != nil },
                                        set: { if !$0 { navigation.playlistPickerSongs = nil } })) {
                PlaylistPickerSheet(songs: navigation.playlistPickerSongs ?? [])
            }
            .sheet(item: Binding(get: { active ? navigation.songInfo : nil },
                                 set: { navigation.songInfo = $0 })) { song in
                SongInfoSheet(song: song)
            }
    }
}
