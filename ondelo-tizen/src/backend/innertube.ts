import type { BrowseType, HomeShelf, MoodGenre, ShelfItem, Song } from './models';
import { loadSettings } from './storage';

function isLocalDevServer(): boolean {
  return window.location.protocol.startsWith('http');
}

const INNERTUBE_BASE = isLocalDevServer() ? '/ytm' : 'https://music.youtube.com/youtubei/v1';
/** Kept equal to the shared core's WEB_REMIX (shared/.../innertube/PlayerClient.kt). */
const WEB_REMIX_CONTEXT = {
  client: {
    clientName: 'WEB_REMIX',
    clientVersion: '1.20260707.12.00',
    hl: 'en',
    gl: 'US',
  },
};

function buildHeaders(): Record<string, string> {
  return {
    'Content-Type': 'application/json',
  };
}

const BRIDGE_PORT = 8767;
const RELAY_TIMEOUT_MS = 10_000;

/** JSON with every non-ASCII character escaped: the phone's bridge counts the body in characters. */
function asciiJson(value: unknown): string {
  return JSON.stringify(value).replace(/[\u0080-￿]/g, (c) => `\\u${c.charCodeAt(0).toString(16).padStart(4, '0')}`);
}

/**
 * The request made by the paired phone, through the shared core's signed-in session (see
 * Innertube.relayForTv): the only way the TV's Library and account are really yours, since a TV
 * app can't attach the session cookie itself. Undefined when there's no phone to ask.
 */
let phoneSkipUntil = 0;

async function viaPhone<T>(endpoint: string, body: Record<string, unknown>): Promise<T | undefined> {
  const host = loadSettings().phoneHost.trim();
  // A phone that just failed to answer is skipped for a while: an unreachable address can take
  // the whole timeout to fail, and every screen makes several calls.
  if (!host || Date.now() < phoneSkipUntil) return undefined;
  const controller = typeof AbortController !== 'undefined' ? new AbortController() : undefined;
  const timer = controller ? window.setTimeout(() => controller.abort(), RELAY_TIMEOUT_MS) : undefined;
  try {
    const res = await fetch(`http://${host}:${BRIDGE_PORT}/yt/${endpoint}`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: asciiJson(body),
      signal: controller?.signal,
    });
    // 404: a phone build without the relay. Ask it again only after a restart of the TV app.
    if (res.status === 404) phoneSkipUntil = Number.POSITIVE_INFINITY;
    return res.ok ? ((await res.json()) as T) : undefined;
  } catch {
    phoneSkipUntil = Date.now() + 60_000;
    return undefined;
  } finally {
    if (timer !== undefined) window.clearTimeout(timer);
  }
}

async function postInnertube<T = any>(endpoint: string, body: Record<string, unknown>): Promise<T> {
  const relayed = await viaPhone<T>(endpoint, body);
  if (relayed !== undefined) return relayed;
  const res = await fetch(`${INNERTUBE_BASE}/${endpoint}?prettyPrint=false`, {
    method: 'POST',
    headers: buildHeaders(),
    body: JSON.stringify({
      context: WEB_REMIX_CONTEXT,
      ...body,
    }),
  });
  if (!res.ok) {
    throw new Error(`InnerTube ${endpoint} failed (${res.status})`);
  }
  return res.json() as Promise<T>;
}

function extractRunsText(runs?: Array<{ text?: string }>): string {
  return runs?.map((r) => r.text ?? '').join('') ?? '';
}

function pickBestThumb(thumbnails?: Array<{ url?: string; width?: number }>): string | undefined {
  if (!thumbnails?.length) return undefined;
  return thumbnails[thumbnails.length - 1]?.url;
}

function parseBrowseType(pageType?: string): BrowseType {
  if (!pageType) return 'UNKNOWN';
  if (pageType.includes('ALBUM')) return 'ALBUM';
  if (pageType.includes('PLAYLIST')) return 'PLAYLIST';
  if (pageType.includes('ARTIST')) return 'ARTIST';
  return 'UNKNOWN';
}

function parseShelfItem(raw: any): ShelfItem | null {
  const twoRow = raw?.musicTwoRowItemRenderer;
  if (twoRow) {
    const title = extractRunsText(twoRow.title?.runs);
    const subtitle = extractRunsText(twoRow.subtitle?.runs);
    const thumbnailUrl = pickBestThumb(twoRow.thumbnailRenderer?.musicThumbnailRenderer?.thumbnail?.thumbnails);
    const nav = twoRow.navigationEndpoint;
    const videoId = nav?.watchEndpoint?.videoId;
    const browseId = nav?.browseEndpoint?.browseId;
    const pageType = nav?.browseEndpoint?.browseEndpointContextSupportedConfigs?.browseEndpointContextMusicConfig?.pageType;
    if (!title) return null;
    return { videoId, browseId, title, subtitle, thumbnailUrl, type: parseBrowseType(pageType) };
  }

  const resp = raw?.musicResponsiveListItemRenderer;
  if (resp) {
    const cols = resp.flexColumns ?? [];
    const title = extractRunsText(cols[0]?.musicResponsiveListItemFlexColumnRenderer?.text?.runs);
    const subtitle = extractRunsText(cols[1]?.musicResponsiveListItemFlexColumnRenderer?.text?.runs);
    const thumbnailUrl = pickBestThumb(resp.thumbnail?.musicThumbnailRenderer?.thumbnail?.thumbnails);
    const videoId =
      resp.playlistItemData?.videoId ??
      resp.overlay?.musicItemThumbnailOverlayRenderer?.content?.musicPlayButtonRenderer?.playNavigationEndpoint?.watchEndpoint?.videoId;
    const browseId = resp.navigationEndpoint?.browseEndpoint?.browseId;
    const pageType = resp.navigationEndpoint?.browseEndpoint?.browseEndpointContextSupportedConfigs?.browseEndpointContextMusicConfig?.pageType;
    if (!title) return null;
    return { videoId, browseId, title, subtitle, thumbnailUrl, type: parseBrowseType(pageType) };
  }
  return null;
}

export interface BrowseDetail {
  title: string;
  subtitle: string;
  thumbnailUrl?: string;
  songs: Song[];
  shelves: HomeShelf[];
}

export async function fetchBrowseDetail(browseId: string): Promise<BrowseDetail> {
  const data = await postInnertube('browse', { browseId });

  const header =
    data?.header?.musicDetailHeaderRenderer ??
    data?.header?.musicImmersiveHeaderRenderer ??
    data?.header?.musicVisualHeaderRenderer ??
    data?.contents?.twoColumnBrowseResultsRenderer?.tabs?.[0]?.tabRenderer?.content?.sectionListRenderer?.contents?.[0]
      ?.musicResponsiveHeaderRenderer;

  const title = extractRunsText(header?.title?.runs) || '';
  const subtitle = extractRunsText(header?.subtitle?.runs ?? header?.straplineTextOne?.runs) || '';
  const thumbnailUrl = pickBestThumb(
    header?.thumbnail?.croppedSquareThumbnailRenderer?.thumbnail?.thumbnails ??
      header?.thumbnail?.musicThumbnailRenderer?.thumbnail?.thumbnails,
  );

  const songs: Song[] = [];
  const shelves: HomeShelf[] = [];

  const collectSections = (sections: any[]) => {
    for (const sec of sections) {
      const shelfItems =
        sec?.musicShelfRenderer?.contents ??
        sec?.musicPlaylistShelfRenderer?.contents ??
        [];
      for (const raw of shelfItems) {
        const item = parseShelfItem(raw);
        if (item?.videoId) {
          songs.push({
            videoId: item.videoId,
            title: item.title,
            artist: item.subtitle.split('•')[0]?.trim() || subtitle || 'Unknown',
            thumbnailUrl: item.thumbnailUrl ?? thumbnailUrl,
          });
        }
      }
      const carousel = sec?.musicCarouselShelfRenderer;
      if (carousel) {
        const shelfTitle = extractRunsText(carousel.header?.musicCarouselShelfBasicHeaderRenderer?.title?.runs);
        const items = (carousel.contents ?? [])
          .map(parseShelfItem)
          .filter((x: ShelfItem | null): x is ShelfItem => x !== null);
        if (shelfTitle && items.length > 0) {
          shelves.push({ title: shelfTitle, items });
        }
      }
    }
  };

  const singleSections =
    data?.contents?.singleColumnBrowseResultsRenderer?.tabs?.[0]?.tabRenderer?.content?.sectionListRenderer?.contents ?? [];
  const twoColSecondary =
    data?.contents?.twoColumnBrowseResultsRenderer?.secondaryContents?.sectionListRenderer?.contents ?? [];
  collectSections(twoColSecondary);
  collectSections(singleSections);

  return { title, subtitle, thumbnailUrl, songs, shelves };
}

export async function fetchAccountAvatar(): Promise<string | null> {
  if (!loadSettings().cookie.trim()) return null;
  try {
    const data = await postInnertube('account/account_menu', {});
    const header =
      data?.actions?.[0]?.openPopupAction?.popup?.multiPageMenuRenderer?.header?.activeAccountHeaderRenderer;
    return pickBestThumb(header?.accountPhoto?.thumbnails) ?? null;
  } catch {
    return null;
  }
}

export async function fetchLibraryShelves(): Promise<HomeShelf[]> {
  if (!loadSettings().cookie.trim()) return [];
  const data = await postInnertube('browse', { browseId: 'FEmusic_library_landing' });
  const tabs = data?.contents?.singleColumnBrowseResultsRenderer?.tabs ?? [];
  const sections = tabs[0]?.tabRenderer?.content?.sectionListRenderer?.contents ?? [];
  const shelves: HomeShelf[] = [];

  for (const sec of sections) {
    const grid = sec?.gridRenderer;
    if (grid) {
      const items = (grid.items ?? [])
        .map(parseShelfItem)
        .filter((x: ShelfItem | null): x is ShelfItem => x !== null);
      if (items.length > 0) shelves.push({ title: 'Your Library', items });
    }
    const carousel = sec?.musicCarouselShelfRenderer;
    if (carousel) {
      const title = extractRunsText(carousel.header?.musicCarouselShelfBasicHeaderRenderer?.title?.runs) || 'Library';
      const items = (carousel.contents ?? [])
        .map(parseShelfItem)
        .filter((x: ShelfItem | null): x is ShelfItem => x !== null);
      if (items.length > 0) shelves.push({ title, items });
    }
  }
  return shelves;
}

export async function fetchHomeShelves(): Promise<HomeShelf[]> {
  const data = await postInnertube('browse', { browseId: 'FEmusic_home' });
  const tabs = data?.contents?.singleColumnBrowseResultsRenderer?.tabs ?? [];
  const sections = tabs[0]?.tabRenderer?.content?.sectionListRenderer?.contents ?? [];
  const shelves: HomeShelf[] = [];

  for (const sec of sections) {
    const carousel = sec?.musicCarouselShelfRenderer;
    if (!carousel) continue;
    const title = extractRunsText(carousel.header?.musicCarouselShelfBasicHeaderRenderer?.title?.runs);
    const items = (carousel.contents ?? []).map(parseShelfItem).filter((x: ShelfItem | null): x is ShelfItem => x !== null);
    if (title && items.length > 0) {
      shelves.push({ title, items });
    }
  }
  return shelves;
}

export async function fetchMoodsAndGenres(): Promise<MoodGenre[]> {
  const data = await postInnertube('browse', { browseId: 'FEmusic_moods_and_genres' });
  const tabs = data?.contents?.singleColumnBrowseResultsRenderer?.tabs ?? [];
  const sections = tabs[0]?.tabRenderer?.content?.sectionListRenderer?.contents ?? [];
  const moods: MoodGenre[] = [];

  for (const sec of sections) {
    const grid = sec?.gridRenderer?.items ?? [];
    for (const item of grid) {
      const btn = item?.musicNavigationButtonRenderer;
      if (!btn) continue;
      const title = extractRunsText(btn.buttonText?.runs);
      const browseId = btn.clickCommand?.browseEndpoint?.browseId;
      const params = btn.clickCommand?.browseEndpoint?.params;
      const stripeInt = btn.solid?.leftStripeColor;
      const stripeColor = typeof stripeInt === 'number'
        ? `#${(stripeInt & 0xffffff).toString(16).padStart(6, '0')}`
        : undefined;
      if (title && browseId) {
        moods.push({ title, browseId, params, stripeColor });
      }
    }
  }
  return moods;
}

export async function searchSongs(query: string): Promise<Song[]> {
  if (!query.trim()) return [];
  const data = await postInnertube('search', {
    query: query.trim(),
    params: 'EgWKAQIIAWoKEAMQBBAJEAoQBQ%3D%3D', // Songs filter
  });
  const sections = data?.contents?.tabbedSearchResultsRenderer?.tabs?.[0]?.tabRenderer?.content?.sectionListRenderer?.contents ?? [];
  const songs: Song[] = [];
  for (const sec of sections) {
    const contents = sec?.musicShelfRenderer?.contents ?? [];
    for (const row of contents) {
      const parsed = parseShelfItem(row);
      if (parsed?.videoId) {
        songs.push({
          videoId: parsed.videoId,
          title: parsed.title,
          artist: parsed.subtitle.split('•')[0]?.trim() ?? parsed.subtitle,
          thumbnailUrl: parsed.thumbnailUrl,
        });
      }
    }
  }
  return songs;
}
