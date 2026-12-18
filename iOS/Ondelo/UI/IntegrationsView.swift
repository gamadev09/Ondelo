import SwiftUI
import UniformTypeIdentifiers

/// Scrobbling, Spotify import and backups.
struct IntegrationsView: View {
    private var scrobbler: Scrobbler { Scrobbler.shared }
    private var spotify: SpotifyImport { SpotifyImport.shared }
    @State private var lastfmUser = ""
    @State private var lastfmPassword = ""
    @State private var lastfmKey = ""
    @State private var lastfmSecret = ""
    @State private var lastfmError: String?
    @State private var signingIn = false
    @State private var brainzToken = ""
    @State private var brainzStatus: String?
    @State private var spotifyLink = ""
    @State private var exporting = false
    @State private var importingBackup = false
    @State private var backupMessage: String?

    var body: some View {
        @Bindable var scrobbler = scrobbler
        Form {
            Section {
                if let user = scrobbler.lastfmUsername {
                    Toggle("Scrobble to Last.fm as \(user)", isOn: $scrobbler.lastfmEnabled)
                    Button("Sign Out of Last.fm", role: .destructive) { scrobbler.signOutLastfm() }
                } else {
                    TextField("Username", text: $lastfmUser).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("Password", text: $lastfmPassword)
                    TextField("API key", text: $lastfmKey).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("Shared secret", text: $lastfmSecret)
                    Button(signingIn ? "Signing In…" : "Sign In to Last.fm") {
                        signingIn = true
                        Task {
                            do {
                                try await scrobbler.signInLastfm(username: lastfmUser, password: lastfmPassword,
                                                                 apiKey: lastfmKey, secret: lastfmSecret)
                                lastfmPassword = ""
                                lastfmError = nil
                            } catch {
                                lastfmError = error.localizedDescription
                            }
                            signingIn = false
                        }
                    }
                    .disabled(lastfmUser.isEmpty || lastfmPassword.isEmpty || lastfmKey.isEmpty || lastfmSecret.isEmpty || signingIn)
                    if let lastfmError { Text(lastfmError).font(.caption).foregroundStyle(.red) }
                }
            } header: {
                Text("Last.fm")
            } footer: {
                Text("Create an API account at last.fm/api/account/create for the key and secret. They and the session stay in the Keychain.")
            }

            Section {
                Toggle("Submit listens", isOn: $scrobbler.listenBrainzEnabled)
                SecureField("User token", text: $brainzToken)
                Button("Save Token") {
                    scrobbler.listenBrainzToken = brainzToken
                    brainzToken = ""
                    Task {
                        brainzStatus = await scrobbler.checkListenBrainzToken().map { "Signed in as \($0)" } ?? "That token wasn't accepted."
                    }
                }
                .disabled(brainzToken.isEmpty)
                if let brainzStatus { Text(brainzStatus).font(.caption).foregroundStyle(.secondary) }
            } header: {
                Text("ListenBrainz")
            } footer: {
                Text("Your token is on listenbrainz.org/settings.")
            }

            Section {
                Toggle("Main artist only", isOn: $scrobbler.primaryArtistOnly)
                LabeledContent("Scrobbled from this \(DeviceName.short)", value: "\(scrobbler.scrobbledCount)")
                if let error = scrobbler.lastError { Text(error).font(.caption).foregroundStyle(.red) }
            } footer: {
                Text("A song counts after half of it, or four minutes, has played.")
            }

            Section {
                TextField("open.spotify.com/playlist/…", text: $spotifyLink)
                    .textInputAutocapitalization(.never).keyboardType(.URL).autocorrectionDisabled()
                Button("Import Playlist") { Task { await spotify.run(spotifyLink) } }
                    .disabled(spotifyLink.isEmpty || isImporting)
                switch spotify.phase {
                case .idle: EmptyView()
                case .reading: ProgressView("Reading the playlist…")
                case .matching(let done, let total):
                    ProgressView(value: Double(done), total: Double(max(total, 1))) {
                        Text("Finding songs on YouTube Music… \(done)/\(total)")
                    }
                case .finished(let name, let matched, let total):
                    Label("“\(name)” is in your Library: \(matched) of \(total) songs found.", systemImage: "checkmark.circle")
                    if !spotify.unmatched.isEmpty {
                        DisclosureGroup("Not found (\(spotify.unmatched.count))") {
                            ForEach(spotify.unmatched, id: \.self) { Text($0).font(.caption) }
                        }
                    }
                case .failed(let message):
                    Text(message).foregroundStyle(.red)
                }
            } header: {
                Text("Import from Spotify")
            } footer: {
                Text("Public playlists and albums, up to 50 songs each, matched on YouTube Music and saved as a playlist on this \(DeviceName.short).")
            }

            Section {
                Button("Back Up Library…") { exporting = true }
                Button("Restore From Backup…") { importingBackup = true }
                if let backupMessage { Text(backupMessage).font(.caption).foregroundStyle(.secondary) }
            } header: {
                Text("Backup")
            } footer: {
                Text("Likes, playlists, history and settings in one file. Save it to iCloud Drive, Google Drive or any Files location. Restoring adds to what's here; settings apply after a relaunch.")
            }
        }
        .navigationTitle("Integrations")
        .fileExporter(isPresented: $exporting, document: BackupDocument(backup: SonoraBackup.make()),
                      contentType: .json, defaultFilename: "Sonora Backup \(Date().formatted(.iso8601.year().month().day()))") { result in
            if case .success = result { backupMessage = "Backup saved." }
        }
        .fileImporter(isPresented: $importingBackup, allowedContentTypes: [.json]) { result in
            guard case .success(let url) = result else { return }
            do {
                try BackupDocument.read(url).restore()
                backupMessage = "Backup restored."
            } catch {
                backupMessage = "That file isn't a Sonora backup."
            }
        }
    }

    private var isImporting: Bool {
        switch spotify.phase {
        case .reading, .matching: return true
        default: return false
        }
    }
}

/// Create or join a party; everyone hears the same song at the same moment.
struct ListenTogetherView: View {
    @Environment(AppSettings.self) private var settings
    private var party: ListenTogether { ListenTogether.shared }
    @State private var code = ""
    @State private var busy = false
    @State private var editingServer = false

    var body: some View {
        @Bindable var party = party
        @Bindable var settings = settings
        Form {
            if let partyCode = party.code {
                Section {
                    LabeledContent("Party code") {
                        Text(partyCode).font(.title2.monospaced().weight(.bold))
                    }
                    LabeledContent("Connection", value: party.connection == .live ? "Live" : party.connection == .connecting ? "Connecting…" : "Offline")
                    if let link = party.inviteLink {
                        ShareLink(item: link, subject: Text("Listen with me on Sonora"),
                                  message: Text("Join my Sonora party with code \(partyCode)")) {
                            Label("Invite Friends", systemImage: "person.badge.plus")
                        }
                    }
                }
                Section("Listening (\(party.members.count))") {
                    ForEach(party.members) { member in
                        HStack {
                            Image(systemName: member.connected ? "circle.fill" : "circle").font(.caption2)
                                .foregroundStyle(member.connected ? .green : .secondary)
                            Text(member.name + (member.id == party.youId ? " (you)" : ""))
                            Spacer()
                            if member.isHost { Text("Host").font(.caption).foregroundStyle(.secondary) }
                        }
                        .swipeActions {
                            if party.isHost, member.id != party.youId {
                                Button("Remove", role: .destructive) { party.kick(member) }
                            }
                        }
                    }
                }
                if party.isHost {
                    Section {
                        Toggle("Only I can control playback", isOn: Binding(get: { party.hostOnlyControl },
                                                                           set: { party.setHostOnlyControl($0) }))
                    }
                }
                Section {
                    Button("Leave Party", role: .destructive) { party.leave() }
                }
            } else {
                Section {
                    TextField("Your name", text: $settings.displayName)
                } footer: {
                    Text("Friends see this name in the party.")
                }
                Section {
                    Button {
                        busy = true
                        Task { await party.create(); busy = false }
                    } label: {
                        Label("Start a Party", systemImage: "person.3.fill")
                    }
                    .disabled(busy)
                }
                Section("Join a Party") {
                    TextField("Code or invite link", text: $code)
                        .textInputAutocapitalization(.characters).autocorrectionDisabled()
                    Button("Join") {
                        busy = true
                        Task { await party.join(code); busy = false }
                    }
                    .disabled(code.isEmpty || busy)
                }
                Section {
                    if editingServer {
                        TextField("Server", text: $party.server)
                            .textInputAutocapitalization(.never).keyboardType(.URL).autocorrectionDisabled()
                        Button("Use Default Server") { party.server = ListenTogether.defaultServer }
                    } else {
                        Button("Party Server: \(URL(string: party.server)?.host ?? party.server)") { editingServer = true }
                    }
                } footer: {
                    Text("Works with the Android app: everyone in a party must use the same server.")
                }
            }
            if let error = party.error {
                Section { Text(error).foregroundStyle(.red) }
            }
        }
        .navigationTitle("Listen Together")
    }
}

/// Your listening, summed up from this iPhone's history (Android's Replay).
struct ReplayView: View {
    @Environment(PlayerController.self) private var player
    private var library: LibraryStore { LibraryStore.shared }
    @State private var period: Period = .year

    enum Period: String, CaseIterable, Identifiable {
        case month = "This Month", year = "This Year", all = "All Time"
        var id: String { rawValue }
        var start: Date {
            let calendar = Calendar.current
            switch self {
            case .month: return calendar.dateInterval(of: .month, for: Date())?.start ?? Date()
            case .year: return calendar.dateInterval(of: .year, for: Date())?.start ?? Date()
            case .all: return .distantPast
            }
        }
    }

    private var entries: [HistoryEntry] { library.history.filter { $0.playedAt >= period.start } }

    var body: some View {
        let entries = self.entries
        let minutes = entries.reduce(0.0) { $0 + ($1.song.durationSeconds ?? 180) } / 60
        let topSongs = Dictionary(grouping: entries, by: \.song.videoId)
            .map { (song: $0.value[0].song, plays: $0.value.count) }
            .sorted { $0.plays > $1.plays }.prefix(25)
        let topArtists = Dictionary(grouping: entries, by: { LyricsQuery.primaryArtist($0.song.artist) })
            .map { (name: $0.key, plays: $0.value.count, art: $0.value[0].song) }
            .sorted { $0.plays > $1.plays }.prefix(10)
        List {
            Picker("Period", selection: $period) {
                ForEach(Period.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)
            if !entries.isEmpty {
                Section {
                    HStack {
                        stat("\(Int(minutes))", "minutes")
                        stat("\(Set(entries.map(\.song.videoId)).count)", "songs")
                        stat("\(Set(entries.map { LyricsQuery.primaryArtist($0.song.artist) }).count)", "artists")
                    }
                }
                Section("Top Artists") {
                    ForEach(Array(topArtists.enumerated()), id: \.offset) { index, artist in
                        HStack(spacing: 12) {
                            Text("\(index + 1)").font(.headline.monospacedDigit()).frame(width: 24)
                            ArtworkView(url: artist.art.artwork(120)).frame(width: 40, height: 40).clipShape(Circle())
                            Text(artist.name)
                            Spacer()
                            Text("\(artist.plays) plays").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Section {
                    Button {
                        player.play(topSongs.map(\.song), source: "Replay")
                    } label: {
                        Label("Play Your Top Songs", systemImage: "play.fill")
                    }
                    ForEach(Array(topSongs.enumerated()), id: \.offset) { index, entry in
                        SongRow(song: entry.song, index: index + 1) {
                            player.play(topSongs.map(\.song), startAt: index, source: "Replay")
                        }
                    }
                } header: {
                    Text("Top Songs")
                }
            }
        }
        .emptyState(entries.isEmpty) {
            ContentUnavailableView("Nothing played yet", systemImage: "chart.bar", description: Text("Replay fills in as you listen."))
        }
        .navigationTitle("Replay")
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack {
            Text(value).font(.title.weight(.heavy)).foregroundStyle(Color.sonoraAccent)
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}
