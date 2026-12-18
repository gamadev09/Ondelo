# Sonora for macOS

A native SwiftUI Mac app, one universal binary for Apple Silicon (`arm64`) and
Intel (`x86_64`), macOS 14 or later. No `mpv`, `ffmpeg`, Java or Rosetta, and no
third-party dependencies. It replaces the Mac build of the Kotlin app in
`sonora-desktop/`, which stays for Windows and Linux.

## Build & run

Requirements: Xcode 26.

```sh
open macOS/Sonora.xcodeproj
```

Debug builds only the Mac's own architecture; Release builds both:

```sh
xcodebuild -project macOS/Sonora.xcodeproj -scheme Sonora -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath /tmp/sonora-mac build
lipo -archs /tmp/sonora-mac/Build/Products/Release/Sonora.app/Contents/MacOS/Sonora
```

To make a `.dmg`, run `macOS/release.sh`; it lands in `macOS/build/`. Without a
Developer ID it's signed ad hoc, so other Macs block it until it's allowed in
System Settings › Privacy & Security. The script's header shows how to sign and
notarize with a paid Apple Developer account.

Debug builds take launch arguments that drive the app and save a picture of its
window, for checking changes without clicking around: see `App/DebugLaunch.swift`.

## Layout

| Folder | What it holds |
|---|---|
| `Sonora/App/` | Entry point, navigation history, menus and shortcuts, Dock menu |
| `Sonora/UI/` | Window, sidebar, player bar, drawer, full and mini players, wide headers |
| `Sonora/Cast/` | Chromecast, DLNA, finding them, and the HTTP server that lends them songs |
| `Sonora/Platform/` | macOS stand-ins for UIKit names, output devices, watched folders |
| `../iOS/Sonora/UI` | Screens shared with iOS, except `NowPlayingView.swift` and `Shell.swift` |
| `../iOS/Sonora/Core`, `Playback`, `Design`, `Fonts`, `Models`, `../iOS/Shared` | Shared with the iOS app, compiled into both |

All of these are synchronized folders: new files join the target by themselves.
Anything added to a shared folder must build on both platforms; put iOS-only
code behind `#if os(iOS)`. To keep a shared screen out of the Mac app, add it to
the "Phone-only screens" exception set in the project.

The app is sandboxed, so its library, downloads and caches live in
`~/Library/Containers/com.music.sonora.mac/`.

## Shortcuts

Space play/pause · ⌘← ⌘→ previous/next · ⌥⌘← ⌥⌘→ 10 seconds · ⌘↑ ⌘↓ volume ·
⌘F or ⌘K search · ⌘1–3 pages · ⌘[ ⌘] back/forward · ⌘L lyrics · ⌘U queue ·
⇧⌘N Now Playing · ⇧⌘M mini player · ⇧⌘L like · ⌘R reload · ⌘, settings

## Status

All seven phases of the port are written. What differs from the Kotlin app:

- **AutoMix** matches tempo and beats and swaps the bass, but is a new, simpler
  design (`Playback/BeatAnalyzer.swift`, `AudioEngine.mix`). The Kotlin planner's
  loops, phrase and vocal-clash logic aren't ported. Songs without a steady beat
  get a plain fade.
- **AirPlay** goes through the system's sound output, not a built-in sender.
- **Network speakers** play the song file themselves, so the equalizer, Sing and
  AutoMix don't apply there.

Not yet tried on real hardware: Apple silicon, Chromecast and DLNA devices
(tested against fake ones), switching between two outputs, and a finished Google
sign-in. Not done: Developer ID signing and notarization.

## Lossless, Atmos and artist videos (shared with iOS)

- With streaming quality on **Lossless**, a YouTube song starts at once and changes over to the same recording from an addon when it has been fetched (`PlayerController.upgradeCurrent`, `RecordingMatch`). Upcoming songs are fetched that way to begin with.
- The badge comes from the file itself (`AudioFormatInfo`). Dolby Atmos plays through `AVPlayer`, so the equalizer, crossfade and Sing don't apply to it.
- Unlike Android, an addon's `checkValidLossless` is ignored, so addons play on any output. Not ported: Android's addon authentication (`bitchordAuth`) and bit-perfect output.
- Artist pages use Apple Music's photo, logo and looping video where there are any (`ArtistArtService`).
