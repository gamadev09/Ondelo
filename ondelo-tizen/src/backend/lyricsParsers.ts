import type { LyricAlignment, LyricLine, LyricSyllable, LyricWord } from './models';

/*
 * Lyrics formats, translated from the Swift app's LyricsParsers.swift / LyricsModel.swift:
 * Apple-style TTML, word-timed LRC, plain LRC and the JSON envelopes providers wrap them in.
 *
 * Kept to what the TV's browser (Chromium 69, Tizen 5.5) has: no matchAll, no Object.fromEntries,
 * no Promise.any.
 */

// ---------------------------------------------------------------------------
// Lines
// ---------------------------------------------------------------------------

export function lineEndMs(line: LyricLine): number | undefined {
  if (line.sungUntilMs !== undefined) return line.sungUntilMs;
  const last = line.words[line.words.length - 1];
  return last ? last.endMs : undefined;
}

export function isGap(line: LyricLine): boolean {
  return line.text.length === 0 && line.timeMs >= 0;
}

/** Sorted, with empty "gap" lines where the singing stops for 4 s or more. */
export function finalized(lines: LyricLine[], gaps = true): LyricLine[] {
  const sorted = lines
    .map((line, index) => ({ line, index }))
    .sort((a, b) => a.line.timeMs - b.line.timeMs || a.index - b.index)
    .map((entry) => entry.line);
  const out: LyricLine[] = [];
  const minGap = 4000;
  if (gaps && sorted.length > 0 && sorted[0].timeMs >= minGap) out.push({ timeMs: 0, text: '', words: [] });
  sorted.forEach((line, index) => {
    out.push(line);
    const next = sorted[index + 1];
    const end = lineEndMs(line);
    if (gaps && next && end !== undefined && next.timeMs - end >= minGap && end > line.timeMs) {
      out.push({ timeMs: end, text: '', words: [] });
    }
  });
  return out;
}

// ---------------------------------------------------------------------------
// Syllables into words
// ---------------------------------------------------------------------------

export interface TimedRun {
  startMs: number;
  endMs: number;
  raw: string;
}

function normalizedSyllables(parts: LyricSyllable[], length: number): LyricSyllable[] {
  const usable = parts
    .filter((p) => p.endChar > p.startChar && p.startChar < length)
    .sort((a, b) => a.startChar - b.startChar);
  if (usable.length < 2) return [];
  return usable.map((part, index) => ({
    startMs: part.startMs,
    endMs: Math.max(part.startMs, part.endMs),
    startChar: index === 0 ? 0 : part.startChar,
    endChar: index + 1 < usable.length ? usable[index + 1].startChar : length,
  }));
}

/** CJK, kana and Thai are written without spaces, so their syllables never glue into one word. */
function isUnspacedScript(char: string | undefined): boolean {
  if (!char) return false;
  const code = char.charCodeAt(0);
  return (code >= 0x3400 && code <= 0x9fff) || (code >= 0x3040 && code <= 0x30ff) ||
    (code >= 0x3000 && code <= 0x303f) || (code >= 0xff00 && code <= 0xffef) ||
    (code >= 0x0e00 && code <= 0x0e7f);
}

const isSpace = (char: string | undefined) => char !== undefined && /\s/.test(char);

export function wordsFromRuns(runs: TimedRun[], spacingIsExplicit = false): LyricWord[] {
  const glue = spacingIsExplicit || runs.some((run) => /\s/.test(run.raw));
  const words: LyricWord[] = [];
  let current = '';
  let parts: LyricSyllable[] = [];
  let start = 0;
  let end = 0;

  const flush = () => {
    if (current) {
      words.push({ startMs: start, endMs: Math.max(start, end), text: current, syllables: normalizedSyllables(parts, current.length) });
    }
    current = '';
    parts = [];
  };

  for (const run of runs) {
    const content = run.raw.trim();
    if (!content) {
      flush();
      continue;
    }
    const joins = glue && current.length > 0 && !isSpace(run.raw[0]) &&
      !isUnspacedScript(current[current.length - 1]) && !isUnspacedScript(content[0]);
    if (!joins) flush();
    if (!current) {
      start = run.startMs;
      end = run.startMs;
    }
    const from = current.length;
    current += content;
    const runEnd = Math.max(run.startMs, run.endMs);
    parts.push({ startMs: run.startMs, endMs: runEnd, startChar: from, endChar: current.length });
    end = Math.max(end, runEnd);
    if (!glue || isSpace(run.raw[run.raw.length - 1])) flush();
  }
  flush();
  return words;
}

/** Which side each line sits on in a duet. */
export function lineAlignments(singers: Array<string | undefined>, types: Record<string, string>): LyricAlignment[] {
  let left = true;
  let lastVoice: string | undefined;
  let rightward = 0;
  let placed = 0;
  const sides = singers.map((singer): LyricAlignment => {
    if (!singer) return 'start';
    const type = types[singer] || (singer === 'v1000' ? 'group' : singer === 'v2000' ? 'other' : 'person');
    placed += 1;
    if (type === 'group') return 'start';
    if (lastVoice === undefined) left = type !== 'other';
    else if (singer !== lastVoice) left = !left;
    lastVoice = singer;
    if (!left) rightward += 1;
    return left ? 'start' : 'end';
  });
  if (placed === 0 || rightward / placed < 0.85) return sides;
  return sides.map((side) => (side === 'start' ? 'end' : 'start'));
}

function withAlignments(sung: Array<{ line: LyricLine; singer?: string }>, types: Record<string, string>): LyricLine[] {
  sung.sort((a, b) => a.line.timeMs - b.line.timeMs);
  const sides = lineAlignments(sung.map((entry) => entry.singer), types);
  return finalized(sung.map((entry, index) => ({ ...entry.line, alignment: sides[index] })));
}

// ---------------------------------------------------------------------------
// TTML
// ---------------------------------------------------------------------------

function attribute(element: Element, qualified: string): string | undefined {
  const direct = element.getAttribute(qualified);
  if (direct) return direct;
  const local = qualified.split(':').pop() || qualified;
  for (let i = 0; i < element.attributes.length; i++) {
    const attr = element.attributes[i];
    if ((attr.localName === local || attr.name === local || attr.name.endsWith(':' + local)) && attr.value) return attr.value;
  }
  return undefined;
}

/** `12.345`, `1:02.5`, `0:01:02.500`, `1234ms`, `12.3s`. */
export function ttmlTime(value: string | undefined): number | undefined {
  let raw = value?.trim();
  if (!raw) return undefined;
  if (raw.endsWith('ms')) {
    const ms = Number(raw.slice(0, -2));
    return Number.isFinite(ms) ? Math.floor(ms) : undefined;
  }
  if (raw.endsWith('s')) raw = raw.slice(0, -1);
  const numbers = raw.split(':').map(Number);
  if (numbers.some((n) => !Number.isFinite(n))) return undefined;
  let seconds: number;
  if (numbers.length === 1) seconds = numbers[0];
  else if (numbers.length === 2) seconds = numbers[0] * 60 + numbers[1];
  else if (numbers.length === 3) seconds = numbers[0] * 3600 + numbers[1] * 60 + numbers[2];
  else return undefined;
  return Math.round(seconds * 1000);
}

type Piece = { text: string; begin?: number; end?: number };

function elementsByLocalName(root: Element | Document, local: string): Element[] {
  const found: Element[] = [];
  const all = root.getElementsByTagName('*');
  for (let i = 0; i < all.length; i++) if (all[i].localName === local) found.push(all[i]);
  return found;
}

function hasTimedChild(element: Element): boolean {
  for (let i = 0; i < element.children.length; i++) {
    const child = element.children[i];
    if (attribute(child, 'begin') !== undefined || hasTimedChild(child)) return true;
  }
  return false;
}

/** Timed leaves go to `backing` under an `x-bg` span, else to `out`; loose text always to `out`. */
function collect(node: Element, out: Piece[], backing: Piece[]): void {
  for (let i = 0; i < node.childNodes.length; i++) {
    const child = node.childNodes[i];
    if (child.nodeType === 3) {
      const text = child.nodeValue || '';
      if (text) out.push({ text });
      continue;
    }
    if (child.nodeType !== 1) continue;
    const element = child as Element;
    const role = attribute(element, 'ttm:role');
    if (role === 'x-translation' || role === 'x-roman') continue;
    const isBacking = role === 'x-bg';
    const begin = ttmlTime(attribute(element, 'begin'));
    const end = ttmlTime(attribute(element, 'end'));
    if (begin !== undefined && end !== undefined && !hasTimedChild(element)) {
      (isBacking ? backing : out).push({ text: element.textContent || '', begin, end });
    } else if (isBacking) {
      const sink: Piece[] = [];
      const nested: Piece[] = [];
      collect(element, sink, nested);
      backing.push(...sink, ...nested);
    } else {
      collect(element, out, backing);
    }
  }
}

function merge(pieces: Piece[]): LyricWord[] {
  const words: LyricWord[] = [];
  let current = '';
  let syllables: LyricSyllable[] = [];
  let start = 0;
  let end = 0;
  let timed = false;

  const flush = () => {
    const text = current.trim();
    current = '';
    if (text && timed) words.push({ startMs: start, endMs: end, text, syllables: normalizedSyllables(syllables, text.length) });
    syllables = [];
    timed = false;
  };

  for (const piece of pieces) {
    if (piece.begin === undefined || piece.end === undefined) {
      if (!piece.text.trim()) flush();
      else if (timed) current += piece.text;
      continue;
    }
    const trimmed = piece.text.trim();
    if (!trimmed) continue;
    if (isSpace(piece.text[0])) flush();
    if (!current) start = piece.begin;
    const from = current.length;
    current += trimmed;
    syllables.push({ startMs: piece.begin, endMs: piece.end, startChar: from, endChar: current.length });
    end = piece.end;
    timed = true;
    if (isSpace(piece.text[piece.text.length - 1])) flush();
  }
  flush();
  return words;
}

function ttmlLine(paragraph: Element): LyricLine | undefined {
  const pieces: Piece[] = [];
  const backing: Piece[] = [];
  collect(paragraph, pieces, backing);
  const words = merge(pieces);
  const backgroundWords = merge(backing);
  const background = backgroundWords.length
    ? { text: backgroundWords.map((w) => w.text).join(' '), words: backgroundWords }
    : undefined;
  if (words.length === 0) {
    const text = (paragraph.textContent || '').trim();
    const begin = ttmlTime(attribute(paragraph, 'begin'));
    if (!text || begin === undefined) return undefined;
    const end = ttmlTime(attribute(paragraph, 'end'));
    return { timeMs: begin, text, words: [], sungUntilMs: end !== undefined && end > begin ? end : undefined };
  }
  const begin = ttmlTime(attribute(paragraph, 'begin'));
  return {
    timeMs: Math.min(begin ?? words[0].startMs, words[0].startMs),
    text: words.map((w) => w.text).join(' '),
    words,
    background,
  };
}

export function parseTtml(ttml: string): LyricLine[] {
  const doc = new DOMParser().parseFromString(ttml, 'application/xml');
  if (doc.getElementsByTagName('parsererror').length > 0) return [];
  const types: Record<string, string> = {};
  for (const agent of elementsByLocalName(doc, 'agent')) {
    const id = attribute(agent, 'xml:id');
    const type = attribute(agent, 'type');
    if (id && type) types[id] = type;
  }
  const sung: Array<{ line: LyricLine; singer?: string }> = [];
  for (const paragraph of elementsByLocalName(doc, 'p')) {
    const line = ttmlLine(paragraph);
    if (line) sung.push({ line, singer: attribute(paragraph, 'ttm:agent') });
  }
  return withAlignments(sung, types);
}

// ---------------------------------------------------------------------------
// LRC
// ---------------------------------------------------------------------------

function stamp(minutes: string, seconds: string, fraction: string): number {
  const fractionMs = fraction.length === 3 ? Number(fraction) : Number(fraction) * 10;
  return Number(minutes) * 60_000 + Number(seconds) * 1000 + fractionMs;
}

export function decodeEntities(text: string): string {
  if (text.indexOf('&') < 0) return text;
  return text
    .replace(/&#x([0-9a-fA-F]+);/g, (_, hex) => String.fromCharCode(parseInt(hex, 16)))
    .replace(/&#(\d+);/g, (_, dec) => String.fromCharCode(parseInt(dec, 10)))
    .replace(/&apos;/g, "'").replace(/&quot;/g, '"').replace(/&nbsp;/g, ' ')
    .replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&amp;/g, '&');
}

/** Word-timed LRC (`[00:12.34]<00:12.34>Like <00:12.70>the`). Empty when nothing has word stamps. */
export function parseEnhancedLrc(lrc: string): LyricLine[] {
  const lineRegex = /^\[(\d{1,3}):(\d{2})[.:](\d{2,3})\](.*)$/;
  const rows: Array<{ time: number; words: Array<[number, string]>; plain: string }> = [];
  for (const raw of lrc.split(/\r?\n/)) {
    const match = lineRegex.exec(raw.trim());
    if (!match) continue;
    const body = match[4];
    const words: Array<[number, string]> = [];
    const wordRegex = /<(\d{1,3}):(\d{2})[.:](\d{2,3})>([^<]*)/g;
    let w: RegExpExecArray | null;
    while ((w = wordRegex.exec(body)) !== null) words.push([stamp(w[1], w[2], w[3]), w[4]]);
    rows.push({ time: stamp(match[1], match[2], match[3]), words, plain: body.trim() });
  }
  rows.sort((a, b) => a.time - b.time);
  if (!rows.some((row) => row.words.length > 0)) return [];
  const lines: LyricLine[] = [];
  rows.forEach((row, index) => {
    if (row.words.length === 0) {
      const text = decodeEntities(row.plain);
      if (text) lines.push({ timeMs: row.time, text, words: [] });
      return;
    }
    const lineEnd = index + 1 < rows.length ? rows[index + 1].time : row.words[row.words.length - 1][0] + 800;
    const runs = row.words.map(([time, raw], i) => ({
      startMs: time,
      endMs: i + 1 < row.words.length ? row.words[i + 1][0] : lineEnd,
      raw: decodeEntities(raw),
    }));
    const words = wordsFromRuns(runs);
    if (words.length === 0) return;
    lines.push({ timeMs: Math.min(row.time, words[0].startMs), text: words.map((x) => x.text).join(' '), words });
  });
  return finalized(lines);
}

/** Plain line LRC; several stamps on one line repeat it. */
export function parseLrc(lrc: string): LyricLine[] {
  const lines: LyricLine[] = [];
  for (const rawLine of lrc.split(/\r?\n/)) {
    const tagRegex = /\[(\d{1,2}):(\d{2})(?:[.:](\d{1,3}))?\]/g;
    const stamps: number[] = [];
    let m: RegExpExecArray | null;
    while ((m = tagRegex.exec(rawLine)) !== null) {
      stamps.push(Number(m[1]) * 60_000 + Number(m[2]) * 1000 + (m[3] ? Number(m[3].padEnd(3, '0')) : 0));
    }
    if (stamps.length === 0) continue;
    const text = decodeEntities(rawLine.replace(/\[(\d{1,2}):(\d{2})(?:[.:](\d{1,3}))?\]/g, '').trim());
    for (const timeMs of stamps) lines.push({ timeMs, text, words: [] });
  }
  return finalized(lines.sort((a, b) => a.timeMs - b.timeMs));
}

// ---------------------------------------------------------------------------
// Whatever a provider sends back
// ---------------------------------------------------------------------------

const CONTENT_KEYS = ['ttml', 'ttmlContent', 'lyrics', 'lrc', 'content', 'text', 'plainLyrics', 'syncedLyrics',
  'line', 'lines', 'lyric', 'data', 'result', 'response'];

function extract(element: unknown): string | undefined {
  if (typeof element === 'string') {
    try {
      const nested = JSON.parse(element);
      if (nested && typeof nested === 'object') return extract(nested);
    } catch {
      // Not JSON: the string is the lyrics.
    }
    return element;
  }
  if (Array.isArray(element)) {
    const joined = element.map(extract).filter((x): x is string => !!x).join('\n');
    return joined || undefined;
  }
  if (element && typeof element === 'object') {
    const object = element as Record<string, unknown>;
    if (object.isError === true || object.ok === false) return undefined;
    const error = object.error;
    if (error !== undefined && error !== null && error !== false && error !== '') return undefined;
    for (const key of CONTENT_KEYS) {
      if (key in object) {
        const found = extract(object[key]);
        if (found) return found;
      }
    }
  }
  return undefined;
}

export function unwrap(raw: string): string | undefined {
  const value = raw.replace(/﻿/g, '').trim();
  if (!value) return undefined;
  let json: unknown;
  try {
    json = JSON.parse(value);
  } catch {
    return value;
  }
  return extract(json)?.trim() || undefined;
}

/** TTML, word LRC, line LRC or plain text, possibly wrapped in JSON. */
export function parseProviderLyrics(raw: string): LyricLine[] | undefined {
  let content = unwrap(raw);
  if (!content) return undefined;
  if (/&lt;tt/i.test(content)) {
    content = content.replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"')
      .replace(/&#39;/g, "'").replace(/&amp;/g, '&');
  }
  let lines: LyricLine[];
  if (/<tt(\s|>)/i.test(content)) lines = parseTtml(content);
  else if (content.trim().startsWith('<')) lines = [];
  else {
    const enhanced = parseEnhancedLrc(content);
    lines = enhanced.length ? enhanced : parseLrc(content);
  }
  return lines.some((line) => line.text.length > 0) ? lines : undefined;
}

// ---------------------------------------------------------------------------
// Cleaning up titles and artists before asking
// ---------------------------------------------------------------------------

const CREDITS = [
  /\s*[(\[]\s*(feat|ft|featuring|with|con)\b[^)\]]*[)\]]/gi,
  /\s+(feat|ft|featuring)\.?\s+.*$/gi,
  /\s*[(\[]\s*(official\s*)?(music\s*)?(video|audio|visuali[sz]er|lyrics?\s*video|lyrics?|m\/?v|hd|hq|4k|full\s*song|video\s*oficial|audio\s*oficial|letra\s*oficial|letra|video\s*lyric)\s*[)\]]/gi,
  /\s*\|\s*(official|video\s*oficial|audio\s*oficial|letra).*$/gi,
  /\s*[(\[]\s*(official|oficial)\s*[)\]]/gi,
];

export const LyricsQuery = {
  title(value: string): string {
    let name = value;
    for (const pattern of CREDITS) name = name.replace(pattern, ' ');
    name = name.replace(/\s+/g, ' ').replace(/^[\s,\-–—|]+|[\s,\-–—|]+$/g, '');
    return name || value.trim();
  },

  artist(value: string): string {
    let name = value;
    if (name.endsWith(' - Topic')) name = name.slice(0, -8);
    name = name.replace(/\s*VEVO$/i, '').trim();
    return name || value;
  },

  primaryArtist(value: string): string {
    const cleaned = LyricsQuery.artist(value);
    const first = cleaned.replace(/\s*(?:,|&|•|\bx\b|\bfeat\.?|\bft\.?|\bfeaturing\b|\bwith\b|\bcon\b)\s*.*$/i, '').trim();
    return first || cleaned;
  },

  /** Lower-cased, accent-free, punctuation as spaces. */
  normalized(value: string): string {
    return value.normalize('NFD').replace(/[̀-ͯ]/g, '').toLowerCase()
      .replace(/[^\p{L}\p{N}]+/gu, ' ').trim();
  },
};
