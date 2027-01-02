import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// Grouped settings matching Android's `SettingsSheet.kt`: a black scroll view
/// with live search, four inset-card groups, and focused sub-pages.
struct SettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(AuthStore.self) private var auth
    @State private var searchQuery = ""
    @State private var showLogin = false

    private var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
    }

    private var trimmedQuery: String {
        searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Settings")
                    .type(.displayLarge)
                    .padding(.horizontal, pageGutter)
                    .padding(.top, 8)

                settingsSearchField
                    .padding(.horizontal, pageGutter)

                if trimmedQuery.isEmpty {
                    mainSections
                } else {
                    searchResults
                }

                VStack(spacing: 2) {
                    Text("Ondelo \(version)")
                        .type(.labelSmall)
                        .foregroundStyle(Color.sonoraSecondary)
                    Text("YouTube Music")
                        .type(.bodySmall)
                        .foregroundStyle(Color.sonoraSecondary.opacity(0.8))
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
        }
        .scrollIndicators(.hidden)
        .background(Color.sonoraBackground)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showLogin) { LoginView() }
    }

    private var settingsSearchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Color.sonoraSecondary)
            TextField("Search settings", text: $searchQuery)
                .type(.bodyLarge)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if !searchQuery.isEmpty {
                Button { searchQuery = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Color.sonoraSecondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .background(Color.sonoraSurfaceVariant, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    @ViewBuilder
    private var mainSections: some View {
        SettingsCardGroup(header: "ACCOUNT") {
            NavigationLink {
                AccountSettingsView()
            } label: {
                HStack(spacing: 14) {
                    if auth.isSignedIn, let url = Artwork.url(auth.account?.avatarUrl, size: 120) {
                        ArtworkView(url: url, circle: true)
                            .frame(width: 34, height: 34)
                    } else {
                        Image(systemName: "person.circle.fill")
                            .font(.system(size: 26))
                            .foregroundStyle(.primary)
                            .frame(width: 34, height: 34)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(auth.isSignedIn ? (auth.account?.name ?? "Account") : "Account")
                            .type(.bodyLarge)
                            .foregroundStyle(.primary)
                        Text(auth.isSignedIn ? (auth.account?.handle ?? "Signed in to YouTube Music") : "Sign in to YouTube Music")
                            .type(.bodySmall)
                            .foregroundStyle(Color.sonoraSecondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.sonoraSecondary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }

        SettingsCardGroup(header: "EXPERIENCE") {
            NavigationLink { AudioPlaybackSettingsView() } label: {
                SettingsRowLabel(icon: "waveform", title: "Playback")
            }
            .buttonStyle(.plain)
            SettingsDivider()
            NavigationLink { AppearanceSettingsView() } label: {
                SettingsRowLabel(icon: "circle.lefthalf.filled", title: "Appearance")
            }
            .buttonStyle(.plain)
        }

        SettingsCardGroup(header: "LIBRARY & STORAGE") {
            NavigationLink { StorageSettingsView() } label: {
                SettingsRowLabel(icon: "internaldrive", title: "Downloads & Storage")
            }
            .buttonStyle(.plain)
            SettingsDivider()
            NavigationLink { LibrarySettingsView() } label: {
                SettingsRowLabel(icon: "folder", title: "Library")
            }
            .buttonStyle(.plain)
            SettingsDivider()
            NavigationLink { PrivacyDataSettingsView() } label: {
                SettingsRowLabel(icon: "shield", title: "Privacy & Data")
            }
            .buttonStyle(.plain)
        }

        SettingsCardGroup(header: "GENERAL") {
            NavigationLink { AboutSettingsView() } label: {
                SettingsRowLabel(icon: "info.circle", title: "About Ondelo")
            }
            .buttonStyle(.plain)
        }
    }

    private struct SearchEntry: Identifiable {
        let id: String
        let icon: String
        let title: String
        let subtitle: String
        let keywords: String
        let destination: AnyView
    }

    private var allSearchEntries: [SearchEntry] {
        [
            SearchEntry(id: "account", icon: "person", title: "Account", subtitle: "YouTube Music sign-in & sync",
                        keywords: "account login sign in google youtube sync", destination: AnyView(AccountSettingsView())),
            SearchEntry(id: "quality", icon: "wifi", title: "Audio quality", subtitle: "Playback · Wi-Fi & cellular",
                        keywords: "audio quality wifi cellular lossless high data saver bitrate", destination: AnyView(AudioPlaybackSettingsView())),
            SearchEntry(id: "crossfade", icon: "slider.horizontal.3", title: "Crossfade & AutoMix", subtitle: "Playback",
                        keywords: "crossfade automix gapless mix transition skip silence", destination: AnyView(AudioPlaybackSettingsView())),
            SearchEntry(id: "loudness", icon: "speaker.wave.2", title: "Loudness normalization", subtitle: "Playback",
                        keywords: "loudness normalize volume sleep timer fade", destination: AnyView(AudioPlaybackSettingsView())),
            SearchEntry(id: "equalizer", icon: "slider.vertical.3", title: "Equalizer", subtitle: "Playback",
                        keywords: "equalizer eq bands bass treble preset balance", destination: AnyView(EqualizerView())),
            SearchEntry(id: "theme", icon: "circle.lefthalf.filled", title: "Theme", subtitle: "Appearance · System, Light, Dark",
                        keywords: "theme dark light system appearance", destination: AnyView(AppearanceSettingsView())),
            SearchEntry(id: "motion", icon: "sparkles", title: "Animated cover art & motion", subtitle: "Appearance",
                        keywords: "animated cover art canvas reduce animation motion", destination: AnyView(AppearanceSettingsView())),
            SearchEntry(id: "downloads", icon: "arrow.down.circle", title: "Downloads & Storage", subtitle: "Download quality & Offline Vault",
                        keywords: "download quality storage cache offline vault clear image song limit", destination: AnyView(StorageSettingsView())),
            SearchEntry(id: "library", icon: "folder", title: "Library", subtitle: "Local files & WebDAV",
                        keywords: "library local music import files webdav", destination: AnyView(LibrarySettingsView())),
            SearchEntry(id: "spotify", icon: "square.and.arrow.down.on.square", title: "Import from Spotify", subtitle: "Library · Copy Spotify playlists",
                        keywords: "spotify import playlist transfer copy", destination: AnyView(LibrarySettingsView())),
            SearchEntry(id: "replay", icon: "chart.bar", title: "Replay", subtitle: "Privacy & Data",
                        keywords: "replay stats wrapped top songs artists", destination: AnyView(ReplayView())),
            SearchEntry(id: "backup", icon: "square.and.arrow.up", title: "Export & Import data", subtitle: "Privacy & Data",
                        keywords: "backup export import restore json data privacy", destination: AnyView(PrivacyDataSettingsView())),
            SearchEntry(id: "nerd", icon: "gauge", title: "Show stats for nerds", subtitle: "About Ondelo",
                        keywords: "stats nerds diagnostics codec bitrate about version", destination: AnyView(AboutSettingsView())),
        ]
    }

    @ViewBuilder
    private var searchResults: some View {
        let matches = allSearchEntries.filter { entry in
            entry.title.lowercased().contains(trimmedQuery)
                || entry.subtitle.lowercased().contains(trimmedQuery)
                || entry.keywords.contains(trimmedQuery)
        }
        if matches.isEmpty {
            ContentUnavailableView.search(text: searchQuery)
                .padding(.top, 24)
        } else {
            SettingsCardGroup(header: "RESULTS") {
                ForEach(Array(matches.enumerated()), id: \.element.id) { index, entry in
                    if index > 0 { SettingsDivider() }
                    NavigationLink { entry.destination } label: {
                        SettingsRowLabel(icon: entry.icon, title: entry.title, subtitle: entry.subtitle)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

// MARK: - Settings Card Primitives

struct SettingsCardGroup<Content: View>: View {
    var header: String? = nil
    var footer: String? = nil
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let header {
                Text(header)
                    .type(.labelSmall)
                    .foregroundStyle(Color.sonoraSecondary)
                    .padding(.horizontal, pageGutter + 12)
            }
            VStack(spacing: 0) {
                content()
            }
            .background(Color.sonoraSurfaceVariant, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .padding(.horizontal, pageGutter)
            if let footer {
                Text(footer)
                    .type(.bodySmall)
                    .foregroundStyle(Color.sonoraSecondary)
                    .padding(.horizontal, pageGutter + 12)
            }
        }
    }
}

struct SettingsDivider: View {
    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.08))
            .frame(height: 0.5)
            .padding(.leading, 54)
    }
}

struct SettingsRowLabel: View {
    var icon: String
    var title: String
    var subtitle: String? = nil
    var value: String? = nil
    var showChevron = true
    var destructive = false

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(destructive ? Color.red : Color.primary)
                .frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .type(.bodyLarge)
                    .foregroundStyle(destructive ? Color.red : Color.primary)
                if let subtitle {
                    Text(subtitle)
                        .type(.bodySmall)
                        .foregroundStyle(Color.sonoraSecondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            if let value {
                Text(value)
                    .type(.bodyMedium)
                    .foregroundStyle(Color.sonoraSecondary)
            }
            if showChevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.sonoraSecondary)
            }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 52)
        .padding(.vertical, subtitle == nil ? 0 : 8)
        .contentShape(Rectangle())
    }
}

private struct SettingsToggleRow: View {
    var icon: String
    var title: String
    var subtitle: String? = nil
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(.primary)
                .frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).type(.bodyLarge).foregroundStyle(.primary)
                if let subtitle {
                    Text(subtitle).type(.bodySmall).foregroundStyle(Color.sonoraSecondary).lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .tint(Color.primary)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 52)
        .padding(.vertical, subtitle == nil ? 0 : 8)
    }
}

// MARK: - Sub-pages

private struct AccountSettingsView: View {
    @Environment(AuthStore.self) private var auth
    @State private var showLogin = false
    @State private var confirmSignOut = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Account")
                    .type(.displayLarge)
                    .padding(.horizontal, pageGutter)
                    .padding(.top, 8)

                SettingsCardGroup {
                    if auth.isSignedIn {
                        HStack(spacing: 14) {
                            ArtworkView(url: Artwork.url(auth.account?.avatarUrl, size: 120), circle: true)
                                .frame(width: 48, height: 48)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(auth.account?.name ?? "Signed in").type(.titleMedium)
                                if let handle = auth.account?.handle {
                                    Text(handle).type(.bodySmall).foregroundStyle(Color.sonoraSecondary)
                                }
                            }
                            Spacer()
                        }
                        .padding(16)
                        SettingsDivider()
                        Button { Task { await auth.syncLibrary() } } label: {
                            HStack(spacing: 14) {
                                Image(systemName: "arrow.triangle.2.circlepath")
                                    .font(.system(size: 18, weight: .medium))
                                    .frame(width: 24, height: 24)
                                Text("Sync Likes Now").type(.bodyLarge)
                                Spacer()
                                if auth.isSyncing {
                                    ProgressView()
                                } else if let error = auth.syncError {
                                    Text(error).type(.bodySmall).foregroundStyle(.red).lineLimit(1)
                                } else if let last = auth.lastSync {
                                    Text(last.formatted(.relative(presentation: .named)))
                                        .type(.bodySmall).foregroundStyle(Color.sonoraSecondary)
                                }
                            }
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 16)
                            .frame(minHeight: 52)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(auth.isSyncing)
                        SettingsDivider()
                        Button { confirmSignOut = true } label: {
                            SettingsRowLabel(icon: "rectangle.portrait.and.arrow.right", title: "Sign Out",
                                             showChevron: false, destructive: true)
                        }
                        .buttonStyle(.plain)
                    } else {
                        Button { showLogin = true } label: {
                            SettingsRowLabel(icon: "person.crop.circle.badge.plus", title: "Sign in to YouTube Music")
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.bottom, 24)
        }
        .background(Color.sonoraBackground)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showLogin) { LoginView() }
        .confirmationDialog("Sign out of YouTube Music?", isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button("Sign Out", role: .destructive) { Task { await auth.signOut() } }
        }
    }
}

private struct AudioPlaybackSettingsView: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Playback")
                    .type(.displayLarge)
                    .padding(.horizontal, pageGutter)
                    .padding(.top, 8)

                SettingsCardGroup(header: "AUDIO QUALITY") {
                    PickerRow(icon: "wifi", title: "Wi-Fi streaming", selection: $settings.streamQualityWifi) {
                        ForEach(AudioQuality.allCases) { Text($0.rawValue).tag($0) }
                    }
                    SettingsDivider()
                    PickerRow(icon: "antenna.radiowaves.left.and.right", title: "Cellular streaming", selection: $settings.streamQualityCellular) {
                        ForEach(AudioQuality.allCases) { Text($0.rawValue).tag($0) }
                    }
                }

                SettingsCardGroup(header: "PLAYBACK",
                                  footer: "AutoMix blends the end of one song into the start of the next, matching beats when clear.") {
                    SettingsToggleRow(icon: "speaker.wave.2", title: "Loudness normalization", isOn: $settings.normalizeLoudness)
                    if !settings.autoMix {
                        SettingsDivider()
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 14) {
                                Image(systemName: "waveform.path")
                                    .font(.system(size: 18, weight: .medium))
                                    .frame(width: 24, height: 24)
                                Text("Crossfade").type(.bodyLarge)
                                Spacer()
                                Text(settings.crossfadeSeconds == 0 ? "Off" : "\(Int(settings.crossfadeSeconds)) s")
                                    .type(.bodyMedium)
                                    .foregroundStyle(Color.sonoraSecondary)
                            }
                            Slider(value: $settings.crossfadeSeconds, in: 0...12, step: 1)
                                .tint(.primary)
                                .padding(.leading, 38)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                    }
                    SettingsDivider()
                    SettingsToggleRow(icon: "sparkles", title: "AutoMix", isOn: $settings.autoMix)
                    SettingsDivider()
                    SettingsToggleRow(icon: "scissors", title: "Skip silence", isOn: $settings.skipSilence)
                    SettingsDivider()
                    SettingsToggleRow(icon: "moon.zzz", title: "Sleep timer fade out", isOn: $settings.sleepTimerFadeOut)
                    SettingsDivider()
                    NavigationLink(value: Route.equalizer) {
                        SettingsRowLabel(
                            icon: "slider.vertical.3",
                            title: "Equalizer",
                            value: settings.equalizerEnabled
                                ? (EqualizerPreset.matching(settings.equalizerBands)?.rawValue ?? "Custom")
                                : "Off"
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.bottom, 24)
        }
        .background(Color.sonoraBackground)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct AppearanceSettingsView: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Appearance")
                    .type(.displayLarge)
                    .padding(.horizontal, pageGutter)
                    .padding(.top, 8)

                VStack(alignment: .leading, spacing: 8) {
                    Text("THEME")
                        .type(.labelSmall)
                        .foregroundStyle(Color.sonoraSecondary)
                        .padding(.horizontal, pageGutter + 12)
                    PillSegmentedControl(
                        options: [(ThemeMode.system, "System"), (ThemeMode.light, "Light"), (ThemeMode.dark, "Dark")],
                        selection: $settings.theme
                    )
                    .padding(.horizontal, pageGutter)
                }

                SettingsCardGroup {
                    SettingsToggleRow(icon: "figure.walk.motion", title: "Reduce animation", isOn: $settings.reduceAnimation)
                    SettingsDivider()
                    SettingsToggleRow(icon: "play.square", title: "Animated cover art", isOn: $settings.animatedCanvas)
                }
            }
            .padding(.bottom, 24)
        }
        .background(Color.sonoraBackground)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct StorageSettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(DownloadManager.self) private var downloads
    @Environment(PlayerController.self) private var player
    @State private var confirmDeleteDownloads = false
    @State private var confirmClearVault = false
    @State private var cacheBytes = 0
    @State private var vaultStatus: String?
    @State private var imageStatus: String?

    private var vaultFooter: String {
        if settings.audioCacheLimitMB == 0 {
            return "No limit. Offline Vault can keep growing until your storage is full."
        }
        return "Keeps downloaded audio on disk for instant seeking and replays."
    }

    var body: some View {
        @Bindable var settings = settings
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Downloads & Storage")
                    .type(.displayLarge)
                    .padding(.horizontal, pageGutter)
                    .padding(.top, 8)

                SettingsCardGroup(header: "DOWNLOADS") {
                    PickerRow(icon: "arrow.down.circle", title: "Download quality", selection: $settings.downloadQuality) {
                        ForEach([AudioQuality.high, .low]) { Text($0.rawValue).tag($0) }
                    }
                    SettingsDivider()
                    SettingsRowLabel(
                        icon: "internaldrive",
                        title: "Downloads",
                        value: ByteCountFormatter.string(fromByteCount: downloads.totalBytes, countStyle: .file),
                        showChevron: false
                    )
                    SettingsDivider()
                    Button { confirmDeleteDownloads = true } label: {
                        SettingsRowLabel(icon: "trash", title: "Delete all downloads", showChevron: false, destructive: true)
                    }
                    .buttonStyle(.plain)
                }

                SettingsCardGroup(header: "STORAGE & CACHE", footer: vaultFooter) {
                    PickerRow(icon: "cylinder", title: "Offline Vault limit", selection: $settings.audioCacheLimitMB) {
                        ForEach([200, 500, 1000, 2000, 5000, 10000, 0], id: \.self) { mb in
                            if mb == 0 {
                                Text("Unlimited").tag(mb)
                            } else {
                                Text(mb >= 1000 ? "\(mb / 1000) GB" : "\(mb) MB").tag(mb)
                            }
                        }
                    }
                    SettingsDivider()
                    Button { confirmClearVault = true } label: {
                        SettingsRowLabel(
                            icon: "arrow.clockwise",
                            title: "Clear Offline Vault",
                            subtitle: vaultStatus ?? "Frees space used by cached audio",
                            value: ByteCountFormatter.string(fromByteCount: Int64(cacheBytes), countStyle: .file),
                            showChevron: false
                        )
                    }
                    .buttonStyle(.plain)
                    SettingsDivider()
                    Button { clearImageCache() } label: {
                        SettingsRowLabel(
                            icon: "photo",
                            title: "Clear image cache",
                            subtitle: imageStatus ?? "Frees space used by album artwork",
                            showChevron: false
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.bottom, 24)
        }
        .background(Color.sonoraBackground)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { cacheBytes = player.streamCacheBytes }
        .confirmationDialog("Delete all downloaded songs?", isPresented: $confirmDeleteDownloads, titleVisibility: .visible) {
            Button("Delete All", role: .destructive) { downloads.deleteAll() }
        }
        .confirmationDialog(
            "Clear Offline Vault?",
            isPresented: $confirmClearVault,
            titleVisibility: .visible
        ) {
            Button("Clear Offline Vault", role: .destructive) { clearVault() }
        } message: {
            Text("All songs in Offline Vault will be deleted. They will stream again the next time you play them.")
        }
    }

    private func clearVault() {
        player.clearStreamCache()
        cacheBytes = player.streamCacheBytes
        vaultStatus = "Offline Vault cleared"
    }

    private func clearImageCache() {
        URLCache.shared.removeAllCachedResponses()
        imageStatus = "Image cache cleared"
    }
}

private struct LibrarySettingsView: View {
    @State private var importing = false
    @State private var showSpotifyImport = false
    @State private var showWebDAV = false
    @State private var webdavURL = WebDAV.savedURL
    @State private var webdavUser = WebDAV.savedUsername
    @State private var webdavPassword = ""
    private var local: LocalLibrary { LocalLibrary.shared }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Library")
                    .type(.displayLarge)
                    .padding(.horizontal, pageGutter)
                    .padding(.top, 8)

                SettingsCardGroup(header: "LOCAL MUSIC",
                                  footer: "MP3, AAC/M4A, ALAC, FLAC, WAV and AIFF.") {
                    Button { importing = true } label: {
                        SettingsRowLabel(
                            icon: "square.and.arrow.down",
                            title: "Import Audio Files…",
                            value: local.songs.isEmpty ? nil : "\(local.songs.count)",
                            showChevron: false
                        )
                    }
                    .buttonStyle(.plain)
                }

                SettingsCardGroup(header: "SPOTIFY",
                                  footer: "Copy a public Spotify playlist or album into YouTube Music or this \(DeviceName.short).") {
                    Button { showSpotifyImport = true } label: {
                        SettingsRowLabel(
                            icon: "square.and.arrow.down.on.square",
                            title: "Import from Spotify…",
                            showChevron: false
                        )
                    }
                    .buttonStyle(.plain)
                }
                .sheet(isPresented: $showSpotifyImport) { SpotifyImportSheet() }

                SettingsCardGroup(header: "NETWORK") {
                    Button { withAnimation { showWebDAV.toggle() } } label: {
                        SettingsRowLabel(
                            icon: "icloud",
                            title: "WebDAV",
                            value: WebDAV.savedURL.isEmpty ? "Not set" : "Configured",
                            showChevron: false
                        )
                    }
                    .buttonStyle(.plain)
                    if showWebDAV {
                        SettingsDivider()
                        VStack(spacing: 10) {
                            TextField("https://cloud.example.com/dav/Music", text: $webdavURL)
                                .textInputAutocapitalization(.never)
                                .keyboardType(.URL)
                                .autocorrectionDisabled()
                                .padding(10)
                                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                            TextField("Username", text: $webdavUser)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .padding(10)
                                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                            SecureField("Password (kept in Keychain)", text: $webdavPassword)
                                .padding(10)
                                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                            HStack {
                                Button("Save") {
                                    WebDAV.configure(url: webdavURL, username: webdavUser, password: webdavPassword)
                                    webdavPassword = ""
                                }
                                .font(.inter(14, .semibold))
                                .foregroundStyle(Color.onSonoraAccent)
                                .padding(.horizontal, 18)
                                .padding(.vertical, 8)
                                .background(Color.sonoraAccent, in: Capsule())
                                .disabled(webdavURL.isEmpty)
                                Spacer()
                            }
                        }
                        .padding(16)
                    }
                }
            }
            .padding(.bottom, 24)
        }
        .background(Color.sonoraBackground)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.audio], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { Task { await local.importFiles(urls) } }
        }
    }
}

private struct PrivacyDataSettingsView: View {
    @State private var exporting = false
    @State private var importingBackup = false
    @State private var confirmImport = false
    @State private var backupMessage: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Privacy & Data")
                    .type(.displayLarge)
                    .padding(.horizontal, pageGutter)
                    .padding(.top, 8)

                SettingsCardGroup(footer: backupMessage ?? "Likes, playlists, history and settings in one JSON file.") {
                    NavigationLink(value: Route.replay) {
                        SettingsRowLabel(icon: "chart.bar", title: "Replay")
                    }
                    .buttonStyle(.plain)
                    SettingsDivider()
                    Button { exporting = true } label: {
                        SettingsRowLabel(icon: "square.and.arrow.up", title: "Export data", showChevron: false)
                    }
                    .buttonStyle(.plain)
                    SettingsDivider()
                    Button { confirmImport = true } label: {
                        SettingsRowLabel(icon: "square.and.arrow.down", title: "Import data", showChevron: false)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.bottom, 24)
        }
        .background(Color.sonoraBackground)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Import backup data?", isPresented: $confirmImport, titleVisibility: .visible) {
            Button("Choose Backup File") { importingBackup = true }
        }
        .fileExporter(
            isPresented: $exporting,
            document: BackupDocument(backup: SonoraBackup.make()),
            contentType: .json,
            defaultFilename: "Ondelo Backup \(Date().formatted(.iso8601.year().month().day()))"
        ) { result in
            if case .success = result { backupMessage = "Backup saved." }
        }
        .fileImporter(isPresented: $importingBackup, allowedContentTypes: [.json]) { result in
            guard case .success(let url) = result else { return }
            do {
                try BackupDocument.read(url).restore()
                backupMessage = "Backup restored."
            } catch {
                backupMessage = "That file isn't an Ondelo backup."
            }
        }
    }
}

private struct AboutSettingsView: View {
    @Environment(AppSettings.self) private var settings

    private var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
    }

    var body: some View {
        @Bindable var settings = settings
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("About Ondelo")
                    .type(.displayLarge)
                    .padding(.horizontal, pageGutter)
                    .padding(.top, 8)

                SettingsCardGroup(header: "DIAGNOSTICS") {
                    SettingsToggleRow(icon: "gauge", title: "Show stats for nerds", isOn: $settings.showNerdStats)
                }

                SettingsCardGroup(header: "ABOUT",
                                  footer: "Ondelo is an independent, community-developed client and is not affiliated with YouTube, Google or Apple.") {
                    SettingsRowLabel(icon: "info.circle", title: "Ondelo \(version)",
                                     subtitle: "github.com/gamadev09/Ondelo · YouTube Music", showChevron: false)
                }
            }
            .padding(.bottom, 24)
        }
        .background(Color.sonoraBackground)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct PickerRow<Selection: Hashable, Content: View>: View {
    var icon: String
    var title: String
    @Binding var selection: Selection
    @ViewBuilder var content: () -> Content

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(.primary)
                .frame(width: 24, height: 24)
            Text(title).type(.bodyLarge)
            Spacer(minLength: 8)
            Picker(title, selection: $selection) { content() }
                .labelsHidden()
                .tint(Color.sonoraSecondary)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 52)
    }
}

// MARK: - Google Sign-In

/// Google sign-in in a web view; the session cookies are captured once the
/// browser lands back on music.youtube.com (Android `YtMusicLoginScreen`).
struct LoginView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AuthStore.self) private var auth

    var body: some View {
        NavigationStack {
            LoginWebView { cookies in
                Task {
                    await auth.signIn(cookies: cookies)
                    if auth.isSignedIn { dismiss() }
                }
            }
            .ignoresSafeArea(edges: .bottom)
            .navigationTitle("Sign in")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}

private struct LoginWebView: UIViewRepresentable {
    var onCookies: ([HTTPCookie]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onCookies: onCookies) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
        let url = URL(string: "https://accounts.google.com/ServiceLogin?ltmpl=music&service=youtube&passive=true&continue=https%3A%2F%2Fmusic.youtube.com%2F")!
        view.load(URLRequest(url: url))
        return view
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let onCookies: ([HTTPCookie]) -> Void
        private var delivered = false

        init(onCookies: @escaping ([HTTPCookie]) -> Void) { self.onCookies = onCookies }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            checkCookies(in: webView)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            checkCookies(in: webView)
        }

        private func checkCookies(in webView: WKWebView) {
            guard !delivered,
                  let host = webView.url?.host?.lowercased(),
                  host.hasSuffix("youtube.com") else { return }
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
                guard let self, !self.delivered else { return }
                let ytCookies = cookies.filter { $0.domain.lowercased().contains("youtube.com") }
                guard ytCookies.contains(where: { $0.name == "SAPISID" || $0.name == "__Secure-3PAPISID" }) else { return }
                self.delivered = true
                DispatchQueue.main.async { self.onCookies(ytCookies) }
            }
        }
    }
}

/// Turn lyrics providers on or off and set the order they're preferred in.
/// Opened from Now Playing's `LyricsOptionsSheet` (matching Android).
struct LyricsSourcesView: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        List {
            Section {
                ForEach(settings.lyricsProviders) { provider in
                    Toggle(isOn: Binding(
                        get: { !settings.disabledLyricsProviders.contains(provider.rawValue) },
                        set: { on in
                            if on { settings.disabledLyricsProviders.remove(provider.rawValue) }
                            else { settings.disabledLyricsProviders.insert(provider.rawValue) }
                        })) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(provider.rawValue)
                                if provider.wordSynced {
                                    Text("WORD").font(.caption2.weight(.bold)).padding(.horizontal, 5).padding(.vertical, 1)
                                        .background(Color.primary.opacity(0.14), in: Capsule())
                                        .foregroundStyle(Color.primary)
                                }
                            }
                            Text(provider.detail).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .onMove { settings.lyricsProviders.move(fromOffsets: $0, toOffset: $1) }
            } footer: {
                Text("Drag to reorder. Changes apply from the next song.")
            }
        }
        .navigationTitle("Lyrics Sources")
        .toolbar { EditButton() }
    }
}
