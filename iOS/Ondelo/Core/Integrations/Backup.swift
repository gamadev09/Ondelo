import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// Everything worth keeping in one JSON file (likes, playlists, history,
/// searches and settings), saved with the system share sheet / Files, so it
/// can go to iCloud Drive, Google Drive or anywhere else the user has. The
/// iOS stand-in for Android's Drive backup.
struct SonoraBackup: Codable {
    var version = 1
    var created = Date()
    var liked: [Song]
    var playlists: [LocalPlaylist]
    var history: [HistoryEntry]
    var searches: [String]
    var settings: [String: String]

    /// Settings keys that travel with a backup (secrets never do).
    static let settingKeys = [
        "streamQualityWifi", "streamQualityCellular", "downloadQuality", "dolbyAtmos", "theme", "autoplay", "normalizeLoudness",
        "keepHistory", "saveSearchHistory", "lyricsProviders", "lyricsTextSize", "sleepTimerFadeOut", "showNerdStats",
        "displayName", "disabledLyricsProviders", "preferWordSync", "lyricsMode", "translationLanguage",
        "crossfadeSeconds", "autoMix", "skipSilence", "equalizerEnabled",
        "equalizerBands", "equalizerPreamp", "balance", "audioCacheLimitMB", "accentFromArtwork", "animatedBackground",
    ]

    @MainActor
    static func make() -> SonoraBackup {
        let library = LibraryStore.shared
        var settings: [String: String] = [:]
        for key in settingKeys {
            guard let value = UserDefaults.standard.object(forKey: key),
                  let data = try? JSONSerialization.data(withJSONObject: [value]),
                  let text = String(data: data, encoding: .utf8) else { continue }
            settings[key] = text
        }
        return SonoraBackup(liked: library.liked, playlists: library.playlists, history: library.history,
                            searches: library.searches, settings: settings)
    }

    /// Merges a backup in: likes, playlists and history are added to what's
    /// here; settings are replaced and take effect on the next launch.
    @MainActor
    func restore() {
        LibraryStore.shared.merge(self)
        for (key, text) in settings where Self.settingKeys.contains(key) {
            guard let data = text.data(using: .utf8), let array = try? JSONSerialization.jsonObject(with: data) as? [Any],
                  let value = array.first else { continue }
            UserDefaults.standard.set(value, forKey: key)
        }
    }
}

struct BackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var backup: SonoraBackup

    init(backup: SonoraBackup) { self.backup = backup }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        backup = try decoder.decode(SonoraBackup.self, from: data)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return FileWrapper(regularFileWithContents: try encoder.encode(backup))
    }

    static func read(_ url: URL) throws -> SonoraBackup {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(SonoraBackup.self, from: Data(contentsOf: url))
    }
}
