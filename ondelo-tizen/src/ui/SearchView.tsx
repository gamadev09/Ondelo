import { useState } from 'preact/hooks';
import { searchSongs } from '../backend/innertube';
import type { MoodGenre, Song } from '../backend/models';

const LETTERS = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ'.split('');
const DIGITS = '1234567890'.split('');

interface SearchViewProps {
  moods: MoodGenre[];
  onPlaySong: (song: Song, queue: Song[]) => void;
}

export function SearchView({ moods, onPlaySong }: SearchViewProps) {
  const [query, setQuery] = useState('');
  const [numeric, setNumeric] = useState(false);
  const [results, setResults] = useState<Song[]>([]);
  const [searching, setSearching] = useState(false);

  async function runSearch(q: string) {
    if (!q.trim()) {
      setResults([]);
      return;
    }
    setSearching(true);
    try {
      setResults(await searchSongs(q));
    } finally {
      setSearching(false);
    }
  }

  const keys = numeric ? DIGITS : LETTERS;

  return (
    <div class="search-layout">
      <div class="search-left">
        <div class="search-box">{query || 'Search songs, artists…'}</div>
        <div class="kb-grid">
          {keys.map((k) => (
            <button
              key={k}
              class="kb-key focusable"
              onClick={() => setQuery((prev) => prev + k.toLowerCase())}
            >
              {k}
            </button>
          ))}
        </div>
        <div class="kb-actions">
          <button class="kb-key wide focusable" onClick={() => setNumeric((n) => !n)}>
            {numeric ? 'ABC' : '123'}
          </button>
          <button class="kb-key wide focusable" onClick={() => setQuery((q) => q + ' ')}>
            Space
          </button>
          <button class="kb-key wide focusable" onClick={() => setQuery((q) => q.slice(0, -1))}>
            Del
          </button>
          <button
            class="kb-key wide focusable"
            onClick={() => {
              setQuery('');
              setResults([]);
            }}
          >
            Clear
          </button>
          <button class="kb-key wide primary focusable" onClick={() => void runSearch(query)}>
            Go
          </button>
        </div>
      </div>

      <div class="search-right">
        {searching ? <div class="empty-state">Searching…</div> : null}
        {!searching && results.length === 0 && moods.length > 0 ? (
          <div>
            <h2 class="tv-shelf-title">Moods &amp; Genres</h2>
            <div class="tv-mood-grid">
              {moods.slice(0, 18).map((m) => (
                <button
                  key={`${m.browseId}-${m.title}`}
                  class="tv-mood-card focusable"
                  style={{ borderLeftColor: m.stripeColor ?? '#ffffff' }}
                  onClick={() => {
                    setQuery(m.title);
                    void runSearch(m.title);
                  }}
                >
                  <span>{m.title}</span>
                </button>
              ))}
            </div>
          </div>
        ) : null}
        {!searching && results.length === 0 && moods.length === 0 ? (
          <div class="empty-state">Type with the remote and press Go.</div>
        ) : null}
        <div class="search-results">
          {results.map((song) => (
            <button
              key={song.videoId}
              class="search-row focusable"
              onClick={() => onPlaySong(song, results)}
            >
              {song.thumbnailUrl ? (
                <img class="search-thumb" src={song.thumbnailUrl} alt="" loading="lazy" />
              ) : null}
              <div class="search-meta">
                <div class="search-title">{song.title}</div>
                <div class="search-artist">{song.artist}</div>
              </div>
            </button>
          ))}
        </div>
      </div>
    </div>
  );
}
