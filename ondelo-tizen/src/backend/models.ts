export type BrowseType = 'ALBUM' | 'PLAYLIST' | 'ARTIST' | 'UNKNOWN';

export interface Song {
  videoId: string;
  title: string;
  artist: string;
  albumName?: string;
  thumbnailUrl?: string;
  durationMs?: number;
}

export interface ShelfItem {
  videoId?: string;
  browseId?: string;
  title: string;
  subtitle: string;
  thumbnailUrl?: string;
  type: BrowseType;
}

export interface HomeShelf {
  title: string;
  items: ShelfItem[];
}

export interface MoodGenre {
  title: string;
  browseId: string;
  params?: string;
  stripeColor?: string;
}

/** One timed part of a word, as character offsets into it. */
export interface LyricSyllable {
  startMs: number;
  endMs: number;
  startChar: number;
  endChar: number;
}

export interface LyricWord {
  startMs: number;
  endMs: number;
  text: string;
  syllables?: LyricSyllable[];
}

export type LyricAlignment = 'start' | 'end';

export interface LyricLine {
  timeMs: number;
  text: string;
  words: LyricWord[];
  sungUntilMs?: number;
  /** Backing vocals sung under the line. */
  background?: { text: string; words: LyricWord[] };
  /** `end` for the second voice in a duet. */
  alignment?: LyricAlignment;
}

export interface LyricsResult {
  lines: LyricLine[];
  /** The provider's name, shown as the source. */
  source: string;
}

export interface PlaybackPosition {
  positionMs: number;
  updatedAtMs: number;
}

export interface PlayerState {
  song: Song | null;
  isPlaying: boolean;
  isLoading: boolean;
  position: PlaybackPosition;
  durationMs: number;
  queue: Song[];
  queueIndex: number;
  subLyrics?: { videoId: string; lines: LyricLine[] } | null;
  error?: string;
}
