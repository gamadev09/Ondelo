import Foundation
import Observation
import SwiftUI

enum AudioQuality: String, CaseIterable, Identifiable, Codable {
    case lossless = "Lossless"
    case high = "High"
    case low = "Data saver"
    var id: String { rawValue }
}

enum ThemeMode: String, CaseIterable, Identifiable {
    case system = "System", dark = "Dark", light = "Light"
    var id: String { rawValue }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .dark: return .dark
        case .light: return .light
        }
    }
}

/// User preferences, persisted in `UserDefaults`. Mirrors the subset of the
/// Android `AppSettings` that phase 1 implements.
@Observable
final class AppSettings {
    static let shared = AppSettings()

    private let defaults = UserDefaults.standard

    var streamQualityWifi: AudioQuality { didSet { save(streamQualityWifi.rawValue, "streamQualityWifi") } }
    var streamQualityCellular: AudioQuality { didSet { save(streamQualityCellular.rawValue, "streamQualityCellular") } }
    var downloadQuality: AudioQuality { didSet { save(downloadQuality.rawValue, "downloadQuality") } }
    var theme: ThemeMode { didSet { save(theme.rawValue, "theme") } }
    var autoplay: Bool { didSet { save(autoplay, "autoplay") } }
    var normalizeLoudness: Bool { didSet { save(normalizeLoudness, "normalizeLoudness") } }
    var keepHistory: Bool { didSet { save(keepHistory, "keepHistory") } }
    var saveSearchHistory: Bool { didSet { save(saveSearchHistory, "saveSearchHistory") } }
    var lyricsProviders: [LyricsProvider] {
        didSet { save(lyricsProviders.map(\.rawValue), "lyricsProviders") }
    }
    var lyricsTextSize: Double { didSet { save(lyricsTextSize, "lyricsTextSize") } }
    /// Providers switched off in Settings (by raw value).
    var disabledLyricsProviders: Set<String> {
        didSet { save(Array(disabledLyricsProviders), "disabledLyricsProviders") }
    }
    /// Try word-by-word sources before line-synced ones, whatever their order.
    var preferWordSync: Bool { didSet { save(preferWordSync, "preferWordSync") } }
    var lyricsMode: String { didSet { save(lyricsMode, "lyricsMode") } }
    var showRomanization: Bool { didSet { save(showRomanization, "showRomanization") } }
    var showTranslation: Bool { didSet { save(showTranslation, "showTranslation") } }
    var translationLanguage: String { didSet { save(translationLanguage, "translationLanguage") } }
    /// Per-track nudges to lyric timing, in milliseconds (positive = later).
    var lyricsOffsets: [String: Int] { didSet { save(lyricsOffsets, "lyricsOffsets") } }

    // Audio engine (phase 4)
    /// Seconds of overlap between tracks; 0 is a gapless join.
    var crossfadeSeconds: Double { didSet { save(crossfadeSeconds, "crossfadeSeconds") } }
    /// Fades from the last audible moment into the next song's first, skipping dead air.
    var autoMix: Bool { didSet { save(autoMix, "autoMix") } }
    var skipSilence: Bool { didSet { save(skipSilence, "skipSilence") } }
    var equalizerEnabled: Bool { didSet { save(equalizerEnabled, "equalizerEnabled") } }
    var equalizerBands: [Double] { didSet { save(equalizerBands, "equalizerBands") } }
    var equalizerPreamp: Double { didSet { save(equalizerPreamp, "equalizerPreamp") } }
    var balance: Double { didSet { save(balance, "balance") } }
    /// Streamed songs kept on disk for instant replays, in megabytes.
    var audioCacheLimitMB: Int { didSet { save(audioCacheLimitMB, "audioCacheLimitMB") } }
    /// Play a 320 kbps JioSaavn copy of a YouTube song when an exact match exists.
    /// Plays a source's Dolby Atmos mix where it has one.
    var dolbyAtmos: Bool { didSet { save(dolbyAtmos, "dolbyAtmos") } }
    var preferHigherQuality: Bool { didSet { save(preferHigherQuality, "preferHigherQuality") } }
    /// Tint Now Playing with a colour from the artwork.
    var accentFromArtwork: Bool { didSet { save(accentFromArtwork, "accentFromArtwork") } }
    /// Slowly moving colour behind Now Playing instead of the still blur.
    var animatedBackground: Bool { didSet { save(animatedBackground, "animatedBackground") } }
    /// Plays animated Apple Music cover art on albums, artists, and Now Playing.
    var animatedCanvas: Bool { didSet { save(animatedCanvas, "animatedCanvas") } }
    /// Reduces non-essential motion across the interface.
    var reduceAnimation: Bool { didSet { save(reduceAnimation, "reduceAnimation") } }

    var enabledLyricsProviders: [LyricsProvider] {
        lyricsProviders.filter { !disabledLyricsProviders.contains($0.rawValue) }
    }
    var sleepTimerFadeOut: Bool { didSet { save(sleepTimerFadeOut, "sleepTimerFadeOut") } }
    var showNerdStats: Bool { didSet { save(showNerdStats, "showNerdStats") } }
    var offlineMode: Bool { didSet { save(offlineMode, "offlineMode") } }
    /// The name friends see in Listen Together; asked for during onboarding.
    var displayName: String { didSet { save(displayName, "displayName") } }
    var onboardingDone: Bool { didSet { save(onboardingDone, "onboardingDone") } }

    private init() {
        func string(_ key: String) -> String? { UserDefaults.standard.string(forKey: key) }
        func number(_ key: String, _ fallback: Double) -> Double {
            // double(forKey:) also parses strings from launch arguments.
            UserDefaults.standard.object(forKey: key) == nil ? fallback : UserDefaults.standard.double(forKey: key)
        }
        func bool(_ key: String, _ fallback: Bool) -> Bool {
            // bool(forKey:) also reads "YES"/"NO" strings from launch arguments.
            UserDefaults.standard.object(forKey: key) == nil ? fallback : UserDefaults.standard.bool(forKey: key)
        }
        streamQualityWifi = string("streamQualityWifi").flatMap(AudioQuality.init) ?? .lossless
        streamQualityCellular = string("streamQualityCellular").flatMap(AudioQuality.init) ?? .high
        downloadQuality = string("downloadQuality").flatMap(AudioQuality.init) ?? .high
        theme = string("theme").flatMap(ThemeMode.init) ?? .system
        autoplay = bool("autoplay", true)
        normalizeLoudness = bool("normalizeLoudness", true)
        keepHistory = bool("keepHistory", true)
        saveSearchHistory = bool("saveSearchHistory", true)
        let savedProviders = (UserDefaults.standard.stringArray(forKey: "lyricsProviders") ?? [])
            .compactMap(LyricsProvider.init)
        // Keep the saved order; providers added since (phase 3) join where the default puts them.
        let newcomers = LyricsProvider.allCases.filter { !savedProviders.contains($0) }
        // A saved order that is just the old default was never chosen by anyone: it moves to the
        // new default, which puts Unison and BetterLyrics first. An order someone arranged stays.
        let oldDefault: [LyricsProvider] = [.lrcRed, .betterLyrics, .lyricsPlus, .unison, .youtube, .kugou, .lrclib]
        lyricsProviders = savedProviders.count <= 2 || savedProviders == oldDefault
            ? LyricsProvider.allCases : savedProviders + newcomers
        lyricsTextSize = number("lyricsTextSize", 34)
        disabledLyricsProviders = Set(UserDefaults.standard.stringArray(forKey: "disabledLyricsProviders") ?? [])
        preferWordSync = bool("preferWordSync", true)
        let savedLyricsMode = string("lyricsMode") ?? LyricsTranslation.Mode.original.rawValue
        lyricsMode = savedLyricsMode
        showRomanization = defaults.object(forKey: "showRomanization") != nil
            ? defaults.bool(forKey: "showRomanization")
            : (savedLyricsMode == LyricsTranslation.Mode.romanized.rawValue)
        showTranslation = defaults.object(forKey: "showTranslation") != nil
            ? defaults.bool(forKey: "showTranslation")
            : (savedLyricsMode == LyricsTranslation.Mode.translated.rawValue)
        translationLanguage = string("translationLanguage") ?? TranslationLanguages.deviceDefault
        lyricsOffsets = UserDefaults.standard.dictionary(forKey: "lyricsOffsets") as? [String: Int] ?? [:]
        crossfadeSeconds = number("crossfadeSeconds", 0)
        autoMix = bool("autoMix", false)
        skipSilence = bool("skipSilence", false)
        equalizerEnabled = bool("equalizerEnabled", false)
        let bands = UserDefaults.standard.array(forKey: "equalizerBands") as? [Double] ?? []
        equalizerBands = bands.count == 7 ? bands : Array(repeating: 0, count: 7)
        equalizerPreamp = number("equalizerPreamp", 0)
        balance = number("balance", 0)
        audioCacheLimitMB = Int(number("audioCacheLimitMB", 500))
        dolbyAtmos = bool("dolbyAtmos", true)
        preferHigherQuality = bool("preferHigherQuality", false)
        accentFromArtwork = bool("accentFromArtwork", true)
        animatedBackground = bool("animatedBackground", false)
        animatedCanvas = bool("animatedCanvas", true)
        reduceAnimation = bool("reduceAnimation", false)
        sleepTimerFadeOut = bool("sleepTimerFadeOut", true)
        showNerdStats = bool("showNerdStats", false)
        offlineMode = bool("offlineMode", false)
        displayName = string("displayName") ?? ""
        onboardingDone = bool("onboardingDone", false)
    }

    private func save(_ value: Any, _ key: String) { defaults.set(value, forKey: key) }
}

/// Android's `EqualizerPreset`, 7 bands from 60 Hz to 14 kHz in dB.
enum EqualizerPreset: String, CaseIterable, Identifiable {
    case flat = "Flat", acoustic = "Acoustic", bassBoost = "Bass Boost", bassCut = "Bass Cut", vocal = "Vocal"
    case trebleBoost = "Treble Boost", trebleCut = "Treble Cut", loudness = "Loudness", spokenWord = "Spoken Word"
    case electronic = "Electronic", rock = "Rock", hipHop = "Hip-Hop", jazz = "Jazz", classical = "Classical"
    case smallSpeakers = "Small Speakers", lateNight = "Late Night"

    var id: String { rawValue }

    var bands: [Double] {
        switch self {
        case .flat: return [0, 0, 0, 0, 0, 0, 0]
        case .acoustic: return [3, 1.5, 0, 1.5, 2.5, 2, 1]
        case .bassBoost: return [6, 4, 1.5, 0, 0, 0, 0]
        case .bassCut: return [-6, -4, -1.5, 0, 0, 0, 0]
        case .vocal: return [-3, -1.5, 1, 3.5, 3, 1, -1]
        case .trebleBoost: return [0, 0, 0, 0, 1.5, 3.5, 5]
        case .trebleCut: return [0, 0, 0, 0, -1.5, -3.5, -5]
        case .loudness: return [6, 3.5, 0, -1.5, -1, 2, 5]
        case .spokenWord: return [-5, -2.5, 1.5, 4, 3.5, 1.5, -2]
        case .electronic: return [5, 3, -1, 0, 1, 3, 4]
        case .rock: return [4, 2.5, -1, -1.5, 1, 3, 3.5]
        case .hipHop: return [6, 4, 0.5, -1, 0.5, 2, 2.5]
        case .jazz: return [3, 1.5, 0, 1, 1.5, 2, 2.5]
        case .classical: return [3, 2, 0, 0, 1, 2.5, 3]
        case .smallSpeakers: return [5, 4, 2, 0.5, 0, -1, -2]
        case .lateNight: return [3, 1, 0, 1.5, 1, -1, -3]
        }
    }

    /// The preset these bands match, if any.
    static func matching(_ bands: [Double]) -> EqualizerPreset? {
        allCases.first { preset in zip(preset.bands, bands).allSatisfy { abs($0 - $1) < 0.05 } }
    }
}
