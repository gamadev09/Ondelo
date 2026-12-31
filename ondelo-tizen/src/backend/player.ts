import { PcmStream } from './pcmStream';
import type { LyricLine, PlayerState, Song } from './models';


type Listener = (state: PlayerState) => void;

const BRIDGE_PORT = 8767;
const TICK_MS = 250;
const RECONNECT_MS = 1500;
const MAX_RECONNECT_ATTEMPTS = 10;

/** A command from the phone: what's playing, and where in the stream it is. */
export interface PhoneTrack {
  videoId?: string;
  title?: string;
  artist?: string;
  album?: string;
  durationMs?: number;
  artworkUrl?: string;
}

export interface PhoneSync {
  videoId?: string;
  positionMs: number;
  durationMs?: number;
  playing: boolean;
  /** How far into the stream the phone had sent when it was at [positionMs]. */
  streamSec: number;
}

/** A song that starts at [streamSec] of the stream: shown when the TV's speakers get there. */
interface PendingTrack {
  streamSec: number;
  song: Song;
}

/**
 * Ondelo TV as the phone's speaker and screen.
 *
 * The phone plays; this plays what it hears, the live WAV stream the phone serves to any
 * DLNA renderer (DlnaController on the phone), and shows the song. The TV can't stream
 * YouTube itself: googlevideo stops a TV's own requests at 1 MiB, and no token a TV web app
 * can get changes that.
 *
 * Lyrics need the song's position, and the stream is buffered by however much the TV likes,
 * so the phone sends sync points instead: "at stream second S, the song was at P". The TV
 * counts on from its own playback clock, P + (currentTime - S), which holds however far
 * behind the phone it is playing. A new song is shown when the stream reaches where it
 * starts, not when the phone skips to it seconds of buffer earlier.
 */
class TizenPlayer {
  private state: PlayerState = {
    song: null,
    isPlaying: false,
    isLoading: false,
    position: { positionMs: 0, updatedAtMs: Date.now() },
    durationMs: 0,
    queue: [],
    queueIndex: -1,
  };
  private listeners = new Set<Listener>();
  private audio: PcmStream | null = null;
  private streamUrl: string | null = null;
  private volume = 1;
  private pending: PendingTrack[] = [];
  /** The last sync point for the song on screen. */
  private sync: PhoneSync | null = null;
  /** The last one for the song coming down the stream, for when it is shown. */
  private nextSync: PhoneSync | null = null;
  private tickTimer: number | null = null;
  private reconnectTimer: number | null = null;
  private reconnectAttempts = 0;
  private dismissedStream: { host: string; streamUrl: string } | null = null;

  subscribe(listener: Listener): () => void {
    this.listeners.add(listener);
    listener(this.state);
    return () => this.listeners.delete(listener);
  }

  private emit(patch: Partial<PlayerState>) {
    this.state = { ...this.state, ...patch };
    for (const l of this.listeners) l(this.state);
  }

  getState(): PlayerState {
    return this.state;
  }

  /** Whether the phone is playing to this TV. */
  get receiving(): boolean {
    return this.streamUrl !== null;
  }

  // ---- From the phone ----------------------------------------------------

  /** The phone or computer casting to this TV: where the TV's buttons go. */
  activeHost: string | null = null;

  start(streamUrl: string, track: PhoneTrack, volume: number | undefined, host: string) {
    if (this.dismissedStream && this.dismissedStream.host === host && this.dismissedStream.streamUrl === streamUrl) {
      return;
    }
    this.dismissedStream = null;
    this.reconnectAttempts = 0;
    this.stopAudio();
    this.activeHost = host;
    this.streamUrl = streamUrl;
    if (typeof volume === 'number') this.volume = clamp01(volume);
    this.pending = [];
    this.sync = null;
    this.nextSync = null;
    const song = songOf(track);
    this.emit({
      song,
      isLoading: true,
      isPlaying: false,
      error: undefined,
      position: { positionMs: 0, updatedAtMs: Date.now() },
      durationMs: song ? song.durationMs || 0 : 0,
      queue: song ? [song] : [],
      queueIndex: song ? 0 : -1,
      subLyrics: null,
    });
    this.connect();
    this.startTick();
  }

  track(track: PhoneTrack, streamSec: number) {
    const song = songOf(track);
    if (!song) return;
    this.pending.push({ streamSec, song });
  }

  syncTo(sync: PhoneSync) {
    // Play and pause need nothing here: a paused sender stops feeding the stream, and the TV
    // falls quiet with it.
    const shown = this.state.song;
    if (shown && sync.videoId && sync.videoId !== shown.videoId) {
      // A sync for a song still on its way down the stream: it applies once that song is shown.
      if (this.pending.some((p) => p.song.videoId === sync.videoId)) this.nextSync = sync;
      return;
    }
    this.sync = sync;
    const patch: Partial<PlayerState> = { isPlaying: sync.playing };
    if (sync.durationMs && sync.durationMs > 0) patch.durationMs = sync.durationMs;
    this.emit({ ...patch, position: { positionMs: this.positionNow(), updatedAtMs: Date.now() } });
  }

  setSubLyrics(videoId: string, lines: LyricLine[]) {
    this.emit({ subLyrics: lines.length > 0 ? { videoId, lines } : null });
  }

  setVolume(level: number) {
    this.volume = clamp01(level);
    if (this.audio) this.audio.volume = this.volume;
  }

  stopByUser() {
    if (this.activeHost && this.streamUrl) {
      this.dismissedStream = { host: this.activeHost, streamUrl: this.streamUrl };
    }
    this.stop();
  }

  clearDismissed(host: string) {
    if (this.dismissedStream && this.dismissedStream.host === host) {
      this.dismissedStream = null;
    }
  }

  stop() {
    this.activeHost = null;
    this.streamUrl = null;
    this.reconnectAttempts = 0;
    this.stopAudio();
    this.stopTick();
    this.pending = [];
    this.sync = null;
    this.nextSync = null;
    this.emit({ song: null, isPlaying: false, isLoading: false, error: undefined, queue: [], queueIndex: -1, subLyrics: null });
  }

  // ---- The TV's own buttons: sent to the phone, which owns the player ----

  togglePlay() {
    this.command('toggle');
  }

  play() {
    this.command('play');
  }

  pause() {
    this.command('pause');
  }

  next() {
    this.command('next');
  }

  previous() {
    this.command('previous');
  }

  seekTo(ms: number) {
    const clamped = Math.max(0, ms);
    this.command('seek', clamped);
    this.emit({ position: { positionMs: clamped, updatedAtMs: Date.now() } });
  }

  private command(action: string, positionMs?: number) {
    const host = this.activeHost;
    if (!host) return;
    void fetch(`http://${host}:${BRIDGE_PORT}/remote/command`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(positionMs === undefined ? { action } : { action, positionMs }),
    }).catch(() => undefined);
  }

  // ---- The stream --------------------------------------------------------

  private connect() {
    const url = this.streamUrl;
    if (!url) return;
    const audio = new PcmStream(url, this.volume);
    this.audio = audio;
    audio.onPlaying = () => {
      if (audio === this.audio) {
        this.reconnectAttempts = 0;
        this.emit({ isLoading: false, error: undefined });
      }
    };
    audio.onEnded = () => {
      if (audio !== this.audio || !this.streamUrl) return;
      this.reconnectAttempts += 1;
      if (this.reconnectAttempts > MAX_RECONNECT_ATTEMPTS) {
        this.stop();
        return;
      }
      // A dropped stream starts again from its beginning: the old sync points no longer fit.
      this.stopAudio();
      this.pending = [];
      this.sync = null;
      this.nextSync = null;
      this.reconnectTimer = window.setTimeout(() => {
        this.reconnectTimer = null;
        this.connect();
      }, RECONNECT_MS);
    };
  }

  private stopAudio() {
    if (this.reconnectTimer !== null) {
      window.clearTimeout(this.reconnectTimer);
      this.reconnectTimer = null;
    }
    const audio = this.audio;
    this.audio = null;
    if (!audio) return;
    audio.onPlaying = null;
    audio.onEnded = null;
    audio.close();
  }
  /** Where the song on screen is now, by the TV's own playback clock. */
  private positionNow(): number {
    const sync = this.sync;
    if (!sync || !this.audio) return this.state.position.positionMs;
    return Math.max(0, Math.round(sync.positionMs + (this.audio.currentTime - sync.streamSec) * 1000));
  }

  private startTick() {
    this.stopTick();
    this.tickTimer = window.setInterval(() => this.tick(), TICK_MS);
  }

  private stopTick() {
    if (this.tickTimer !== null) {
      window.clearInterval(this.tickTimer);
      this.tickTimer = null;
    }
  }

  private tick() {
    const audio = this.audio;
    if (!audio) return;
    const heard = audio.currentTime;
    // A song whose start the speakers have reached is the one on screen now.
    let next: PendingTrack | null = null;
    while (this.pending.length > 0 && this.pending[0].streamSec <= heard + 0.05) {
      next = this.pending.shift()!;
    }
    if (next) {
      const sync = this.nextSync && this.nextSync.videoId === next.song.videoId ? this.nextSync : null;
      this.sync = sync;
      this.nextSync = null;
      this.emit({
        song: next.song,
        durationMs: next.song.durationMs || 0,
        queue: [next.song],
        queueIndex: 0,
        position: { positionMs: sync ? this.positionNow() : 0, updatedAtMs: Date.now() },
      });
      return;
    }
    if (this.sync && !audio.paused) {
      this.emit({ position: { positionMs: this.positionNow(), updatedAtMs: Date.now() } });
    }
  }
}

function songOf(track: PhoneTrack): Song | null {
  if (!track.videoId && !track.title) return null;
  return {
    videoId: String(track.videoId || track.title),
    title: String(track.title || 'Unknown'),
    artist: String(track.artist || ''),
    albumName: track.album ? String(track.album) : undefined,
    thumbnailUrl: track.artworkUrl ? String(track.artworkUrl) : undefined,
    durationMs: typeof track.durationMs === 'number' && track.durationMs > 0 ? track.durationMs : undefined,
  };
}

function clamp01(value: number): number {
  return Math.min(1, Math.max(0, value));
}

export const tizenPlayer = new TizenPlayer();
