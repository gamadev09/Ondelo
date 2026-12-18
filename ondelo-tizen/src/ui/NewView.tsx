import type { HomeShelf, MoodGenre, ShelfItem, Song } from '../backend/models';
import { HomeView } from './HomeView';

interface NewViewProps {
  shelves: HomeShelf[];
  moods: MoodGenre[];
  loading: boolean;
  onPlaySong: (song: Song, queue: Song[]) => void;
  onOpenItem?: (item: ShelfItem) => void;
}

export function NewView({ shelves, loading, onPlaySong, onOpenItem }: NewViewProps) {
  const discovery = shelves
    .filter((s) => /new|release|recommend|chart|trend|discover|mix|for you|fresh|hot/i.test(s.title))
    .slice(0, 4);
  const shownShelves = discovery.length > 0 ? discovery : shelves.slice(1, 5);

  return (
    <div class="tv-new-root">
      <HomeView
        shelves={shownShelves}
        loading={loading}
        error={null}
        onRetry={() => {}}
        onPlaySong={onPlaySong}
        onOpenItem={onOpenItem}
      />
    </div>
  );
}
