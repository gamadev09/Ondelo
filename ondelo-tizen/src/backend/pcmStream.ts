/**
 * Plays the live WAV stream a phone or computer casts (44.1 kHz, 16-bit, stereo PCM) through
 * Web Audio instead of an <audio> element.
 *
 * A T4300's media player stalls on an endless WAV, the more so while the animated cover's
 * video holds the TV's media hardware: it took three seconds of the stream and never
 * played. Web Audio needs none of that. The stream is read as it arrives, turned into
 * short buffers and scheduled back to back a moment ahead, so the TV plays almost live and
 * knows to the millisecond how far into the stream its speakers are ([currentTime]).
 */

const SAMPLE_RATE = 44_100;
const BYTES_PER_FRAME = 4;
const WAV_HEADER_BYTES = 44;
/** About a tenth of a second per buffer. */
const FRAMES_PER_BUFFER = 4410;
/** How far ahead of the speakers buffers are scheduled: room for Wi-Fi to hiccup. */
const LEAD_SEC = 0.35;

export class PcmStream {
  private ctx: AudioContext;
  private gain: GainNode;
  private controller: AbortController | null = typeof AbortController !== 'undefined' ? new AbortController() : null;
  private closed = false;
  /** Bytes of PCM still waiting for a whole frame. */
  private carry = new Uint8Array(0);
  private headerLeft = WAV_HEADER_BYTES;
  /** Stream seconds scheduled so far. */
  private scheduledSec = 0;
  /** When, on the audio clock, the next buffer starts. */
  private nextAt = 0;
  /** The audio clock time at which stream second [baseStream] plays; moved on each underrun. */
  private baseCtx = 0;
  private baseStream = 0;
  private started = false;

  onPlaying: (() => void) | null = null;
  onEnded: (() => void) | null = null;

  constructor(private url: string, volume: number) {
    const Ctx = (window as any).AudioContext || (window as any).webkitAudioContext;
    this.ctx = new Ctx();
    this.gain = this.ctx.createGain();
    this.gain.gain.value = volume;
    this.gain.connect(this.ctx.destination);
    if (this.ctx.state === 'suspended') void this.ctx.resume();
    void this.read();
  }

  /** Seconds of the stream the speakers have played. */
  get currentTime(): number {
    if (!this.started) return 0;
    const at = this.baseStream + (this.ctx.currentTime - this.baseCtx);
    return Math.max(this.baseStream, Math.min(at, this.scheduledSec));
  }

  /** Whether sound is coming: false when the sender has stopped feeding (paused) or not yet started. */
  get paused(): boolean {
    return !this.started || this.ctx.currentTime > this.nextAt;
  }

  set volume(level: number) {
    this.gain.gain.value = level;
  }

  close() {
    if (this.closed) return;
    this.closed = true;
    if (this.controller) this.controller.abort();
    void this.ctx.close().catch(() => undefined);
  }

  private async read() {
    try {
      const res = await fetch(this.url, { signal: this.controller ? this.controller.signal : undefined });
      if (!res.ok || !res.body) throw new Error(`stream ${res.status}`);
      const reader = res.body.getReader();
      for (;;) {
        const { done, value } = await reader.read();
        if (done || this.closed) break;
        if (value) this.take(value);
      }
    } catch {
      // Dropped or closed; either way, done.
    }
    if (!this.closed && this.onEnded) this.onEnded();
  }

  private take(bytes: Uint8Array) {
    let data = bytes;
    if (this.headerLeft > 0) {
      const skip = Math.min(this.headerLeft, data.length);
      this.headerLeft -= skip;
      data = data.subarray(skip);
    }
    if (this.carry.length > 0) {
      const joined = new Uint8Array(this.carry.length + data.length);
      joined.set(this.carry, 0);
      joined.set(data, this.carry.length);
      data = joined;
    }
    const chunkBytes = FRAMES_PER_BUFFER * BYTES_PER_FRAME;
    let offset = 0;
    while (data.length - offset >= chunkBytes) {
      this.schedule(data, offset, FRAMES_PER_BUFFER);
      offset += chunkBytes;
    }
    this.carry = data.slice(offset);
  }

  private schedule(data: Uint8Array, offset: number, frames: number) {
    const buffer = this.ctx.createBuffer(2, frames, SAMPLE_RATE);
    const left = buffer.getChannelData(0);
    const right = buffer.getChannelData(1);
    const view = new DataView(data.buffer, data.byteOffset + offset, frames * BYTES_PER_FRAME);
    for (let i = 0; i < frames; i++) {
      left[i] = view.getInt16(i * 4, true) / 32768;
      right[i] = view.getInt16(i * 4 + 2, true) / 32768;
    }

    const now = this.ctx.currentTime;
    if (!this.started || this.nextAt < now) {
      // First sound, or the sender went quiet (paused, or the network fell behind): start again
      // a moment ahead, and from here the speakers are at this stream second.
      this.nextAt = now + LEAD_SEC;
      this.baseCtx = this.nextAt;
      this.baseStream = this.scheduledSec;
      if (!this.started) {
        this.started = true;
        if (this.onPlaying) this.onPlaying();
      }
    }
    const source = this.ctx.createBufferSource();
    source.buffer = buffer;
    source.connect(this.gain);
    source.start(this.nextAt);
    this.nextAt += frames / SAMPLE_RATE;
    this.scheduledSec += frames / SAMPLE_RATE;
  }
}
