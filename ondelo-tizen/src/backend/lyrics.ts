import type { LyricLine, LyricsResult, LyricWord } from './models';
import {
  LyricsQuery, finalized, lineAlignments, parseEnhancedLrc, parseLrc, parseProviderLyrics, parseTtml, wordsFromRuns,
} from './lyricsParsers';

/**
 * Synthesizes monotonic syllable-weighted word timings for line-synced lyrics
 * when no real word-synced provider matched.
 */
export function synthesizeWordSync(lines: LyricLine[], trackDurationMs = 0): LyricLine[] {
  if (!lines.some((l) => l.text.trim().length > 0 && l.timeMs > 0)) return lines;

  return lines.map((line, index) => {
    if (!line.text.trim() || line.words.length > 0 || line.timeMs <= 0) return line;
    const nextStart = lines.slice(index + 1).find((l) => l.timeMs > line.timeMs)?.timeMs;
    const rawEnd = line.sungUntilMs && line.sungUntilMs > line.timeMs + 150
      ? line.sungUntilMs
      : nextStart && nextStart > line.timeMs + 150
        ? nextStart
        : trackDurationMs > line.timeMs + 150
          ? Math.min(trackDurationMs, line.timeMs + 4000)
          : line.timeMs + 3200;

    const span = Math.max(400, Math.min(8000, rawEnd - line.timeMs - 100));
    const tokens = line.text.trim().split(/\s+/).filter(Boolean);
    if (tokens.length === 0) return line;

    const weights = tokens.map((t) => Math.max(1, t.length));
    const total = weights.reduce((a, b) => a + b, 0);
    let cursor = line.timeMs;
    let acc = 0;

    const words: LyricWord[] = tokens.map((text, i) => {
      acc += weights[i];
      const endMs = i === tokens.length - 1
        ? line.timeMs + span
        : Math.max(cursor + 20, Math.round(line.timeMs + (span * acc) / total));
      const word: LyricWord = { startMs: cursor, endMs, text };
      cursor = endMs;
      return word;
    });

    return { ...line, words };
  });
}

// ---------------------------------------------------------------------------
// Providers, translated from the Swift app's LyricsProviders.swift. Same order as every other
// Sonora app: Unison (synced by hand) first, then BetterLyrics.
// ---------------------------------------------------------------------------

interface Query {
  title: string;
  artist: string;
  primaryArtist: string;
  album?: string;
  seconds: number;
}

const TIMEOUT_MS = 8000;

async function get(base: string, query: Record<string, string | undefined>): Promise<string | undefined> {
  const params = Object.keys(query)
    .filter((key) => query[key])
    .sort()
    .map((key) => `${encodeURIComponent(key)}=${encodeURIComponent(query[key] as string)}`)
    .join('&');
  const controller = typeof AbortController !== 'undefined' ? new AbortController() : undefined;
  const timer = controller ? window.setTimeout(() => controller.abort(), TIMEOUT_MS) : undefined;
  try {
    const res = await fetch(params ? `${base}?${params}` : base, { signal: controller?.signal });
    return res.ok ? await res.text() : undefined;
  } catch {
    return undefined;
  } finally {
    if (timer !== undefined) window.clearTimeout(timer);
  }
}

async function getJson(base: string, query: Record<string, string | undefined>): Promise<any> {
  const text = await get(base, query);
  if (!text) return undefined;
  try {
    return JSON.parse(text);
  } catch {
    return undefined;
  }
}

const seconds = (q: Query) => (q.seconds > 0 ? String(q.seconds) : undefined);

async function unison(q: Query): Promise<LyricLine[] | undefined> {
  const json = await getJson('https://unison.boidu.dev/lyrics', { song: q.title, artist: q.artist, album: q.album, duration: seconds(q) });
  if (json?.success !== true) return undefined;
  const data = json.data ?? {};
  const text: unknown = data.lyrics;
  if (typeof text !== 'string' || !text.trim()) return undefined;
  let lines: LyricLine[];
  if (String(data.format ?? '').toLowerCase() === 'ttml') lines = parseTtml(text);
  else if (String(data.syncType ?? '').toLowerCase() === 'plain') {
    lines = text.split(/\r?\n/).map((x) => x.trim()).filter(Boolean).map((x) => ({ timeMs: 0, text: x, words: [] }));
  } else {
    const enhanced = parseEnhancedLrc(text);
    lines = enhanced.length ? enhanced : parseLrc(text);
  }
  return lines.length ? lines : undefined;
}

async function betterLyrics(q: Query): Promise<LyricLine[] | undefined> {
  const body = await get('https://lyrics-api.boidu.dev/getLyrics', { s: q.title, a: q.artist, d: seconds(q), al: q.album });
  return body ? parseProviderLyrics(body) : undefined;
}

const VERSION_WORDS = ['live', 'remix', 'remixed', 'mix', 'acoustic', 'unplugged', 'instrumental', 'karaoke', 'cappella',
  'acapella', 'demo', 'edit', 'version', 'cover', 'sped', 'slowed', 'reverb', 'nightcore', 'lofi', 'orchestral', 'extended'];
const BRACKETED = /[(\[][^)\]]*[)\]]/g;

function core(title: string): string {
  const stripped = title.replace(BRACKETED, ' ');
  const value = LyricsQuery.normalized(stripped.split(' - ')[0]);
  return value || LyricsQuery.normalized(title);
}

function versionOf(title: string): string {
  let extras = (title.match(BRACKETED) || []).join(' ');
  const dash = title.indexOf(' - ');
  if (dash >= 0) extras += ' ' + title.slice(dash + 3);
  return LyricsQuery.normalized(extras).split(' ').filter((w) => VERSION_WORDS.indexOf(w) >= 0).sort().join(' ');
}

function artistSet(artist: string): string[] {
  return artist.split(/\s*(?:,|&|;|\/|\s+and\s+|\s+x\s+|\s+with\s+|\s+feat\.?\s+|\s+ft\.?\s+)\s*/i)
    .map(LyricsQuery.normalized).filter(Boolean);
}

/** Apple TTML by ISRC: find the exact recording in lrc.red's catalogue, then fetch its TTML. */
async function lrcRed(q: Query): Promise<LyricLine[] | undefined> {
  const search = await getJson('https://lrc.red/search.json', { q: `${q.title} ${q.artist}` });
  const hits: any[] = Array.isArray(search?.hits) ? search.hits : [];
  const wantedTitle = core(q.title);
  const wantedVersion = versionOf(q.title);
  const wantedArtists = artistSet(q.artist);
  const distance = (hit: any) => (q.seconds > 0 && typeof hit.duration === 'number' ? Math.abs(hit.duration - q.seconds) : 0);
  const matches = hits.filter((hit) =>
    typeof hit.title === 'string' && typeof hit.isrc === 'string' && /^[A-Z]{2}[A-Z0-9]{3}\d{7}$/.test(hit.isrc) &&
    core(hit.title) === wantedTitle && versionOf(hit.title) === wantedVersion &&
    (wantedArtists.length === 0 || artistSet(String(hit.artist ?? '')).some((a) => wantedArtists.indexOf(a) >= 0)) &&
    distance(hit) <= 3);
  matches.sort((a, b) => distance(a) - distance(b));
  if (!matches[0]) return undefined;
  const ttml = await get(`https://lrc.red/s/${matches[0].isrc}.ttml`, {});
  const lines = ttml ? parseTtml(ttml) : [];
  return lines.length ? lines : undefined;
}

const LYRICS_PLUS_MIRRORS = [
  'https://lyricsplus.binimum.org',
  'https://lyricsplus.prjktla.my.id',
  'https://lyricsplus.atomix.one',
  'https://lyricsplus.prjktla.workers.dev',
  'https://lyricsplus-seven.vercel.app',
  'https://lyrics-plus-backend.vercel.app',
];

function parseLyricsPlus(response: any): LyricLine[] {
  const types: Record<string, string> = {};
  const agents = response?.metadata?.agents;
  if (agents && typeof agents === 'object') {
    for (const id of Object.keys(agents)) {
      const agent = agents[id];
      if (agent && typeof agent.type === 'string') types[agent.alias || id] = agent.type;
    }
  }
  const sung: Array<{ line: LyricLine; singer?: string }> = [];
  for (const line of Array.isArray(response?.lyrics) ? response.lyrics : []) {
    if (typeof line?.time !== 'number') continue;
    const runs = (Array.isArray(line.syllabus) ? line.syllabus : [])
      .filter((s: any) => typeof s?.text === 'string' && typeof s?.time === 'number')
      .map((s: any) => ({ startMs: s.time, endMs: s.time + (s.duration || 0), raw: s.text }));
    const words = wordsFromRuns(runs, true);
    const singer = line.element?.singer;
    if (words.length) {
      sung.push({ line: { timeMs: Math.min(line.time, words[0].startMs), text: words.map((w) => w.text).join(' '), words }, singer });
    } else if (typeof line.text === 'string' && line.text.trim()) {
      const duration = line.duration || 0;
      sung.push({ line: { timeMs: line.time, text: line.text.trim(), words: [], sungUntilMs: duration > 0 ? line.time + duration : undefined }, singer });
    }
  }
  sung.sort((a, b) => a.line.timeMs - b.line.timeMs);
  const sides = lineAlignments(sung.map((entry) => entry.singer), types);
  return finalized(sung.map((entry, index) => ({ ...entry.line, alignment: sides[index] })));
}

/** Every mirror at once; the first one with an answer wins. */
function lyricsPlus(q: Query): Promise<LyricLine[] | undefined> {
  return new Promise((resolve) => {
    let pending = LYRICS_PLUS_MIRRORS.length;
    let done = false;
    for (const host of LYRICS_PLUS_MIRRORS) {
      getJson(`${host}/v2/lyrics/get`, { title: q.title, artist: q.artist, duration: seconds(q), album: q.album })
        .then((json) => {
          const lines = json ? parseLyricsPlus(json) : [];
          if (!done && lines.length) {
            done = true;
            resolve(lines);
          }
        })
        .catch(() => undefined)
        .then(() => {
          pending -= 1;
          if (pending === 0 && !done) resolve(undefined);
        });
    }
  });
}

async function lrcLib(q: Query): Promise<LyricsResult | undefined> {
  const title = q.title.replace(/\s*[(\[].*?[)\]]\s*/g, ' ').trim() || q.title;
  const artist = q.primaryArtist.split(/[,&]/)[0].trim() || q.primaryArtist;
  const fromHit = (hit: any): LyricsResult | undefined => {
    if (typeof hit?.syncedLyrics === 'string' && hit.syncedLyrics.trim()) {
      const lines = parseLrc(hit.syncedLyrics);
      if (lines.length) return { lines, source: 'LRCLIB' };
    }
    if (typeof hit?.plainLyrics === 'string' && hit.plainLyrics.trim()) {
      const lines = hit.plainLyrics.split(/\r?\n/).map((x: string) => x.trim()).filter(Boolean)
        .map((text: string) => ({ timeMs: 0, text, words: [] }));
      if (lines.length) return { lines, source: 'LRCLIB' };
    }
    return undefined;
  };
  if (q.seconds > 0) {
    const exact = fromHit(await getJson('https://lrclib.net/api/get', { track_name: title, artist_name: artist, duration: String(q.seconds) }));
    if (exact) return exact;
  }
  const hits = await getJson('https://lrclib.net/api/search', { track_name: title, artist_name: artist });
  const near = (Array.isArray(hits) ? hits : []).filter((hit: any) =>
    q.seconds <= 0 || typeof hit?.duration !== 'number' || Math.abs(hit.duration - q.seconds) <= 6);
  const synced = near.find((hit: any) => typeof hit?.syncedLyrics === 'string' && hit.syncedLyrics.trim());
  return fromHit(synced ?? near[0]);
}

// ---------------------------------------------------------------------------
// Picking the best answer
// ---------------------------------------------------------------------------

interface Provider {
  name: string;
  wordSynced: boolean;
  fetch: (q: Query) => Promise<LyricLine[] | LyricsResult | undefined>;
}

const PROVIDERS: Provider[] = [
  { name: 'Unison', wordSynced: true, fetch: unison },
  { name: 'BetterLyrics', wordSynced: true, fetch: betterLyrics },
  { name: 'lrc.red', wordSynced: true, fetch: lrcRed },
  { name: 'LyricsPlus', wordSynced: true, fetch: lyricsPlus },
  { name: 'LRCLIB', wordSynced: false, fetch: lrcLib },
];

/** 2 word-by-word, 1 line-by-line, 0 plain text. */
function tier(lines: LyricLine[]): number {
  if (lines.some((l) => l.words.length > 0)) return 2;
  return lines.some((l) => l.timeMs > 0) ? 1 : 0;
}

const cache: Record<string, LyricsResult> = {};

/**
 * Asks every provider at once. The first usable answer goes to `onUpdate` straight away; the search
 * ends as soon as nothing still running could beat the best answer so far. Word-synced beats
 * line-synced beats plain, and a tie goes to the earlier provider. Same rules as the Swift app.
 */
async function pick(q: Query, preferWordSync: boolean, onUpdate?: (found: LyricsResult) => void): Promise<LyricsResult | undefined> {
  const sequence = preferWordSync
    ? PROVIDERS.filter((p) => p.wordSynced).concat(PROVIDERS.filter((p) => !p.wordSynced))
    : PROVIDERS;
  const score = (found: LyricsResult) => (preferWordSync ? tier(found.lines) : Math.min(tier(found.lines), 1));
  const best = (provider: Provider) => (preferWordSync && provider.wordSynced ? 2 : 1);

  return new Promise((resolve) => {
    const results: Array<LyricsResult | undefined> = sequence.map(() => undefined);
    const done = sequence.map(() => false);
    let shownTier = -1;
    let settled = false;

    const decide = () => {
      if (settled) return;
      let leader = -1;
      for (let i = 0; i < results.length; i++) {
        const found = results[i];
        if (found && (leader < 0 || score(found) > score(results[leader] as LyricsResult))) leader = i;
      }
      if (leader < 0) {
        if (done.every(Boolean)) {
          settled = true;
          resolve(undefined);
        }
        return;
      }
      const leaderScore = score(results[leader] as LyricsResult);
      const beatable = sequence.some((provider, j) =>
        !done[j] && (best(provider) > leaderScore || (best(provider) === leaderScore && j < leader)));
      if (!beatable) {
        settled = true;
        resolve(results[leader]);
      }
    };

    sequence.forEach((provider, index) => {
      provider.fetch(q)
        .catch(() => undefined)
        .then((answer) => {
          done[index] = true;
          const found: LyricsResult | undefined = !answer ? undefined
            : Array.isArray(answer) ? { lines: answer, source: provider.name } : answer;
          if (found && found.lines.some((l) => l.text.length > 0)) {
            results[index] = found;
            if (!settled && tier(found.lines) > shownTier) {
              shownTier = tier(found.lines);
              onUpdate?.(found);
            }
          }
          decide();
        });
    });
  });
}

/**
 * The best lyrics for a song. Line-only lyrics get word timings spread over each line when
 * `prioritizeWordSync` is on, as before.
 */
export async function fetchLyrics(
  title: string,
  artist: string,
  durationMs: number,
  prioritizeWordSync = true,
  album?: string,
  onUpdate?: (found: LyricsResult) => void,
): Promise<LyricsResult | undefined> {
  const q: Query = {
    title: LyricsQuery.title(title),
    artist: LyricsQuery.artist(artist),
    primaryArtist: LyricsQuery.primaryArtist(artist),
    album: album || undefined,
    seconds: Math.round(Math.max(durationMs, 0) / 1000),
  };
  const key = `${q.title}|${q.artist}|${q.seconds}|${prioritizeWordSync}`;
  if (cache[key]) return cache[key];
  const finish = (found: LyricsResult): LyricsResult =>
    prioritizeWordSync && tier(found.lines) < 2 ? { ...found, lines: synthesizeWordSync(found.lines, durationMs) } : found;
  const found = await pick(q, prioritizeWordSync, onUpdate ? (early) => onUpdate(finish(early)) : undefined);
  if (!found) return undefined;
  cache[key] = finish(found);
  return cache[key];
}
