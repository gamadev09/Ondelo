import { useEffect, useState } from 'preact/hooks';
import { fetchBrowseDetail, type BrowseDetail } from '../backend/innertube';
import type { ShelfItem, Song } from '../backend/models';

interface DetailViewProps {
  item: ShelfItem;
  onPlaySong: (song: Song, queue: Song[]) => void;
  onOpenItem: (item: ShelfItem) => void;
  onBack: () => void;
}

export function DetailView({ item, onPlaySong, onOpenItem, onBack }: DetailViewProps) {
  const [detail, setDetail] = useState<BrowseDetail | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    if (!item.browseId) {
      setLoading(false);
      return;
    }
    let cancelled = false;
    setLoading(true);
    setError(null);
    void fetchBrowseDetail(item.browseId)
      .then((res) => {
        if (!cancelled) setDetail(res);
      })
      .catch((e: any) => {
        if (!cancelled) setError(e?.message ?? 'Could not load details.');
      })
      .finally(() => {
        if (!cancelled) setLoading(false);
      });
    return () => {
      cancelled = true;
    };
  }, [item.browseId]);

  const title = detail?.title || item.title;
  const subtitle = detail?.subtitle || item.subtitle;
  const thumb = detail?.thumbnailUrl || item.thumbnailUrl;
  const songs = detail?.songs ?? [];
  const isArtist = item.type === 'ARTIST';

  const handlePlayAll = () => {
    if (songs.length > 0) onPlaySong(songs[0], songs);
  };

  const handleShuffle = () => {
    if (songs.length === 0) return;
    const shuffled = [...songs].sort(() => Math.random() - 0.5);
    onPlaySong(shuffled[0], shuffled);
  };

  return (
    <div class="detail-root">
      <div class="detail-split">
        <div class="detail-left">
          <div class={`detail-art ${isArtist ? 'artist' : ''}`}>
            {thumb ? <img src={thumb} alt="" /> : null}
          </div>
          <h1 class="detail-title">{title}</h1>
          {subtitle ? <p class="detail-sub">{subtitle}</p> : null}
          <div class="detail-actions">
            {songs.length > 0 ? (
              <>
                <button class="detail-btn primary focusable" onClick={handlePlayAll}>
                  Play
                </button>
                <button class="detail-btn focusable" onClick={handleShuffle}>
                  Shuffle
                </button>
              </>
            ) : null}
            <button class="detail-btn focusable" onClick={onBack}>
              Back
            </button>
          </div>
        </div>

        <div class="detail-right">
          {loading ? <div class="empty-state">Loading…</div> : null}
          {error ? <div class="empty-state">{error}</div> : null}
          {!loading && !error && songs.length === 0 ? (
            <div class="empty-state">No tracks found.</div>
          ) : null}
          <div class="detail-tracks">
            {songs.map((song, idx) => (
              <button
                key={`${song.videoId}-${idx}`}
                class="detail-track focusable"
                onClick={() => onPlaySong(song, songs)}
              >
                <span class="detail-track-num">{idx + 1}</span>
                {song.thumbnailUrl ? (
                  <img class="detail-track-thumb" src={song.thumbnailUrl} alt="" loading="lazy" />
                ) : null}
                <div class="detail-track-meta">
                  <div class="detail-track-title">{song.title}</div>
                  <div class="detail-track-artist">{song.artist}</div>
                </div>
              </button>
            ))}
          </div>

          {detail?.shelves && detail.shelves.length > 0 ? (
            <div class="detail-shelves">
              {detail.shelves.map((shelf, sIdx) => (
                <section key={`${shelf.title}-${sIdx}`} class="tv-shelf">
                  <h2 class="tv-shelf-title">{shelf.title}</h2>
                  <div class="tv-row">
                    {shelf.items.map((subItem, i) => (
                      <button
                        key={`${subItem.browseId ?? subItem.videoId ?? i}`}
                        class="tv-lockup focusable"
                        onClick={() => {
                          if (subItem.browseId) onOpenItem(subItem);
                          else if (subItem.videoId) {
                            onPlaySong(
                              {
                                videoId: subItem.videoId,
                                title: subItem.title,
                                artist: subItem.subtitle,
                                thumbnailUrl: subItem.thumbnailUrl,
                              },
                              [],
                            );
                          }
                        }}
                      >
                        <div class="tv-lockup-art">
                          {subItem.thumbnailUrl ? <img src={subItem.thumbnailUrl} alt="" loading="lazy" /> : null}
                        </div>
                        <div class="tv-lockup-title">{subItem.title}</div>
                        <div class="tv-lockup-sub">{subItem.subtitle}</div>
                      </button>
                    ))}
                  </div>
                </section>
              ))}
            </div>
          ) : null}
        </div>
      </div>
    </div>
  );
}
