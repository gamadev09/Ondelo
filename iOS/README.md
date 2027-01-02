# Sonora for iOS

A native SwiftUI port of the Android app (`app/`). No third-party dependencies:
networking, parsing, playback and storage are all built on Apple frameworks.

## Build & run

Requirements: Xcode 16 or later (built and tested with Xcode 26.5), iOS 17+.

```sh
open iOS/Sonora.xcodeproj
```

Pick the **Sonora** scheme, a simulator or your iPhone, and run. For a device,
set your team under *Signing & Capabilities* first, for both the **Sonora** and
**SonoraWidgets** targets (the project ships with none). Both use the App Group
`group.com.music.gamadev09.ondelo` (see `Sonora.entitlements` and
`SonoraWidgets.entitlements`); with your team set, Xcode registers it. If you
change the bundle ID, change the group in both entitlement files and in
`Shared/NowPlayingSnapshot.swift`. Without the group the app still runs, but the
widget stays on "Nothing playing".

From the command line:

```sh
xcodebuild -project iOS/Sonora.xcodeproj -scheme Sonora \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

The project uses Xcode's synchronized folders: any file added under `Sonora/`
is part of the app automatically, `SonoraWidgets/` belongs to the widget
extension, and `Shared/` belongs to both. No `.pbxproj` edits are needed.

## Layout

| Folder | What it holds | Android counterpart |
|---|---|---|
| `Sonora/Core/InnerTube.swift` | YouTube Music `youtubei/v1` client, SAPISIDHASH signing | `shared/.../innertube/Innertube.kt` |
| `Sonora/Core/InnerTubeParser.swift` | Response → model parsing | `InnertubeParser.kt` |
| `Sonora/Core/StreamResolver.swift` | Stream URL resolution, chunked fetching | `StreamResolver.kt`, `PlayerClient.kt` |
| `Sonora/Core/MusicRepository.swift` | Catalogue façade used by screens | `YtMusicRepository.kt` |
| `Sonora/Core/LyricsRepository.swift` | LRCLIB + YouTube Music (timed) lyrics | `shared/.../lyrics/` |
| `Sonora/Core/LibraryStore.swift` | Likes, local playlists, history, search history | Room/DataStore stores |
| `Sonora/Core/DownloadManager.swift` | Offline downloads | `download/` |
| `Sonora/Core/AuthStore.swift` | Google sign-in cookie in the Keychain | `auth/` |
| `Sonora/Core/Lyrics/`, `Sonora/Core/Chords/` | Lyrics providers, parsers, translation; chord detection | `shared/.../lyrics/`, `ChordAnalyzer.kt` |
| `Sonora/Core/Sources/SourceRegistry.swift` | On-device files, WebDAV, JioSaavn, addons | `data/sources/` |
| `Sonora/Core/Integrations/` | Last.fm/ListenBrainz, Spotify import, backup, Listen Together | `integrations/`, `listentogether/` |
| `Sonora/Playback/AudioEngine.swift` | Two-deck AVAudioEngine: gapless, crossfade, EQ, speed | `playback/` (ExoPlayer audio processors) |
| `Sonora/Playback/PlayerController.swift` | Queue, source choice, prefetch, remote commands, sleep timer | `playback/PlaybackService.kt`, `QueueCoordinator.kt` |
| `Shared/`, `SonoraWidgets/` | Now Playing widget and its App Intents | `widget/` |
| `Sonora/UI/` | SwiftUI screens | `ui/`, `sharedUi/` |

## How streams are resolved

Android uses InnerTubeX, NewPipe and PO tokens, none of which run on iOS.
Measured against googlevideo in December 2026:

- **VISIONOS client.** Returns an HLS manifest for every track. Its audio-only
  renditions (itag 233 at about 48 kbps, 234 at about 128 kbps AAC) play
  natively in AVPlayer. It also returns direct m4a URLs that serve every byte
  range without a PO token. This is the primary client for streaming and downloads.
- **IOS client.** Returns HLS for music videos only, never for catalogue tracks.
  Used as the second fallback.
- **ANDROID_VR client.** Serves about 1 MB and then refuses with 403, which is
  where PO tokens are enforced. Used only as a last resort.

googlevideo throttles one long read to roughly real time. Downloads therefore
fetch 512 KB ranges four at a time: a 6 MB song takes about a second.

## Debug launch arguments (Debug builds only)

```sh
xcrun simctl launch booted com.music.gamadev09.ondelo -SonoraDebugPlay "song name" [-SonoraDebugPane lyrics|queue] [-SonoraDebugDownload YES]
xcrun simctl launch booted com.music.gamadev09.ondelo -SonoraDebugURL "ondelo://search?q=daft%20punk"
```

## Deep links

`sonora://play/<videoId>`, `sonora://playlist/<id>`, `sonora://browse/<browseId>`,
`sonora://search?q=…`, `sonora://tab/<home|explore|library|search>`,
`sonora://settings`, `sonora://nowplaying`, `sonora://replay`,
`sonora://equalizer`, `sonora://sources`, `sonora://integrations`,
`sonora://party/<code>` (joins a Listen Together party).

Debug runs skip onboarding with `-onboardingDone YES`; `-SonoraDebugPane info`
opens Song Info for the playing track (or `lyrics` / `queue` for those panes).
`-SonoraDebugSeek <seconds>` seeks once playback starts, and
`-SonoraDebugAnalyze YES` runs chord detection on the playing track and logs
the time. Settings keys work as launch arguments too, for example
`-showChords YES -lyricsMode Translated -translationLanguage es`. The handler also accepts
`https://music.youtube.com/watch?v=…`, `/playlist?list=…`, `/browse/…` and `/channel/…`.

## Port status

**Phase 1 (done):** home feed with infinite scroll, Explore (moods & genres,
new releases, charts), search with suggestions, filters, history and paging,
album, playlist and artist pages, playback with queue, Up Next editing, shuffle,
repeat, autoplay radio, play next and add to queue. Also: background audio, lock
screen and Control Center controls, AirPlay and Bluetooth output picker, loudness
normalisation, sleep timer with fade-out, playback speed, synced lyrics with
tap-to-seek, likes, local playlists, listening history, offline downloads and
offline mode, Google sign-in with account library (likes, playlists, albums,
artists), subscribe and save playlist, Wi-Fi and cellular quality, theme, stats
for nerds, and deep links.

**Phase 2 (done):** first-launch onboarding (name, then connect or skip),
editing YouTube Music playlists (create on the account, add, swipe to remove,
rename, delete; ownership read from the page header), "Add to Playlist" for
both device and account playlists, likes sync from the account (merged on
sign-in and with "Sync Likes Now" in Settings), YouTube Music history with
per-row removal, Your Mixes, the account's saved Songs and Subscriptions, a
Song Info sheet with live stream details, and a display name in Settings.
Not yet: registering plays in YouTube Music history (Android does this with
`playbackTracking` and needs the web player's signature timestamp) and
reordering account playlists.

**Phase 3 (done):** seven lyrics providers raced at once (lrc.red,
BetterLyrics, LyricsPlus, Unison, YouTube Music, KuGou, LRCLIB) with the
Android rule for picking a winner: word-by-word beats line-synced beats
plain, then the user's order, and the first usable answer shows straight
away. Sources can be switched off and reordered in Settings › Lyrics Sources.
TTML and enhanced LRC parsing with syllable timing, background vocals, duet
sides and instrumental breaks; a karaoke fill on the active line; translation
into 34 languages and romanization (Google Translate's public endpoint,
batched with private-use markers); per-song timing offset. Chords are
detected on the device by a Swift port of `ChordAnalyzer` and `ChordHarmony`
(vDSP FFT in place of the Rust core, so no Rust toolchain is needed): the
audio is the download, or a quick parallel fetch of the data-saver rendition
when there isn't one. Chords show above lyric lines and in a strip with a
guitar diagram, and the strip has capo (with a suggestion), simple-chord and
notation options. Results are saved under `chords-v3`. On a 6.5-minute track
the analysis takes about 1 s in an optimised build.
Not ported: Musixmatch and Genius (need user tokens), BiniLyrics (behind a
Cloudflare challenge), SimpMusic (only answers its own app), Megalobiz
(hidden on Android) and YouTube captions; BetterLyrics answers only for
songs its server has already cached.

**Phase 4 (done):** playback runs on AVAudioEngine with two decks feeding a
time-pitch unit and a 7-band equalizer (16 presets from Android, pre-amp and
balance). Songs stream into a disk cache through the parallel range fetcher and
play from the file, so the next song is prepared ahead: gapless playback
queues it on the same deck; crossfade (1–12 s) ramps the other deck with
equal-power curves; AutoMix and Skip Silence find each song's audible start
and end (−45 dBFS) and blend dead air away. HLS is the fallback when no direct
URL exists, without those effects. The cache size is set in Settings
(default 500 MB). Sources: files imported into "On This iPhone" (with tags and
artwork), WebDAV servers (browse and play; password in the Keychain),
JioSaavn search with 320 kbps AAC (also used, when "Prefer 320 kbps" is on,
for an exact match of a YouTube song) and Sonora addons by manifest URL.

**Phase 5 (done):** Last.fm (your own API key and secret, mobile session) and
ListenBrainz scrobbling, with now-playing updates and the usual half-length or
four-minute rule; Spotify import of public playlists and albums through the
embed page, matched on YouTube Music into a local playlist; a JSON backup of
likes, playlists, history and settings, saved or restored through Files (so
iCloud Drive or Google Drive in place of Android's Drive API); Listen Together
against the same party server as Android (create, join by code or
`sonora://party/` link, member list, host-only control, drift correction); and
Replay (minutes, top artists and songs by month, year or all time).

**Phase 6 (done):** a Now Playing home and lock screen widget with play, pause
and skip buttons (App Intents, so Siri and Shortcuts get them too); theming
from artwork colours and an optional animated Now Playing background; and a
String Catalog carrying the Android app's translations in 19 languages for
every string that matches (the rest show in English until translated).

**Android design (done):** the screens follow the Android app's layout and
type rather than stock iOS: Inter throughout, a black page, the icon-only
floating glass tab bar with the capsule mini player over it, the account
button top right on every tab, Home's Top Picks for You (built from your
history like Android's `TopPicks.kt`) and its four-row track pagers, Explore's
New | Mixes switch, Search's pill field with YouTube | Library | Addons, recent
searches with artwork and tinted mood cards, and the player with its title
pill, glass button row, thick scrubber, one-row transport, inline queue and
Inline / Guitar / Piano chord views. Sing mode is ported too: the mic in the lyrics row splits the song into
vocals and instrumental on the iPhone with Android's Open-Unmix model (run with
Accelerate from `Sonora/Models/vocals_umx.bin`, packed by
`tools/convert_umx.py` from `app/src/main/assets/vocals_umxhq_int8.onnx`), and
the Vocals slider sets how much of the singer you hear. Stems for the last 8
tracks are kept. Chords show as Android's NOW / UP NEXT guitar and piano cards.
Not ported from that design: Spotify Canvas clips behind the player.

**Not ported, and why:**
- Discord Rich Presence needs a user token, which is against Discord's terms,
  and iOS won't keep its gateway socket open in the background.
- Chromecast needs the Google Cast SDK, a third-party dependency (AirPlay works).
- DLNA discovery needs Apple's multicast networking entitlement.
- SMB: iOS has no SMB client API; connect the share in Files and import from
  there, or use WebDAV.
- Spotify Canvas needs a logged-in Spotify token.
- CarPlay audio apps need an entitlement Apple grants on request; once you have
  it, a `CPTemplateApplicationScene` can reuse `PlayerController`.
- Live Activities add little over the system Now Playing controls, which iOS
  already shows on the lock screen and in the Dynamic Island.
- Spatial audio is the system's Spatialize Stereo.
- Registering plays in YouTube Music history, and reordering account playlists
  (from phase 2).

**Not possible on iOS:** bit-perfect exclusive USB DAC output, the system
equalizer hook, APK self-update, and the Wear OS, Android TV and Tizen bridges.
