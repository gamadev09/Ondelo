import SwiftUI
import WebKit

struct SettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(AuthStore.self) private var auth
    @State private var showLogin = false
    @State private var confirmSignOut = false

    var body: some View {
        @Bindable var settings = settings
        Form {
            Section {
                if auth.isSignedIn {
                    HStack(spacing: 12) {
                        ArtworkView(url: Artwork.url(auth.account?.avatarUrl, size: 120), circle: true)
                            .frame(width: 44, height: 44)
                        VStack(alignment: .leading) {
                            Text(auth.account?.name ?? "Signed in")
                            if let handle = auth.account?.handle {
                                Text(handle).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Button {
                        Task { await auth.syncLibrary() }
                    } label: {
                        HStack {
                            Label("Sync Likes Now", systemImage: "arrow.triangle.2.circlepath")
                            Spacer()
                            if auth.isSyncing {
                                ProgressView()
                            } else if let error = auth.syncError {
                                Text(error).font(.caption).foregroundStyle(.red).lineLimit(1)
                            } else if let last = auth.lastSync {
                                Text(last.formatted(.relative(presentation: .named))).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .disabled(auth.isSyncing)
                    Button("Sign Out", role: .destructive) { confirmSignOut = true }
                } else {
                    Button { showLogin = true } label: {
                        Label("Sign in to YouTube Music", systemImage: "person.crop.circle.badge.plus")
                    }
                }
            } header: {
                Text("Account")
            }

            Section("Music & Playback") {
                NavigationLink(value: Route.sources) {
                    Label("Sources", systemImage: "externaldrive")
                }
                NavigationLink {
                    AudioPlaybackSettingsView()
                } label: {
                    Label("Audio & Playback", systemImage: "waveform")
                }
                NavigationLink {
                    LyricsSettingsView()
                } label: {
                    Label("Lyrics", systemImage: "quote.bubble")
                }
            }

            Section("Appearance") {
                Picker("Theme", selection: $settings.theme) {
                    ForEach(ThemeMode.allCases) { Text($0.rawValue).tag($0) }
                }
                Toggle("Colours from artwork", isOn: $settings.accentFromArtwork)
                Toggle("Animated Now Playing background", isOn: $settings.animatedBackground)
                Toggle("Stats for nerds", isOn: $settings.showNerdStats)
            }

            #if os(macOS)
            MacSettingsSection()
            #endif

            Section("Integrations") {
                NavigationLink(value: Route.integrations) {
                    Label("Scrobbling, Import & Backup", systemImage: "link")
                }
            }

            Section("Data & About") {
                NavigationLink {
                    StorageSettingsView()
                } label: {
                    Label("Storage & Downloads", systemImage: "internaldrive")
                }
                NavigationLink {
                    PrivacySettingsView()
                } label: {
                    Label("Privacy & History", systemImage: "hand.raised")
                }
                LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0")
                Text("Sonora is an independent, community-developed client and is not affiliated with YouTube, Google or Apple.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Settings")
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
        Form {
            Section {
                Picker(DeviceName.streamingLabel, selection: $settings.streamQualityWifi) {
                    ForEach(AudioQuality.allCases) { Text($0.rawValue).tag($0) }
                }
                #if os(iOS)
                Picker("Cellular streaming", selection: $settings.streamQualityCellular) {
                    ForEach(AudioQuality.allCases) { Text($0.rawValue).tag($0) }
                }
                #endif
                Toggle("Dolby Atmos", isOn: $settings.dolbyAtmos)
                Picker("Downloads", selection: $settings.downloadQuality) {
                    ForEach([AudioQuality.high, .low]) { Text($0.rawValue).tag($0) }
                }
                Toggle("Normalize volume", isOn: $settings.normalizeLoudness)
            } header: {
                Text("Audio quality")
            } footer: {
                Text("Lossless and Dolby Atmos come from the addons in Sources, when one has the same recording; other songs play in High. High streams AAC at about 128 kbps; Data saver at about 48 kbps. The equalizer, crossfade and Sing don't apply to Dolby Atmos.")
            }

            Section("Playback") {
                Toggle("Autoplay similar songs", isOn: $settings.autoplay)
                Toggle("Fade out on sleep timer", isOn: $settings.sleepTimerFadeOut)
                Toggle("Offline mode", isOn: $settings.offlineMode)
            }

            PlaybackEngineSection()
        }
        .navigationTitle("Audio & Playback")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct LyricsSettingsView: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        Form {
            Section {
                NavigationLink("Lyrics Sources") { LyricsSourcesView() }
                Toggle("Prefer word-by-word lyrics", isOn: $settings.preferWordSync)
                Picker("Translate to", selection: $settings.translationLanguage) {
                    ForEach(TranslationLanguages.all, id: \.code) { Text($0.name).tag($0.code) }
                }
                VStack(alignment: .leading) {
                    Text("Text size: \(Int(settings.lyricsTextSize)) pt")
                    Slider(value: $settings.lyricsTextSize, in: 18...40, step: 1)
                }
            } footer: {
                Text("Every source is asked at once; word-by-word answers win when you prefer them, then your order decides.")
            }
        }
        .navigationTitle("Lyrics")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct StorageSettingsView: View {
    @Environment(DownloadManager.self) private var downloads
    @State private var confirmDeleteDownloads = false
    @State private var cacheCleared = false

    var body: some View {
        Form {
            Section("Storage") {
                LabeledContent("Downloads",
                               value: ByteCountFormatter.string(fromByteCount: downloads.totalBytes, countStyle: .file))
                Button(cacheCleared ? "Cache cleared" : "Clear stream cache") { clearCache() }
                    .disabled(cacheCleared)
                Button("Delete all downloads", role: .destructive) { confirmDeleteDownloads = true }
            }
        }
        .navigationTitle("Storage & Downloads")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Delete all downloaded songs?", isPresented: $confirmDeleteDownloads, titleVisibility: .visible) {
            Button("Delete All", role: .destructive) { downloads.deleteAll() }
        }
    }

    private func clearCache() {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("stream")
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        URLCache.shared.removeAllCachedResponses()
        cacheCleared = true
    }
}

private struct PrivacySettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(LibraryStore.self) private var library

    var body: some View {
        @Bindable var settings = settings
        Form {
            Section("History") {
                Toggle("Keep listening history", isOn: $settings.keepHistory)
                Toggle("Save search history", isOn: $settings.saveSearchHistory)
            }
            Section {
                Button("Clear listening history", role: .destructive) { library.clearHistory() }
                Button("Clear search history", role: .destructive) { library.clearSearches() }
            }
        }
        .navigationTitle("Privacy & History")
        .navigationBarTitleDisplayMode(.inline)
    }
}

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
        #if os(macOS)
        view.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
        #else
        // Standard Mobile Safari UA avoids Google's "This browser or app may not be secure" block.
        view.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
        #endif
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
                                        .background(Color.sonoraAccent.opacity(0.18), in: Capsule())
                                        .foregroundStyle(Color.sonoraAccent)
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
