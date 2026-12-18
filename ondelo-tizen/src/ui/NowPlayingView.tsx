import { t } from '../i18n';
import { Fragment } from 'preact';
import { useEffect, useRef, useState } from 'preact/hooks';
import { loadSettings } from '../backend/storage';
import { cachedCanvas, fetchCanvas, type CanvasClip } from '../backend/canvas';
import { fetchLyrics } from '../backend/lyrics';
import { isGap } from '../backend/lyricsParsers';
import type { LyricLine, LyricWord, PlayerState, Song } from '../backend/models';
import { tizenPlayer } from '../backend/player';
import { animatedCoverAllowed, judgingFrameRate, reportFrameRate, useLook } from '../quality';

/*
 * The full player, laid out like the Mac app's FullPlayerView: cover, title, scrubber and
 * transport on the left; lyrics or the queue on the right; round buttons top right. Driven by the
 * remote: arrows move between buttons, Back closes.
 *
 * Two looks (quality.ts). Full: the cover blurred behind everything, the animated cover, and the
 * word sweep. Light: plain black behind it, still covers and words that fade, since any blur
 * behind the whole screen costs a low-end TV most of its frames and the lyrics need them.
 * No transport buttons: the phone or computer casting plays and pauses.
 */

type Pane = 'lyrics' | 'queue' | 'none';

interface NowPlayingViewProps {
  player: PlayerState;
  lyricsFontScale: number;
  onClose: () => void;
}

const PANE_KEY = 'sonora.fullPlayerPane';

function formatTime(ms: number): string {
  const totalSec = Math.max(0, Math.floor(ms / 1000));
  const m = Math.floor(totalSec / 60);
  const s = totalSec % 60;
  return `${m}:${String(s).padStart(2, '0')}`;
}

/** YouTube artwork links carry their size; ask for a big one. */
function hiRes(url: string | undefined, size: number): string | undefined {
  if (!url) return url;
  return url.replace(/=w\d+-h\d+/, `=w${size}-h${size}`).replace(/=s\d+/, `=s${size}`);
}

/** Where playback is now: the last reported position, moved on by the time since. */
function playheadOf(player: PlayerState): number {
  const { positionMs, updatedAtMs } = player.position;
  return player.isPlaying ? positionMs + (Date.now() - updatedAtMs) : positionMs;
}

/*
 * The phone's own icons: the transport from sharedUi's ic_player_* drawables (drawn on a 960
 * grid), the rest from BitChordIcons (a 24 grid, stroked 2 to 2.2 with round ends and joins).
 */
const TRANSPORT_GRID = '0 0 960 960';
const ICON_GRID = '0 0 24 24';

const Icon = {
  play: { grid: TRANSPORT_GRID, body: <path d="M406.6,242.0 L699.6,433.1 A56,56 0 0 1 699.6,526.9 L406.6,718.0 A56,56 0 0 1 320.0,671.0 L320.0,289.0 A56,56 0 0 1 406.6,242.0 Z" /> },
  pause: { grid: TRANSPORT_GRID, body: <path d="M325,240 L405,240 A40,40 0 0 1 445,280 L445,680 A40,40 0 0 1 405,720 L325,720 A40,40 0 0 1 285,680 L285,280 A40,40 0 0 1 325,240 Z M555,240 L635,240 A40,40 0 0 1 675,280 L675,680 A40,40 0 0 1 635,720 L555,720 A40,40 0 0 1 515,680 L515,280 A40,40 0 0 1 555,240 Z" /> },
  next: { grid: TRANSPORT_GRID, body: <path d="M144.5,207.9 L462.0,434.4 A56,56 0 0 1 462.0,525.6 L144.5,752.1 A56,56 0 0 1 55.9,706.5 L55.9,253.5 A56,56 0 0 1 144.5,207.9 Z M563.7,207.9 L881.3,434.4 A56,56 0 0 1 881.3,525.6 L563.7,752.1 A56,56 0 0 1 475.2,706.5 L475.2,253.5 A56,56 0 0 1 563.7,207.9 Z" /> },
  previous: { grid: TRANSPORT_GRID, body: <path d="M814.2,207.9 L496.7,434.4 A56,56 0 0 0 496.7,525.6 L814.2,752.1 A56,56 0 0 0 902.7,706.5 L902.7,253.5 A56,56 0 0 0 814.2,207.9 Z M398.3,207.9 L80.7,434.4 A56,56 0 0 0 80.7,525.6 L398.3,752.1 A56,56 0 0 0 486.8,706.5 L486.8,253.5 A56,56 0 0 0 398.3,207.9 Z" /> },
  // BitChordIcons.LyricsQuote: a speech bubble with two quote marks.
  lyrics: {
    grid: ICON_GRID,
    body: (
      <>
        <path d="M6 3.5 L18 3.5 Q21 3.5 21 6.5 L21 15 Q21 18 18 18 L10 18 L6 21 L6 18 Q3 18 3 15 L3 6.5 Q3 3.5 6 3.5 Z"
          fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" />
        <path d="M7.6 8 L10.6 8 L10.6 11.1 Q10.6 13.2 8.1 13.7 L8.1 12.3 Q9.3 12 9.3 11 L7.6 11 Z M12.8 8 L15.8 8 L15.8 11.1 Q15.8 13.2 13.3 13.7 L13.3 12.3 Q14.5 12 14.5 11 L12.8 11 Z" />
      </>
    ),
  },
  // BitChordIcons.Queue: three rows, each a dot and a line.
  queue: {
    grid: ICON_GRID,
    body: (
      <>
        <path d="M8 6 L21 6 M8 12 L21 12 M8 18 L21 18" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" />
        <circle cx="3.1" cy="6" r="1.25" />
        <circle cx="3.1" cy="12" r="1.25" />
        <circle cx="3.1" cy="18" r="1.25" />
      </>
    ),
  },
  // BitChordIcons.ChevronRight turned to point down: the player folds away downwards.
  close: {
    grid: ICON_GRID,
    body: <path d="M6.2 9.5 L12 15.3 L17.8 9.5" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round" />,
  },
};

function Svg({ icon, size = 24 }: { icon: { grid: string; body: preact.ComponentChildren }; size?: number }) {
  return (
    <svg viewBox={icon.grid} width={size} height={size} fill="currentColor" aria-hidden="true">
      {icon.body}
    </svg>
  );
}
export function NowPlayingView({ player, lyricsFontScale, onClose }: NowPlayingViewProps) {
  const song = player.song;
  const [lyrics, setLyrics] = useState<LyricLine[]>([]);
  const [lyricsSource, setLyricsSource] = useState<string | undefined>();
  const [lyricsLoading, setLyricsLoading] = useState(false);
  const [canvasVideo, setCanvasVideo] = useState<HTMLVideoElement | null>(null);
  const dynamicBlur = Boolean(loadSettings().dynamicBlur);

  useEffect(() => {
    if (!song) {
      setLyrics([]);
      return;
    }
    let cancelled = false;
    setLyrics([]);
    setLyricsSource(undefined);
    setLyricsLoading(true);
    const show = (found: { lines: LyricLine[]; source: string }) => {
      if (cancelled) return;
      setLyrics(found.lines);
      setLyricsSource(found.source);
    };
    void fetchLyrics(song.title, song.artist, song.durationMs || player.durationMs, true, song.albumName, show)
      .then((found) => {
        if (cancelled) return;
        if (found) show(found);
        setLyricsLoading(false);
      });
    return () => {
      cancelled = true;
    };
  }, [song?.videoId]);

  // Back closes the player instead of the app (see spatialNav); Escape does the same in a browser.
  useEffect(() => {
    const onBack = (e: Event) => {
      e.preventDefault();
      onClose();
    };
    const onKey = (e: KeyboardEvent) => {
      if (e.key === 'Escape') onClose();
    };
    window.addEventListener('sonora-back', onBack);
    window.addEventListener('keydown', onKey);
    return () => {
      window.removeEventListener('sonora-back', onBack);
      window.removeEventListener('keydown', onKey);
    };
  }, [onClose]);

  const look = useLook();
  const full = look === 'full';
  useFrameRateCheck(full && player.isPlaying && lyrics.length > 0);

  if (!song) {
    return (
      <div class="np-empty">
        <p>Nothing playing</p>
        <button class="pill-btn focusable" onClick={onClose}>Back to Browse</button>
      </div>
    );
  }

  const cover = hiRes(song.thumbnailUrl, 1200);

  return (
    <div class={`fp-root ${full ? 'fp-full' : ''}`}>
      {full ? <Backdrop cover={hiRes(song.thumbnailUrl, 320)} video={dynamicBlur ? canvasVideo : null} playing={player.isPlaying} /> : null}
      <div class="fp-stage">
        <div class="fp-deck">
          <div class="fp-cover">
            {cover ? <img src={cover} alt="" /> : null}
            {/* Newer TVs in the full look only: a T4300 can't decode the clips, and failed tries
                froze its picture (ANIMATED_COVER.md). */}
            {full && animatedCoverAllowed() ? <CanvasCover song={song} playing={player.isPlaying} onVideo={setCanvasVideo} /> : null}
          </div>
          <div class="fp-meta">
            <div class="fp-title">{song.title}</div>
            <div class="fp-artist">
              {song.artist}
              {player.isLoading ? ' · ' + t('loading') : ''}
              {player.error ? ` · ${player.error}` : ''}
            </div>
          </div>
        </div>

        {/* Always the lyrics: nothing to switch on a screen the remote barely touches. */}
        <LyricsPane lines={lyrics} player={player} fontScale={lyricsFontScale} loading={lyricsLoading} source={lyricsSource} full={full} />
      </div>
    </div>
  );
}

/** How long the frame rate is left to settle once lyrics are moving, then how long it's measured. */
const FPS_SETTLE_MS = 4000;
const FPS_MEASURE_MS = 5000;

/**
 * While the full look is on Automatic, counts frames for a few seconds of moving lyrics, once
 * per session; too few and quality.ts drops to the light look.
 */
function useFrameRateCheck(active: boolean) {
  useEffect(() => {
    if (!active || !judgingFrameRate()) return;
    let frame = 0;
    let frames = 0;
    let startAt = 0;
    const settleTimer = window.setTimeout(() => {
      startAt = performance.now();
      const count = (now: number) => {
        frames++;
        if (now - startAt >= FPS_MEASURE_MS) {
          reportFrameRate((frames * 1000) / (now - startAt));
          return;
        }
        frame = requestAnimationFrame(count);
      };
      frame = requestAnimationFrame(count);
    }, FPS_SETTLE_MS);
    return () => {
      window.clearTimeout(settleTimer);
      cancelAnimationFrame(frame);
    };
  }, [active]);
}

/**
 * The cover blurred behind everything (the desktop's ArtworkBackdrop): drawn small, scaled up
 * and blurred, so the blur works on few pixels. Full look only.
 */
function Backdrop({ cover, video, playing }: { cover?: string; video?: HTMLVideoElement | null; playing?: boolean }) {
  const canvasRef = useRef<HTMLCanvasElement>(null);

  useEffect(() => {
    const canvas = canvasRef.current;
    if (!canvas || !video) return;
    const ctx = canvas.getContext('2d');
    if (!ctx) return;
    let alive = true;
    const draw = () => {
      if (!alive || !playing) return;
      if (video.readyState >= 2) {
        try { ctx.drawImage(video, 0, 0, canvas.width, canvas.height); } catch { /* ignore */ }
      }
    };
    draw();
    const timer = window.setInterval(draw, 140);
    return () => {
      alive = false;
      window.clearInterval(timer);
    };
  }, [video, playing]);

  return (
    <div class="fp-backdrop" aria-hidden="true">
      <div class="fp-backdrop-art">
        {cover ? <img src={cover} alt="" /> : null}
        {video ? (
          <canvas
            ref={canvasRef}
            width={32}
            height={32}
            style={{ position: 'absolute', inset: 0, width: '100%', height: '100%', objectFit: 'cover' }}
          />
        ) : null}
      </div>
      <div class="fp-backdrop-scrim" />
    </div>
  );
}

// ---------------------------------------------------------------------------
// Animated artwork
// ---------------------------------------------------------------------------

/** A clip not playing by then is given up on: a TV that can't play it may otherwise hang on it. */
const CLIP_START_TIMEOUT_MS = 8000;

/**
 * The song's animated artwork over its still cover: muted, looping, played by the TV's own video
 * engine (it plays Apple's HLS and Spotify's MP4 natively). Invisible until it is actually
 * playing, so a slow or failed clip just leaves the cover showing; the second rendition gets one
 * try. Holds on its frame while the music is paused.
 */
function CanvasCover({ song, playing, onVideo }: {
  song: Song;
  playing: boolean;
  /** The element once its clip is playing, and null when there is none. */
  onVideo: (video: HTMLVideoElement | null) => void;
}) {
  const [clip, setClip] = useState<CanvasClip | null>(() => cachedCanvas(song.videoId) ?? null);
  const [url, setUrl] = useState<string | undefined>(clip?.url);
  const [ready, setReady] = useState(false);
  const video = useRef<HTMLVideoElement>(null);

  useEffect(() => {
    let cancelled = false;
    const known = cachedCanvas(song.videoId);
    setClip(known ?? null);
    setUrl(known?.url);
    setReady(false);
    if (known === undefined) {
      void fetchCanvas(song).then((found) => {
        if (cancelled) return;
        setClip(found);
        setUrl(found?.url);
      });
    }
    return () => {
      cancelled = true;
    };
  }, [song.videoId]);

  useEffect(() => {
    const el = video.current;
    if (!el || !url) return;
    if (playing) void el.play().catch(() => undefined);
    else el.pause();
  }, [playing, url]);

  // A clip that hasn't started in time is dropped, with no second try: the still cover stays.
  useEffect(() => {
    if (!url || ready) return;
    const timer = window.setTimeout(() => setUrl(undefined), CLIP_START_TIMEOUT_MS);
    return () => window.clearTimeout(timer);
  }, [url, ready]);

  // Let the decoder go as soon as the clip is gone, rather than when the element is collected.
  useEffect(() => {
    const el = video.current;
    return () => {
      onVideo(null);
      if (el && el.getAttribute('src')) {
        el.pause();
        el.removeAttribute('src');
        el.load();
      }
    };
  }, [url]);

  if (!url) return null;
  return (
    <video
      key={url}
      ref={video}
      class={`fp-cover-canvas ${ready ? 'ready' : ''}`}
      src={url}
      muted
      loop
      autoPlay={playing}
      playsInline
      aria-hidden="true"
      onPlaying={() => {
        setReady(true);
        onVideo(video.current);
      }}
      onError={() => {
        setReady(false);
        onVideo(null);
        if (clip?.fallbackUrl && url !== clip.fallbackUrl) setUrl(clip.fallbackUrl);
        else setUrl(undefined);
      }}
    />
  );
}

/** The cover's clip is no longer copied anywhere else: nothing to do with it. */
const ignoreVideo = (_video: HTMLVideoElement | null) => undefined;

// ---------------------------------------------------------------------------
// Lyrics
// ---------------------------------------------------------------------------

/** How much of a word has been sung, 0 to 1, following its syllables when it has them. */
function wordProgress(word: LyricWord, at: number): number {
  if (at <= word.startMs) return 0;
  if (at >= word.endMs) return 1;
  const length = word.text.length || 1;
  const syllables = word.syllables || [];
  if (syllables.length === 0) return (at - word.startMs) / Math.max(word.endMs - word.startMs, 1);
  for (const s of syllables) {
    if (at < s.endMs) {
      const through = Math.max(0, at - s.startMs) / Math.max(s.endMs - s.startMs, 1);
      return (s.startChar + Math.min(1, through) * (s.endChar - s.startChar)) / length;
    }
  }
  return 1;
}

function activeIndexAt(lines: LyricLine[], at: number): number {
  let index = -1;
  for (let i = 0; i < lines.length; i++) {
    if (lines[i].timeMs <= at && (lines[i].timeMs > 0 || i === 0)) index = i;
    else if (lines[i].timeMs > at) break;
  }
  return index;
}

/** At the default 120% this is 77px: big enough that only four or five lines fit on screen. */
const LYRICS_BASE_PX = 64;

/*
 * Two ways of moving, one per look (quality.ts).
 *
 * Light, kept simple so it stays smooth on a low-end TV: each word fades from grey to white
 * over the time it's sung, and the lines scroll by in one easy movement. No edge redrawn every
 * frame, no lift or scaling: the sliding edge alone took a T4300 from 111 frames a second to 44.
 *
 * Full, the desktop's and phone's (sharedUi PlayerLyrics.kt, shared LyricLine.kt): a feathered
 * edge of light travels across each word as it's sung; each word rises as it lands and settles
 * back once past, higher the longer it's held; held notes glow; the panel sets off for the next
 * line in the silence before it (350 to 500 ms) on one curve, rows behind it following a beat
 * later each and the rest sitting fractionally back; and a backing vocal opens under its line
 * just before it's sung and folds away after.
 *
 * Both: lines already sung blur and dim above the one being sung; what's to come stays sharp.
 */

/** Light: how the panel moves. */
const LIGHT_EASE = 'cubic-bezier(0.25, 0.1, 0.25, 1)';
const LIGHT_SETTLE_MS = 600;
const LIGHT_SCROLL_LEAD_MS = 400;
/** Full: Kotlin's LYRIC_EASING, away quickly and in slowly. */
const FULL_EASE = 'cubic-bezier(0.41, 0, 0.12, 0.99)';
/** Full: Kotlin's SCROLL_LEAD_MIN_MS / MAX_MS, the run-up taken from the silence before a line. */
const FULL_LEAD_MIN_MS = 350;
const FULL_LEAD_MAX_MS = 500;
/** Full: rows behind the one scrolled to set off a little later each (Kotlin's STAGGER_*). */
const STAGGER_STEPS = 3;
const STAGGER_FRACTION = 0.06;
/** Full: rows other than the one scrolled to sit fractionally back (Kotlin's INACTIVE_SCALE). */
const INACTIVE_SCALE = 0.98;

/** How the stack fades either side of the line being sung, by distance from it. */
const FALLOFF_ALPHA = [1, 0.8, 0.6, 0.45, 0.35];
/** Lines already sung blur away above the one being sung, more the further up. */
const SUNG_BLUR_PX = [0, 2, 3, 4];
/** And dim: their light, by distance above the line being sung. */
const SUNG_ALPHA = [1, 0.6, 0.45, 0.35, 0.28];

/** Light: a word's fade lasts as long as it's sung, within these bounds. */
const WORD_FADE_MIN_MS = 120;
const WORD_FADE_MAX_MS = 700;
/** A word held at least this long glows while it's sung, then lets the glow go. */
const GLOW_MIN_MS = 900;
const GLOW_FADE_MS = 600;
/** What an unlit dot of a break still shows. */
const GAP_DOT_REST = 0.25;

/** Full: how far the sweep's edge fades out, in the type's size (the phone's 30dp on 34sp). */
const FEATHER_EM = 0.85;
/** Full: a word's highest lift, in the type's size (the phone's 2dp on 34sp). */
const RISE_EM = 0.06;
/** Full: shared LyricLine.kt's RISE_MS, RISE_MIN_MS and liftHeight. */
const RISE_MS = 700;
const RISE_MIN_MS = 250;
const LIFT_QUICK_MS = 150;
const LIFT_HELD_MS = 900;
const LIFT_FLOOR = 0.25;
/** Full: the backing vocal opens this long before its first word (Kotlin's BACKING_LEAD_MS). */
const BACKING_LEAD_MS = 250;

const smooth = (f: number) => f * f * (3 - 2 * f);
const clamp01 = (f: number) => Math.min(1, Math.max(0, f));

/** How high a word goes, 0 to 1: patter barely leaves the line, a carried note goes all the way. */
function liftHeight(word: LyricWord): number {
  const held = word.endMs - word.startMs;
  return LIFT_FLOOR + (1 - LIFT_FLOOR) * smooth(clamp01((held - LIFT_QUICK_MS) / (LIFT_HELD_MS - LIFT_QUICK_MS)));
}

/** How far a word is lifted now, 0 to 1: rising over its own length, settling over RISE_MS after. */
function wordLift(word: LyricWord, at: number): number {
  const riseMs = Math.min(Math.max(word.endMs - word.startMs, RISE_MIN_MS), RISE_MS);
  const rising = clamp01((at - word.startMs) / riseMs);
  const falling = clamp01(1 - (at - word.endMs) / RISE_MS);
  return liftHeight(word) * smooth(Math.min(rising, falling));
}

/** When a line's singing ends, its backing vocal included. */
function lineEnd(line: LyricLine): number {
  const lead = line.words.length ? line.words[line.words.length - 1].endMs : line.timeMs;
  const back = line.background && line.background.words.length ? line.background.words[line.background.words.length - 1].endMs : 0;
  return Math.max(lead, back);
}

/** Full: how early the panel sets off for the next line, and so how long the move takes. */
function scrollLead(lines: LyricLine[], at: number): number {
  const current = activeIndexAt(lines, at);
  if (current < 0) return FULL_LEAD_MIN_MS;
  const next = lines[current + 1];
  if (!next) return FULL_LEAD_MIN_MS;
  return Math.min(Math.max(next.timeMs - lineEnd(lines[current]), FULL_LEAD_MIN_MS), FULL_LEAD_MAX_MS);
}

export function LyricsPane({ lines, player, fontScale, loading, source, full = false }: {
  lines: LyricLine[];
  player: PlayerState;
  fontScale: number;
  loading: boolean;
  source?: string;
  /** The full look's motion (quality.ts). */
  full?: boolean;
}) {
  const synced = lines.some((l) => l.timeMs > 0);
  const playerRef = useRef(player);
  playerRef.current = player;
  /** The line the panel is on: the sung one, taken a moment early so the scroll arrives in time. */
  const [focus, setFocus] = useState(-1);
  /** The line being sung right now: its words are the ones lit. */
  const [sungLine, setSungLine] = useState(-1);
  /** How long the current move takes. */
  const [runMs, setRunMs] = useState(LIGHT_SETTLE_MS);
  const [scroll, setScroll] = useState({ y: 0, down: true });
  const lineRefs = useRef<Array<HTMLDivElement | null>>([]);
  const wordRefs = useRef<Array<Array<HTMLSpanElement | null>>>([]);
  /** The backing vocal's words, per line: lit as they're sung, like the line's own. */
  const backRefs = useRef<Array<Array<HTMLSpanElement | null>>>([]);
  /** Mirrored translation / romanization words, per line: swept word-by-word with the main line. */
  const subRefs = useRef<Array<Array<HTMLSpanElement | null>>>([]);
  /** Full: the backing vocal's room under its line, opened and closed as it's due. */
  const backBoxes = useRef<Array<HTMLDivElement | null>>([]);
  const column = useRef<HTMLDivElement>(null);
  const fontPx = Math.round(LYRICS_BASE_PX * fontScale);

  const subLines = player.subLyrics && player.song && player.subLyrics.videoId === player.song.videoId
    ? player.subLyrics.lines
    : null;

  const subLineFor = (index: number): LyricLine | null => {
    if (!subLines || subLines.length === 0) return null;
    const line = lines[index];
    if (!line) return null;
    const direct = subLines[index];
    if (direct && Math.abs(direct.timeMs - line.timeMs) <= 1500) return direct.text.trim() ? direct : null;
    let best: LyricLine | null = null;
    let bestDiff = 1501;
    for (const candidate of subLines) {
      const diff = Math.abs(candidate.timeMs - line.timeMs);
      if (diff < bestDiff) {
        bestDiff = diff;
        best = candidate;
      }
    }
    return best && best.text.trim() ? best : null;
  };

  /** A line's words, its backing vocal's, and any mirrored sub-line's words in the same order. */
  const wordsOf = (line: LyricLine, index?: number): LyricWord[] => {
    let out = line.background ? line.words.concat(line.background.words) : line.words;
    if (typeof index === 'number') {
      const sub = subLineFor(index);
      if (sub && sub.words.length > 0) out = out.concat(sub.words);
    }
    return out;
  };
  const spansOf = (index: number): Array<HTMLSpanElement | null> => {
    const line = lines[index];
    if (!line) return [];
    const main = wordRefs.current[index] || [];
    const back = backRefs.current[index] || [];
    const sub = subLineFor(index);
    const subs = subRefs.current[index] || [];
    let out = line.words.map((_, i) => main[i] || null).concat(line.background ? line.background.words.map((_, i) => back[i] || null) : []);
    if (sub && sub.words.length > 0) out = out.concat(sub.words.map((_, i) => subs[i] || null));
    return out;
  };

  // One loop per screen. It picks the line, and lights the words of the one being sung: Light,
  // each word once as it starts (the fade is CSS's); Full, the sweep, the lift and the backing
  // vocal, written straight to style. Nothing re-renders sixty times a second.
  useEffect(() => {
    if (!synced) return;
    const feather = fontPx * FEATHER_EM;
    const risePx = fontPx * RISE_EM;
    let frame = 0;
    let shownFocus = -2;
    let sung = -2;
    let lit: boolean[] = [];
    let widths: number[] = [];
    let drawn: number[] = [];
    /** Full: lines whose words are still rising or settling. */
    let lifting: number[] = [];
    /** Full: whether each line's backing vocal is open. */
    const backOpen: boolean[] = [];

    const settle = (index: number) => {
      for (const span of index >= 0 ? spansOf(index) : []) {
        if (!span) continue;
        span.classList.remove('lit', 'glow');
        span.style.transitionDuration = '';
        span.style.removeProperty('--a');
        span.style.removeProperty('--b');
      }
      const row = index >= 0 ? lineRefs.current[index] : null;
      if (row && isGap(lines[index])) {
        for (let i = 0; i < row.children.length; i++) (row.children[i] as HTMLElement).style.opacity = '';
      }
    };

    const tick = () => {
      const at = playheadOf(playerRef.current);
      const lead = full ? scrollLead(lines, at) : LIGHT_SCROLL_LEAD_MS;
      const nextFocus = activeIndexAt(lines, at + lead);
      if (nextFocus !== shownFocus) {
        shownFocus = nextFocus;
        setRunMs(full ? lead : LIGHT_SETTLE_MS);
        setFocus(nextFocus);
      }
      const now = activeIndexAt(lines, at);
      if (now !== sung) {
        settle(sung);
        sung = now;
        setSungLine(now);
        const spans = sung >= 0 ? spansOf(sung) : [];
        lit = spans.map(() => false);
        widths = full ? spans.map((s) => (s ? s.offsetWidth : 0)) : [];
        drawn = spans.map(() => -1);
        if (full && sung >= 0 && lifting.indexOf(sung) < 0) lifting.push(sung);
      }

      if (sung >= 0) {
        const line = lines[sung];
        if (isGap(line)) {
          // A break counts itself out: its dots light one after another across its length.
          const next = lines[sung + 1];
          const end = next ? next.timeMs : line.timeMs + 3000;
          const through = clamp01((at - line.timeMs) / Math.max(end - line.timeMs, 1));
          const row = lineRefs.current[sung];
          if (row) {
            for (let i = 0; i < row.children.length; i++) {
              const on = full ? clamp01(through * row.children.length - i) : through * row.children.length - i >= 0.5 ? 1 : 0;
              (row.children[i] as HTMLElement).style.opacity = String(GAP_DOT_REST + (1 - GAP_DOT_REST) * on);
            }
          }
        } else {
          const spans = spansOf(sung);
          const words = wordsOf(line, sung);
          for (let i = 0; i < words.length; i++) {
            const span = spans[i];
            if (!span) continue;
            const word = words[i];
            const held = word.endMs - word.startMs >= GLOW_MIN_MS;
            if (full) {
              const p = wordProgress(word, at);
              if (p !== drawn[i]) {
                drawn[i] = p;
                // A feathered edge travelling across the word: lit behind it, unsung ahead.
                const edge = -feather / 2 + p * (widths[i] + feather);
                span.style.setProperty('--a', `${(edge - feather / 2).toFixed(1)}px`);
                span.style.setProperty('--b', `${(edge + feather / 2).toFixed(1)}px`);
              }
              // Only the lead voice glows: the glow marks what's sung at you.
              if (held && i < line.words.length) {
                const on = p > 0 && at < word.endMs;
                if (on !== span.classList.contains('glow')) span.classList.toggle('glow', on);
              }
            } else if (at >= word.startMs) {
              if (!lit[i]) {
                lit[i] = true;
                const fade = Math.min(Math.max(word.endMs - word.startMs, WORD_FADE_MIN_MS), WORD_FADE_MAX_MS);
                // Colour over the word's fade; the glow over its own, in and out.
                span.style.transitionDuration = `${fade}ms, ${GLOW_FADE_MS}ms`;
                span.classList.add('lit');
                if (held && at < word.endMs) span.classList.add('glow');
              } else if (held && at >= word.endMs && span.classList.contains('glow')) {
                span.classList.remove('glow');
              }
            }
          }
        }
      }

      if (full) {
        // Each word rises as it lands and settles back once past, carrying on after its line
        // hands over until the last one is down.
        lifting = lifting.filter((index) => {
          const line = lines[index];
          const spans = wordRefs.current[index] || [];
          let moving = false;
          for (let i = 0; i < line.words.length; i++) {
            const span = spans[i];
            if (!span) continue;
            const lift = wordLift(line.words[i], at);
            if (lift > 0.005) moving = true;
            const y = lift > 0.005 ? `translateY(${(-lift * risePx).toFixed(2)}px)` : '';
            if (span.style.transform !== y) span.style.transform = y;
          }
          return moving || index === sung;
        });
        // A backing vocal opens just before it's sung and folds away once it's done.
        for (let index = 0; index < lines.length; index++) {
          const back = lines[index].background;
          const box = backBoxes.current[index];
          if (!back || !box) continue;
          const words = back.words;
          const due = words.length
            ? at >= words[0].startMs - BACKING_LEAD_MS && at < words[words.length - 1].endMs
            : index === shownFocus;
          if (due === !!backOpen[index]) continue;
          backOpen[index] = due;
          const inner = box.firstElementChild as HTMLElement | null;
          box.style.height = due && inner ? `${inner.offsetHeight}px` : '0px';
          box.classList.toggle('open', due);
        }
      }
      frame = requestAnimationFrame(tick);
    };
    frame = requestAnimationFrame(tick);
    return () => {
      cancelAnimationFrame(frame);
      settle(sung);
      for (const index of lifting) for (const span of wordRefs.current[index] || []) if (span) span.style.transform = '';
      for (const box of backBoxes.current) {
        if (!box) continue;
        box.style.height = '';
        box.classList.remove('open');
      }
    };
  }, [lines, synced, fontPx, full, subLines]);

  // Keep the line the panel is on about a third of the way down.
  useEffect(() => {
    const line = lineRefs.current[Math.max(focus, 0)];
    if (!line || !column.current) return;
    const y = Math.max(0, line.offsetTop - column.current.clientHeight * 0.3);
    setScroll((prev) => (prev.y === y ? prev : { y, down: y >= prev.y }));
  }, [focus, lines, fontPx]);

  if (lines.length === 0) {
    return (
      <div class="fp-pane fp-lyrics-empty">
        <p>{loading ? t('lookingLyrics') : t('noLyrics')}</p>
      </div>
    );
  }

  const ease = full ? FULL_EASE : LIGHT_EASE;
  const settleMs = full ? runMs : LIGHT_SETTLE_MS;

  /** Where a row sits: its fade and blur, the shared scroll, and in Full its size and lateness. */
  const rowStyle = (index: number, end: boolean) => {
    const distance = synced ? Math.min(Math.abs(index - Math.max(focus, 0)), FALLOFF_ALPHA.length - 1) : 0;
    const above = synced ? Math.min(Math.max(focus - index, 0), SUNG_BLUR_PX.length - 1) : 0;
    const blur = SUNG_BLUR_PX[above];
    const behind = scroll.down ? index - focus : focus - index;
    const delay = full && synced ? Math.min(Math.max(behind, 0), STAGGER_STEPS) * STAGGER_FRACTION * settleMs : 0;
    const scale = full && synced && index !== focus ? ` scale(${INACTIVE_SCALE})` : '';
    const timing = `${Math.round(settleMs)}ms ${ease} ${Math.round(delay)}ms`;
    return {
      opacity: synced ? (index < focus ? SUNG_ALPHA[Math.min(focus - index, SUNG_ALPHA.length - 1)] : FALLOFF_ALPHA[distance]) : 0.85,
      filter: blur > 0 ? `blur(${blur}px)` : 'none',
      transform: `translateY(${-scroll.y}px)${scale}`,
      transformOrigin: end ? 'right center' : 'left center',
      transition: `transform ${timing}, opacity ${timing}, filter ${timing}`,
    };
  };

  return (
    <div class="fp-pane fp-lyrics" ref={column} style={{ fontSize: `${fontPx}px` }}>
      {lines.map((line, index) => {
        // Colour follows the singing; 'active' follows the panel, which sets off a moment early.
        const tone = !synced ? 'plain' : index < sungLine ? 'past' : index === sungLine ? 'singing' : 'future';
        const state = `${tone} ${synced && index === focus ? 'active' : ''}`;
        const end = line.alignment === 'end';
        const align = end ? 'fp-line-end' : '';
        if (isGap(line) && synced) {
          return (
            <div key={`gap-${index}`} ref={(el) => { lineRefs.current[index] = el; }}
              class={`fp-line fp-gap ${state} ${align}`} style={rowStyle(index, end)}>
              <span /><span /><span />
            </div>
          );
        }
        if (!wordRefs.current[index]) wordRefs.current[index] = [];
        const backing = line.background ? (
          <div class="fp-background-vocal">
            {line.background.words.length > 0 && synced ? (
              (() => {
                if (!backRefs.current[index]) backRefs.current[index] = [];
                return line.background.words.map((word, wi) => {
                  // Backing vocals come in parentheses; the softer, smaller line says it already.
                  const text = word.text.replace(/[()]/g, '').trim();
                  return text ? (
                    <Fragment key={wi}>
                      <span class="fp-word" ref={(el) => { backRefs.current[index][wi] = el; }}>{text}</span>{' '}
                    </Fragment>
                  ) : null;
                });
              })()
            ) : (
              line.background.text.replace(/[()]/g, '').trim()
            )}
          </div>
        ) : null;
        const sub = subLineFor(index);
        const subBlock = sub ? (
          <div class="fp-sub-line">
            {sub.words.length > 0 && synced ? (
              (() => {
                if (!subRefs.current[index]) subRefs.current[index] = [];
                const textRows = sub.text.split('\n').map((r) => r.trim()).filter(Boolean);
                const rowCounts = textRows.map((r) => r.split(/\s+/).filter(Boolean).length);
                const totalExpected = rowCounts.reduce((a, b) => a + b, 0);
                if (rowCounts.length > 1 && totalExpected === sub.words.length) {
                  let offset = 0;
                  return rowCounts.map((count, ri) => {
                    const start = offset;
                    offset += count;
                    return (
                      <div class="fp-sub-row" key={ri}>
                        {sub.words.slice(start, start + count).map((word, j) => {
                          const wi = start + j;
                          return (
                            <Fragment key={wi}>
                              <span class="fp-word" ref={(el) => { subRefs.current[index][wi] = el; }}>{word.text}</span>{' '}
                            </Fragment>
                          );
                        })}
                      </div>
                    );
                  });
                }
                return sub.words.map((word, wi) => (
                  <Fragment key={wi}>
                    <span class="fp-word" ref={(el) => { subRefs.current[index][wi] = el; }}>{word.text}</span>{' '}
                  </Fragment>
                ));
              })()
            ) : (
              sub.text
            )}
          </div>
        ) : null;
        return (
          <div key={`${line.timeMs}-${index}`} ref={(el) => { lineRefs.current[index] = el; }}
            class={`fp-line ${state} ${align}`} style={rowStyle(index, end)}>
            {line.words.length > 0 && synced ? (
              line.words.map((word, wi) => (
                <Fragment key={wi}>
                  <span class="fp-word" ref={(el) => { wordRefs.current[index][wi] = el; }}>{word.text}</span>{' '}
                </Fragment>
              ))
            ) : (
              line.text
            )}
            {subBlock}
            {backing ? (
              <div class="fp-back" ref={(el) => { backBoxes.current[index] = el; }}>{backing}</div>
            ) : null}
          </div>
        );
      })}
      {source ? (
        <div class="fp-lyrics-source" style={{ transform: `translateY(${-scroll.y}px)`, transition: `transform ${Math.round(settleMs)}ms ${ease}` }}>
          {t('lyricsFrom', { source })}
        </div>
      ) : null}
    </div>
  );
}

// ---------------------------------------------------------------------------
// Queue
// ---------------------------------------------------------------------------

function QueuePane({ player }: { player: PlayerState }) {
  const upcoming = player.queue.slice(player.queueIndex, player.queueIndex + 50);
  return (
    <div class="fp-pane fp-queue">
      <div class="fp-queue-title">{t('playingNext')}</div>
      {upcoming.map((item, i) => {
        const index = player.queueIndex + i;
        return (
          <button
            key={`${item.videoId}-${index}`}
            class={`fp-queue-row focusable ${i === 0 ? 'current' : ''}`}
          >
            {item.thumbnailUrl ? <img src={hiRes(item.thumbnailUrl, 120)} alt="" /> : <span class="fp-queue-blank" />}
            <span class="fp-queue-text">
              <span class="fp-queue-name">{item.title}</span>
              <span class="fp-queue-artist">{item.artist}</span>
            </span>
          </button>
        );
      })}
    </div>
  );
}
