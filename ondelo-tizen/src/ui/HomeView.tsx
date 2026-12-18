import type { HomeShelf, ShelfItem, Song } from '../backend/models';

interface HomeViewProps {
  shelves: HomeShelf[];
  loading: boolean;
  error: string | null;
  onRetry: () => void;
  onPlaySong: (song: Song, queue: Song[]) => void;
  onOpenItem?: (item: ShelfItem) => void;
}

export function HomeView({ shelves, loading, error, onRetry, onPlaySong, onOpenItem }: HomeViewProps) {
  if (loading) {
    return (
      <div class="tv-feed">
        <section class="tv-shelf">
          <div class="tv-skeleton-title" />
          <div class="tv-row">
            {[0, 1, 2, 3, 4].map((i) => (
              <div key={i} class="tv-pick-card skeleton" />
            ))}
          </div>
        </section>
        <section class="tv-shelf">
          <div class="tv-skeleton-title" />
          <div class="tv-row">
            {[0, 1, 2, 3, 4, 5].map((i) => (
              <div key={i} class="tv-lockup-skeleton">
                <div class="tv-lockup-art skeleton" />
                <div class="tv-skeleton-line" />
              </div>
            ))}
          </div>
        </section>
      </div>
    );
  }

  if (error) {
    return (
      <div class="tv-empty">
        <div class="tv-empty-title">Couldn&apos;t Load Home</div>
        <div class="tv-empty-msg">{error}</div>
        <button class="tv-retry-btn focusable" onClick={onRetry}>Try Again</button>
      </div>
    );
  }

  if (shelves.length === 0) {
    return (
      <div class="tv-empty">
        <div class="tv-empty-title">Nothing Here Yet</div>
        <div class="tv-empty-msg">Sign in from Account, or check your connection, to see your recommendations.</div>
      </div>
    );
  }

  return (
    <div class="tv-feed">
      {shelves.map((shelf, shelfIndex) => {
        const isTopPicks = shelfIndex === 0;
        const shelfSongs: Song[] = shelf.items
          .filter((i) => Boolean(i.videoId))
          .map((i) => ({
            videoId: i.videoId!,
            title: i.title,
            artist: i.subtitle.split('•')[0]?.trim() || i.subtitle,
            thumbnailUrl: i.thumbnailUrl,
          }));

        return (
          <section class="tv-shelf" key={`${shelf.title}-${shelfIndex}`}>
            <h2 class="tv-shelf-title">{shelf.title}</h2>
            <div class="tv-row">
              {shelf.items.map((item: ShelfItem, idx: number) => {
                const handleClick = () => {
                  if (item.browseId && onOpenItem) {
                    onOpenItem(item);
                  } else if (item.videoId) {
                    const songIdx = shelfSongs.findIndex((s) => s.videoId === item.videoId);
                    if (songIdx >= 0) onPlaySong(shelfSongs[songIdx], shelfSongs);
                  }
                };

                if (isTopPicks) {
                  return (
                    <button
                      key={`${shelf.title}-${item.videoId ?? item.browseId ?? idx}`}
                      class="tv-pick-card focusable"
                      onClick={handleClick}
                    >
                      <div class="tv-pick-art">
                        {item.thumbnailUrl ? (
                          <img src={item.thumbnailUrl} alt="" loading="lazy" decoding="async" />
                        ) : null}
                      </div>
                      <div class="tv-pick-footer">
                        <div class="tv-pick-title">{item.title}</div>
                        <div class="tv-pick-sub">{item.subtitle}</div>
                      </div>
                    </button>
                  );
                }

                return (
                  <button
                    key={`${shelf.title}-${item.videoId ?? item.browseId ?? idx}`}
                    class="tv-lockup focusable"
                    onClick={handleClick}
                  >
                    <div class="tv-lockup-art">
                      {item.thumbnailUrl ? (
                        <img src={item.thumbnailUrl} alt="" loading="lazy" decoding="async" />
                      ) : null}
                    </div>
                    <div class="tv-lockup-title">{item.title}</div>
                    <div class="tv-lockup-sub">{item.subtitle}</div>
                  </button>
                );
              })}
            </div>
          </section>
        );
      })}
    </div>
  );
}
