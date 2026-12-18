import { useEffect, useState } from 'preact/hooks';
import { fetchLibraryShelves } from '../backend/innertube';
import type { HomeShelf, ShelfItem, Song } from '../backend/models';
import { HomeView } from './HomeView';

interface LibraryViewProps {
  signedIn: boolean;
  onOpenSetup: () => void;
  onPlaySong: (song: Song, queue: Song[]) => void;
  onOpenItem: (item: ShelfItem) => void;
}

export function LibraryView({ signedIn, onOpenSetup, onPlaySong, onOpenItem }: LibraryViewProps) {
  const [shelves, setShelves] = useState<HomeShelf[]>([]);
  const [loading, setLoading] = useState(false);

  useEffect(() => {
    if (!signedIn) return;
    let cancelled = false;
    setLoading(true);
    void fetchLibraryShelves()
      .then((res) => {
        if (!cancelled) setShelves(res);
      })
      .catch(() => {})
      .finally(() => {
        if (!cancelled) setLoading(false);
      });
    return () => {
      cancelled = true;
    };
  }, [signedIn]);

  if (!signedIn) {
    return (
      <div class="tv-empty">
        <div class="tv-empty-title">Your Library</div>
        <div class="tv-empty-msg">
          Connect your Android phone on Wi-Fi to sync your playlists, liked songs, and albums to this TV.
        </div>
        <button class="tv-retry-btn focusable" onClick={onOpenSetup}>
          Sign In with Phone
        </button>
      </div>
    );
  }

  return (
    <HomeView
      shelves={shelves}
      loading={loading}
      error={null}
      onRetry={() => {}}
      onPlaySong={onPlaySong}
      onOpenItem={onOpenItem}
    />
  );
}
