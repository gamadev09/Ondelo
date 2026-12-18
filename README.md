<div align="center">

<img src="Logo-no-bg.svg" alt="Ondelo Logo" width="96" height="96" />

# Ondelo

A minimalist, crash-free cross-platform music player powered by Kotlin Multiplatform and InnerTube.

**Version 1.0** · [Features](#features) · [Platforms](#platforms) · [Architecture](#architecture) · [Build & Run](#build--run)

</div>

---

## Features

- **Adaptive Visual Modes:** A **Full** experience featuring a dynamic, blurred ambient mesh background driven by album art, alongside a **Light** minimalist OLED interface designed to stay smooth on lower-end TVs.
- **Synchronized Three-Tier Lyrics:** Word-by-word synced playback supporting **Original**, **Romanization**, and **Translation** stacked cleanly with no overlapping controls—mirrored automatically from your phone or computer to every TV receiver.
- **Karaoke & Vocal Controls:** Built-in vocal separation and adjustable vocal level integrated directly into the lyric view.
- **High-Bitrate InnerTube Playback:** Self-contained InnerTube engine with automatic **Premium Quality** audio for YouTube Music Premium users (plus graceful free-tier fallback), alongside local library, WebDAV, and SMB playback.
- **Zero Plugin Bloat:** No unstable third-party plugin parsers or broken external scrapers—built to stay fast and crash-free out of the box.

---

## Platforms

| Platform | Module | Summary |
| :--- | :--- | :--- |
| **Android & Android Auto** | `app/` (`auto/`) | Native Jetpack Compose & Media3 phone client with Android Auto 4-tab browse/voice search, bit-perfect USB DAC output, offline downloads, Sing, AutoMix, and LAN TV casting. |
| **Desktop** | `ondelo-desktop/` | Windows, Linux & macOS Compose Desktop client powered by mpv & FFmpeg, with Windows SMTC, Linux MPRIS, Sing, and AirPlay/DLNA/Cast/TV casting. |
| **Android TV / Google TV** | `ondelo-tv/` | Ultra-lightweight native Compose cast receiver using `AudioTrack` PCM streaming, word-synced lyrics, and hardware-decoded animated covers. |
| **Samsung Tizen TV** | `ondelo-tizen/` | Preact/TypeScript LAN cast receiver with Web Audio PCM playback, 60 fps word-sweep lyrics, and adaptive Full/Light visual quality. |
| **LG webOS TV** | `ondelo-webos/` | Shares `ondelo-tizen/src` with an LG webOS Luna platform bridge and adaptive Full/Light visual quality (webOS 5/6 & webOS 22+). |
| **Wear OS** | `wearos/` | Companion watch remote with OLED ambient mode, queue, output switcher, and watch-speaker playback. |
| **iOS, CarPlay & macOS** | `iOS/`, `macOS/` | Native Swift / SwiftUI Apple clients with native `CarPlay` (`iOS/Ondelo/CarPlay/`) and `WatchConnectivity`. |
| **Apple Watch** | `watchOS/` | Minimalist OLED watchOS companion app synced with Ondelo for iOS over `WCSession`. |

---

## Architecture

```text
ondelo/
├── shared/          # Kotlin Multiplatform core (InnerTube, stream resolution, lyrics & translation, AutoMix)
├── sharedUi/        # Shared Compose UI (Now Playing, word-synced lyrics, artwork backdrops)
├── app/             # Android phone app (Jetpack Compose, Media3, C++/JNI)
├── ondelo-desktop/  # Desktop app for Windows, Linux & macOS (Compose Desktop, mpv, FFmpeg)
├── ondelo-tv/       # Lightweight Android TV / Google TV cast receiver
├── ondelo-tizen/    # Samsung Tizen OS TV cast receiver (Preact, Vite, TypeScript)
├── ondelo-webos/    # LG webOS TV cast receiver (Vite wrapper over ondelo-tizen/src)
├── wearos/          # Wear OS companion app
├── iOS/             # Native iOS app + Apple CarPlay (iOS/Ondelo/CarPlay/)
├── watchOS/         # Apple Watch companion app (SwiftUI, WatchConnectivity)
├── macOS/           # Native macOS app (Swift, SwiftUI)
└── native/          # C++ audio/DSP analyzers and portable Rust core
```

---

## Build & Run

### Android, Android TV, Wear OS & Desktop (Gradle / JDK 21)
```bash
# Desktop (Windows / Linux / macOS)
./gradlew :ondelo-desktop:run

# Android phone debug APK
./gradlew :app:assembleProdDebug

# Android TV receiver APK
./gradlew :ondelo-tv:assembleDebug

# Wear OS companion APK
./gradlew :wearos:assembleProdDebug
```

### Samsung Tizen TV (`ondelo-tizen/`)
```bash
cd ondelo-tizen
pnpm install
pnpm build
# Package & sign with Tizen Studio CLI:
tizen package -t wgt -s <profile> -- dist
```

### LG webOS TV (`ondelo-webos/`)
```bash
cd ondelo-webos
pnpm install
pnpm build    # Open dist/ directly in webOS TV Simulator
pnpm package  # Build .ipk via ares-package dist -o .
```

---

## License

Ondelo is a fork of **BitChord** and is free software licensed under the **GNU General Public License v3.0 (GPLv3)**. See [LICENSE](LICENSE) for full terms.
