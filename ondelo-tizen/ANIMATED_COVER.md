# Animated covers on Sonora TV

**Status: off.** The TV shows the still cover. In `src/ui/NowPlayingView.tsx`, `ANIMATED_COVER = false`
keeps `CanvasCover` from rendering. Set it to `true` only once a clip format this TV plays is known.

Tested on: Samsung UN32T4300 (Tizen 5.5, Chromium 69), December 2026, casting from the Windows desktop app.

## What works

| Step | Result |
|---|---|
| The TV asks the casting computer for the cover (`GET :8767/canvas`) | Works. Answers in ~150 ms with Apple's clip link |
| The TV downloads Apple's HLS playlist | Works (fetched, ~15 KB) |
| The desktop app saves the clip as an MP4 (`storedClip` in `DesktopAnimatedArtwork.kt`) | Works. H.264 High, 1080×1080, 30 fps, ~4 Mbps, ~8 s |
| The TV downloads that MP4 from the computer (`GET :8767/clip.mp4`, byte ranges) | Works. HTTP 206, `video/mp4` |
| Still cover, lyrics, audio, the rest of Now Playing | Work |

## What doesn't work

| Attempt | Result |
|---|---|
| `<video>` with Apple's master playlist (`…_default.m3u8`) | Fails with `MEDIA_ERR_DECODE` (3) |
| `<video>` with one H.264 variant playlist (360, 486, 960 or 1080) | Never starts: `readyState` stays 0 after 12–15 s |
| `<video>` with one HEVC variant playlist (360) | Fails with `MEDIA_ERR_DECODE` (3) |
| Master playlist trimmed to the H.264 variants, as a `blob:` URL | Fails with `MEDIA_ERR_SRC_NOT_SUPPORTED` (4) |
| The same, as a `data:` URL | Reports "playing" but `videoWidth` stays 0 and time doesn't advance: no picture |
| The computer's MP4 (Apple's H.264 repackaged, not re-encoded) | Fails with `MEDIA_ERR_DECODE` (3) |
| Re-encoded MP4s (H.264 Main 1080×1080; High 720×720; padded to 1920×1080) | **Unknown.** The test froze the TV before it reported |

## Why

- **Apple's HLS:** the master playlist lists HEVC beside H.264. This TV's web player picks a variant it
  can't decode, or never starts one. Feeding it a single H.264 variant didn't help either.
- **The repackaged MP4:** the file is valid (it plays on the PC). The TV's web decoder still rejects it.
  Likely causes, none confirmed: the square 1080×1080 frame, the High profile at that size, or how
  Apple encoded it.
- **Freezes:** repeated failed `<video>` attempts left the TV's media pipeline stuck. Symptoms: a black
  screen with the audio still playing, `sdb` commands hanging, and the debugger refusing connections.
  Unplugging the TV for 30 s clears it. Sonora's own attempt used to fall back to Apple's HLS after the
  MP4 failed, which made this more likely.

## If this is picked up again

1. **Test a re-encoded clip first, alone.** Make one MP4 with ffmpeg (`-c:v libx264 -profile:v main -level 3.1
   -vf scale=720:720 -pix_fmt yuv420p -movflags +faststart`) and play only that on the TV, with someone
   ready to unplug it. The TV's debugger accepts one connection per app launch, so put the whole test in
   one script.
2. **If it plays:** have `storedClip` re-encode the clip instead of `-c:v copy`. On the TV, try only the
   computer's MP4 (drop the `fallbackUrl` to Apple's HLS) and give up after one error or a few seconds
   without a picture, for the whole session.
3. **If it doesn't:** skip `<video>` and show the clip as a flipbook. The computer sends JPEG frames
   (≈540 px, 12–15 fps) and the TV draws them in turn. It always plays, but it's less smooth and costs
   the TV frames that the lyrics need. Measure that.

## Code left in place

- Desktop `SonoraTvBridge.kt`: `/canvas` answers with `url` = `http://<pc>:8767/clip.mp4?u=<apple link>`
  and `fallbackUrl` = Apple's link. `/clip.mp4` serves the stored MP4 with byte ranges, and only for
  `*.apple.com` HTTPS links.
- Desktop `DesktopAnimatedArtwork.kt`: `storedClip` is `internal` and writes `+faststart`.
- Android still answers `/canvas` with Apple's HLS link only.
- TV: `CanvasCover` and `backend/canvas.ts` are unchanged, only not rendered.
