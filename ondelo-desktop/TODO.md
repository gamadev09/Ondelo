# Sonora Desktop — Screen-by-Screen Feature Parity Checklist

A screen-by-screen tracker comparing what the **Android mobile app** currently does vs. what is implemented in **Sonora Desktop** (`sonora-desktop/`).

## Progress Summary — **83% Complete (44 / 53)**

| # | Area | Done | Progress |
|---|---|---:|---:|
| 0 | **CORE (Engine, Shared & Persistence)** | 3 / 6 | 50% |
| 1 | Shell, Navigation & Mini Player | 7 / 7 | 100% |
| 2 | Home Screen | 5 / 6 | 83% |
| 3 | Explore (`New \| Radio \| Mixes`) | 4 / 4 | 100% |
| 4 | Search & Search Results | 7 / 7 | 100% |
| 5 | Detail Pages (Album / Playlist / Artist) | 5 / 5 | 100% |
| 6 | Library & Account | 5 / 5 | 100% |
| 7 | Now Playing, Lyrics, Chords & Sing | 7 / 7 | 100% |
| 8 | Audio DSP, Connectivity & Desktop OS | 3 / 6 | 50% |
| | **Total** | **44 / 53** | **83%** |

---

## 0. CORE (Engine, Shared & Persistence)
- [x] Compose Multiplatform Desktop Gradle module wired to `:shared` & `:sharedUi`
- [x] Desktop audio playback engine via `mpv` IPC (`DesktopAudioPlayer.kt` — play, pause, seek, volume, queue)
- [x] Live YouTube Music / InnerTube networking (`YtMusicRepository`)
- [ ] Full `PlayerHost` desktop implementation (bridging `:sharedUi`'s `NowPlayingScreen` / `LandscapePlayer`)
- [ ] Persistent desktop storage (settings, account cookies, search history, chord & stem cache)
- [ ] Native desktop packaging & installers (`Deb`, `AppImage`, `Msi`, `Dmg`)

---

## 1. Shell, Navigation & Mini Player
- [x] Collapsible left glass sidebar (`Home`, `Explore`, `Search`, `Library` items)
- [x] Top floating glass navigation bar (`< >` Back/Forward pill + 4-tab icon-only pill matching mobile)
- [x] Floating bottom glass player pill (`Album art`, `Title - Artist`, interactive scrubber, `Shuffle`, `Prev`, `Play/Pause`, `Next`, `Repeat`, `More`, `Favorite`, `Output`, `Volume`, `Lyrics`, `Queue`)
- [x] Real audio playback via `mpv` IPC (`DesktopAudioPlayer.kt`)
- [x] Keyboard shortcuts (`Space` play/pause, `←/→` seek, `↑/↓` volume, `Ctrl+K` search)
- [x] Sidebar collapsible `Library` & `Playlists` sections with user playlist thumbnails
- [x] Real Back/Forward navigation history stack (`< >`)

---

## 2. Home Screen (`HomeScreen`)
- [x] Live YouTube Music Home shelves (`YtMusicRepository.home()`)
- [x] Click song to play / click album or playlist to open Detail view
- [x] Top Picks for You & Find Your Mood carousels
- [x] Infinite scroll / Load More (`YtMusicRepository.moreHome()`)
- [ ] Replay / Wrapped banner shortcut
- [x] Context menu on right-click / `⋯` (`Play Next`, `Add to Queue`, `Save to Playlist`, `Visit Artist/Album`, `Download`, `Pin`)

---

## 3. Explore Screen (`New | Radio | Mixes`)
- [x] Top floating glass subcategory pill (`New | Radio | Mixes`)
- [x] Live Mixes / Radio feed (`YtMusicRepository.mixedForYouKeyed()`)
- [x] `New` tab wired to `NewScreen` (New Releases, Music Videos, Trending, Charts)
- [x] Moods & Genres browse grid (`YtMusicRepository.moodAndGenres()`)

---

## 4. Search & Search Results (`SearchScreen`)
- [x] Floating glass `SearchField` pill + live search (`YtMusicRepository.search()`)
- [x] Filter pill bar (`All | Songs | Albums | Artists | Playlists | Videos`)
- [x] Dark rounded glass `TopResultCard` + circular `Artists` carousel
- [x] Live search suggestions & typeahead dropdown (`searchSuggestions`, `searchTypeahead`)
- [x] Persistent search history (add, remove, clear)
- [x] Genre/Mood browse grid when search query is empty
- [x] Library search & Addon search source switcher

---

## 5. Detail Pages (Album / Playlist / Artist)
- [x] Album & Playlist detail view (`DesktopDetailView`) with artwork, Play/Shuffle pills, and track list
- [x] Full-bleed Artist page (`YtMusicRepository.artistPage()`) with hero banner, 2-column `Top Songs` + `Latest Release` + `Essential Albums`
- [x] Artist Albums Grid / List toggle view
- [x] Inline track actions (`Download ↓`, `Favorite ☆`, `More ⋯`) & track duration
- [x] Save/Unsave album or playlist, Subscribe/Unsubscribe artist, and in-page search filter

---

## 6. Library & Account
- [x] Google / YouTube Music account sign-in (cookie/session persistence)
- [x] Library screen (`Pins`, `Recently Added`, `Songs`, `Artists`, `Albums`, `Playlists`)
- [x] Liked Songs & Favorite toggle (`YtMusicRepository.rate()`)
- [x] Create, rename, reorder, and delete playlists
- [x] Local music folders & offline downloads

---

## 7. Now Playing, Lyrics, Chords & Sing
- [x] Right-side glass Queue (`Playing Next`) & Lyrics drawer
- [x] Full-window Now Playing view (expanding from bottom player bar with animated mesh backdrop)
- [x] Animated album artwork & Canvas playback (Apple Music animated covers & Spotify Canvas)
- [x] Synced word/line lyrics (`LyricsRepository`) with click-to-seek, provider switcher, translation, and romanization
- [x] Live Chords (`CAB`) using `:shared`'s `ChordAnalyzer` + Guitar/Piano diagrams & Capo/Transpose
- [x] Sing (Vocal Separation) with real-time vocal volume slider
- [x] Play Options dropdown (`Repeat Song`, `Repeat List`, `Shuffle`, `AutoPlay`, `AutoMix`)

---

## 8. Audio DSP, Connectivity & Desktop OS Integration
- [ ] Equalizer UI (AutoMix is done: `DesktopAutoMixEngine` plans it with Android's beat model on every system, `DesktopAudioPlayer.performMix` plays it)
- [x] Audio output device picker & Cast / AirPlay / DLNA (shared `DesktopAudioOutputPicker` in mini bar & fullscreen, Cast working with inline volume slider)
- [x] Listen Together rooms (`DesktopListenTogether.kt` REST + WebSocket sync + inline UI in Output picker)
- [x] Linux MPRIS media controls (media keys + bar widget)
- [ ] Discord Rich Presence & Last.fm / ListenBrainz scrobbling
- [ ] Settings screen (Audio quality, Appearance, Lyrics sources, Account, Diagnostics)
