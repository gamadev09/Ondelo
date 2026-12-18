import type { Song } from './models';
import { tizenPlayer } from './player';
import { loadSettings } from './storage';

/**
 * A song's animated artwork (Apple's motion sleeve, a Spotify Canvas, Tidal's or the community
 * index's clip), looked up by the paired phone: it already knows how to find one, and the TV
 * can't make those calls itself. The clip is a public CDN link the TV plays directly.
 */
export interface CanvasClip {
  url: string;
  fallbackUrl?: string;
}

const BRIDGE_PORT = 8767;
const TIMEOUT_MS = 15_000;
const CACHE_SIZE = 60;

/** Per song: the clip, or null once it's known there is none. Misses are kept too, so a song
 * without one isn't asked about again every time the player opens. */
const cache = new Map<string, CanvasClip | null>();
const inFlight = new Map<string, Promise<CanvasClip | null>>();

export function cachedCanvas(videoId: string): CanvasClip | null | undefined {
  return cache.get(videoId);
}

export function fetchCanvas(song: Song): Promise<CanvasClip | null> {
  const known = cache.get(song.videoId);
  if (known !== undefined) return Promise.resolve(known);
  const pending = inFlight.get(song.videoId);
  if (pending) return pending;

  const request = lookup(song).then((clip) => {
    inFlight.delete(song.videoId);
    // A phone that wasn't reachable says nothing about the song: leave it to be asked again.
    if (clip !== undefined) {
      if (cache.size >= CACHE_SIZE) cache.delete(cache.keys().next().value as string);
      cache.set(song.videoId, clip);
    }
    return clip ?? null;
  });
  inFlight.set(song.videoId, request);
  return request;
}

/** The clip, null when the phone found none, undefined when the phone couldn't be asked. */
async function lookup(song: Song): Promise<CanvasClip | null | undefined> {
  // The device casting finds the clip; a paired phone when nothing is.
  const host = tizenPlayer.activeHost || loadSettings().phoneHost;
  if (!host || !song.title || !song.artist) return undefined;
  const params = [
    ['videoId', song.videoId],
    ['title', song.title],
    ['artist', song.artist],
    ['album', song.albumName || ''],
  ]
    .map(([k, v]) => `${k}=${encodeURIComponent(v)}`)
    .join('&');
  const controller = typeof AbortController !== 'undefined' ? new AbortController() : undefined;
  const timer = controller ? window.setTimeout(() => controller.abort(), TIMEOUT_MS) : undefined;
  try {
    const res = await fetch(`http://${host}:${BRIDGE_PORT}/canvas?${params}`, { signal: controller?.signal });
    if (res.status === 404) {
      // An old phone build has no /canvas route and answers 404 too, without "ok": not a verdict.
      const body = await res.json().catch(() => undefined);
      return body && body.error === 'No animated artwork' ? null : undefined;
    }
    if (!res.ok) return undefined;
    const body = await res.json();
    if (!body || typeof body.url !== 'string' || !body.url) return null;
    return { url: body.url, fallbackUrl: typeof body.fallbackUrl === 'string' ? body.fallbackUrl : undefined };
  } catch {
    return undefined;
  } finally {
    if (timer !== undefined) window.clearTimeout(timer);
  }
}
