<div align="center">

<img src="Logo-no-bg.svg" alt="Ondelo Logo" width="96" height="96" />

# Ondelo

A minimalist, fast, cross-platform music player powered by Kotlin Multiplatform and InnerTube.

**Version 1.0** · [Features](#features) · [Platforms](#platforms) · [Architecture](#architecture) · [Build & Run](#build--run)

</div>

---

## Features

- **Living Ambient Mesh Backdrop & Animated Artwork:** Zero-blur GPU radial mesh gradient that smoothly tracks both static and live animated album artwork colors in real time, preserving true dark-cover depth with liquid frame-clock transitions.
- **60+ FPS Word-by-Word Lyrics:** Synchronized three-tier lyrics (**Original**, **Romanization**, and **Translation**) with syllable-level sweep, word lift, bloom, and clean parallel lyric lookup—automatically mirrored to TV cast receivers.
- **Low-Resource Prism Sidebar & Frosted Glass UI (Desktop):** Floating obsidian sidebar with a live **Prism Hairline** right border that reflects the colors of adjacent scrolling cards (zero Gaussian blur shaders), paired with instant single-frame frosted context menus and smooth inertial mouse-wheel scrolling.
- **Instant-Start High-Bitrate Playback:** Self-contained InnerTube & InnerTubeX engine with prewarmed disk cipher cache, local stream proxy, persistent mpv IPC, automatic **Premium Quality** audio (with graceful free-tier fallback), **Offline Vault**, local files, WebDAV, and SMB playback.
- **Karaoke (Sing) & AutoMix:** Built-in vocal separation with adjustable vocal level right inside the lyrics panel, plus AutoMix transitions and Repeat/Shuffle/Autoplay controls.
- **Custom Windows Installer & Unified Dev CLI:** Personalized Rust + WebView2 white-accent Windows installer (`ondelo-desktop/installer-win/`) and an all-in-one build/release script (`ondelo.bat`).
- **Adaptive TV Visual Modes:** Full ambient experience alongside a lightweight OLED mode engineered to stay smooth on lower-end TVs.

---

## Platforms

| Platform | Module | Summary |
| :--- | :--- | :--- |
| **Android & Android Auto** | `app/` | Native Jetpack Compose & Media3 phone client with Android Auto browse/voice search, bit-perfect USB DAC output, offline downloads, Sing, AutoMix, and LAN TV casting. |
| **Desktop (Windows, Linux, macOS)** | `ondelo-desktop/` | Compose Desktop client powered by mpv & FFmpeg, featuring the Living Mesh backdrop, Prism Hairline sidebar, smooth inertial scrolling, Offline Vault, Windows SMTC, Linux MPRIS, Sing, AirPlay/DLNA/Cast/TV casting, and a custom Rust + WebView2 Windows installer. |
| **Android TV / Google TV** | `ondelo-tv/` | Lightweight native Compose cast receiver using `AudioTrack` PCM streaming, word-synced lyrics, and hardware-decoded animated covers. |
| **Samsung Tizen TV** | `ondelo-tizen/` | Preact/TypeScript LAN cast receiver with Web Audio PCM playback, 60 fps word-sweep lyrics, and adaptive Full/Light visual quality. |
| **LG webOS TV** | `ondelo-webos/` | Shares `ondelo-tizen/src` with an LG webOS Luna platform bridge and adaptive Full/Light visual quality (webOS 5/6 & webOS 22+). |
| **iOS & CarPlay** | `iOS/` | Native Swift / SwiftUI iOS client with native `CarPlay` support (`iOS/Ondelo/CarPlay/`). |
| **macOS** | `macOS/` | Personalized macOS DMG assets (`macOS/dmg-design/`) and macOS/Unix dev & release CLI (`macOS/release.sh`) packaging the Kotlin Compose Desktop app. |
| **PlayStation 3** | `ps3/` | Experimental PS3 homebrew client/receiver (`Ondelo-ps3.pkg`). |

---

## Architecture

```text
ondelo/
├── shared/          # Kotlin Multiplatform core (InnerTube/InnerTubeX, stream resolution, lyrics & translation, AutoMix)
├── sharedUi/        # Shared Compose UI (Now Playing, 60 fps word-synced lyrics, artwork backdrops)
├── app/             # Android phone & Android Auto app (Jetpack Compose, Media3, C++/JNI)
├── ondelo-desktop/  # Desktop app for Windows, Linux & macOS (Compose Desktop, mpv, FFmpeg, Rust Windows installer)
├── ondelo-tv/       # Lightweight Android TV / Google TV cast receiver
├── ondelo-tizen/    # Samsung Tizen OS TV cast receiver (Preact, Vite, TypeScript)
├── ondelo-webos/    # LG webOS TV cast receiver (Vite wrapper over ondelo-tizen/src)
├── iOS/             # Native iOS app + Apple CarPlay (Swift, SwiftUI)
├── macOS/           # Personalized macOS DMG assets (dmg-design/) & macOS/Unix dev/release CLI (release.sh)
├── ps3/             # PlayStation 3 client/receiver
├── native/          # C++ audio/DSP analyzers and portable Rust core
└── ondelo.bat       # Windows dev & multi-platform release CLI
```

---

## Build & Run

### Quick Windows CLI (`ondelo.bat`)
```bat
ondelo.bat run-desktop   :: Launch Ondelo Desktop
ondelo.bat desktop       :: Compile Desktop Kotlin
ondelo.bat windows       :: Build & package release-out\Ondelo-windows.exe
ondelo.bat apk           :: Build release-out\Ondelo-android.apk
ondelo.bat all           :: Run SharedUI, Desktop & Android compile + test checks
```

### Android, Android TV & Desktop (Gradle / JDK 21)
```bash
# Desktop (Windows / Linux / macOS)
./gradlew :ondelo-desktop:run

# Android phone debug APK
./gradlew :app:assembleProdDebug

# Android TV receiver APK
./gradlew :ondelo-tv:assembleDebug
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
