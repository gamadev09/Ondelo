import CryptoKit
import Foundation
import SwiftUI

/// Music folders played from where they are (the Kotlin app's "Local Music
/// Folders"). The sandbox lets Sonora back in through a bookmark of each.
@MainActor
@Observable
final class WatchedFolders {
    static let shared = WatchedFolders()

    struct Folder: Codable, Identifiable, Hashable {
        var id = UUID()
        var name: String
        var bookmark: Data
    }

    private struct Entry: Codable {
        var folder: UUID
        var modified: Date
        var song: Song
    }

    private(set) var folders: [Folder] = []
    private(set) var scanning = false
    /// Folders whose disk or server isn't there right now.
    private(set) var missing: Set<UUID> = []

    @ObservationIgnored private var urls: [UUID: URL] = [:]
    @ObservationIgnored private var entries: [String: Entry] = [:]
    @ObservationIgnored private var stream: FSEventStreamRef?
    @ObservationIgnored private var scan: Task<Void, Never>?
    @ObservationIgnored private let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("watched-folders.json")

    private struct Saved: Codable {
        var folders: [Folder]
        var entries: [String: Entry]
    }

    private init() {
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Saved.self, from: data) {
            folders = saved.folders
            entries = saved.entries
        }
        folders.forEach(openFolder)
        publish()
        watch()
        rescan()
    }

    func add(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard !urls.values.contains(url),
              let bookmark = try? url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess]) else { return }
        let folder = Folder(name: url.lastPathComponent, bookmark: bookmark)
        folders.append(folder)
        openFolder(folder)
        save()
        watch()
        rescan()
    }

    func remove(_ folder: Folder) {
        urls.removeValue(forKey: folder.id)?.stopAccessingSecurityScopedResource()
        folders.removeAll { $0.id == folder.id }
        for (path, entry) in entries where entry.folder == folder.id { drop(path) }
        save()
        publish()
        watch()
    }

    func count(in folder: Folder) -> Int { entries.values.filter { $0.folder == folder.id }.count }

    private func openFolder(_ folder: Folder) {
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: folder.bookmark, options: .withSecurityScope, bookmarkDataIsStale: &stale),
              url.startAccessingSecurityScopedResource() else {
            missing.insert(folder.id)
            return
        }
        missing.remove(folder.id)
        urls[folder.id] = url
        if stale, let fresh = try? url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess]),
           let index = folders.firstIndex(where: { $0.id == folder.id }) {
            folders[index].bookmark = fresh
        }
    }

    // MARK: Scanning

    /// Reads tags for new or changed files only.
    func rescan() {
        scan?.cancel()
        scan = Task {
            scanning = true
            defer { if !Task.isCancelled { scanning = false } }
            for folder in folders where urls[folder.id] == nil { openFolder(folder) }
            for (id, root) in urls {
                guard let found = await Task.detached(priority: .utility, operation: { Self.files(in: root) }).value else {
                    // Unmounted: keep what we know, so it's back when the disk is.
                    missing.insert(id)
                    continue
                }
                missing.remove(id)
                for path in entries.filter({ $0.value.folder == id && found[$0.key] == nil }).map(\.key) { drop(path) }
                var sinceSave = 0
                for (path, modified) in found.sorted(by: { $0.key < $1.key }) where entries[path]?.modified != modified {
                    guard !Task.isCancelled else { return }
                    let url = URL(fileURLWithPath: path)
                    let key = Self.key(path)
                    var song = await LocalLibrary.describe(url, fallbackTitle: url.deletingPathExtension().lastPathComponent,
                                                           artwork: LocalLibrary.shared.artworkFile(id: key))
                    song.videoId = "local:\(key)"
                    song.localFile = path
                    entries[path] = Entry(folder: id, modified: modified, song: song)
                    sinceSave += 1
                    if sinceSave == 50 { sinceSave = 0; publish(); save() }
                }
            }
            publish()
            save()
        }
    }

    private nonisolated static func files(in root: URL) -> [String: Date]? {
        guard (try? root.checkResourceIsReachable()) == true,
              let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
                                                        options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return nil }
        var found: [String: Date] = [:]
        for case let url as URL in walk where LocalLibrary.audioExtensions.contains(url.pathExtension.lowercased()) {
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
            if values?.isRegularFile == true { found[url.path] = values?.contentModificationDate ?? .distantPast }
        }
        return found
    }

    private nonisolated static func key(_ path: String) -> String {
        SHA256.hash(data: Data(path.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    private func drop(_ path: String) {
        entries[path] = nil
        try? FileManager.default.removeItem(at: LocalLibrary.shared.artworkFile(id: Self.key(path)))
    }

    private func publish() {
        LocalLibrary.shared.linked = entries.values.map(\.song).sorted {
            ($0.artist, $0.albumName ?? "", $0.localFile ?? "") < ($1.artist, $1.albumName ?? "", $1.localFile ?? "")
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(Saved(folders: folders, entries: entries)) { try? data.write(to: file, options: .atomic) }
    }

    /// Rescans two seconds after anything in the folders changes.
    private func watch() {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
        }
        guard !urls.isEmpty else { return }
        stream = FSEventStreamCreate(nil, { _, _, _, _, _, _ in
            MainActor.assumeIsolated { WatchedFolders.shared.rescan() }
        }, nil, urls.values.map(\.path) as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 2,
           FSEventStreamCreateFlags(kFSEventStreamCreateFlagNone))
        if let stream {
            FSEventStreamSetDispatchQueue(stream, .main)
            FSEventStreamStart(stream)
        }
    }
}

struct WatchedFoldersSection: View {
    @State private var picking = false
    private var watched: WatchedFolders { .shared }

    var body: some View {
        Section {
            ForEach(watched.folders) { folder in
                HStack {
                    Label(folder.name, systemImage: "folder")
                    Spacer()
                    Text(watched.missing.contains(folder.id) ? "Not connected" : "\(watched.count(in: folder)) songs").foregroundStyle(.secondary)
                    Button { watched.remove(folder) } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                        .help("Stop watching this folder (the files stay where they are)")
                }
            }
            HStack {
                Button { picking = true } label: { Label("Add Music Folder…", systemImage: "folder.badge.plus") }
                if watched.scanning { ProgressView().controlSize(.small) }
                Spacer()
                if !watched.folders.isEmpty { Button("Rescan") { watched.rescan() }.disabled(watched.scanning) }
            }
        } header: {
            Text("Music Folders")
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { urls.forEach(watched.add) }
        }
    }
}
