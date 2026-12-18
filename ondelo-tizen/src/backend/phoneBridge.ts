import { tizenPlayer } from './player';
import { loadSettings, saveSettings } from './storage';
import { localIp } from '../platform';

const BRIDGE_PORT = 8767;

export interface DiscoveredPhone {
  ip: string;
  deviceName: string;
  hasCookie: boolean;
}

async function getSubnetPrefix(): Promise<string> {
  const ip = await localIp();
  return ip ? ip.split('.').slice(0, 3).join('.') : '192.168.1';
}

async function probePhone(ip: string): Promise<DiscoveredPhone | null> {
  const controller = typeof AbortController !== 'undefined' ? new AbortController() : null;
  const timer = controller ? window.setTimeout(() => controller.abort(), 300) : null;
  try {
    const res = await fetch(`http://${ip}:${BRIDGE_PORT}/status`, {
      method: 'GET',
      signal: controller?.signal,
    });
    if (!res.ok) return null;
    const data = await res.json();
    if (data?.ok) {
      return {
        ip,
        deviceName: String(data.deviceName || 'Android Phone'),
        hasCookie: Boolean(data.hasCookie),
      };
    }
    return null;
  } catch {
    return null;
  } finally {
    if (timer !== null) window.clearTimeout(timer);
  }
}

/**
 * Auto-discovers an Android phone running Sonora's on-demand "Pair with TV"
 * LAN bridge on the local Wi-Fi subnet.
 */
export async function discoverPhoneOnLan(): Promise<DiscoveredPhone | null> {
  const saved = loadSettings().phoneHost;
  if (saved) {
    const hit = await probePhone(saved);
    if (hit) return hit;
  }

  const prefix = await getSubnetPrefix();
  const batchSize = 32;
  for (let start = 1; start <= 254; start += batchSize) {
    const batch: Array<Promise<DiscoveredPhone | null>> = [];
    for (let i = start; i < start + batchSize && i <= 254; i++) {
      batch.push(probePhone(`${prefix}.${i}`));
    }
    const results = await Promise.all(batch);
    const found = results.find((r): r is DiscoveredPhone => r !== null);
    if (found) return found;
  }
  return null;
}

export async function pairWithPhone(ip: string): Promise<{ cookie: string; deviceName: string }> {
  const res = await fetch(`http://${ip}:${BRIDGE_PORT}/pair`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: '{}',
  });
  if (!res.ok) {
    throw new Error(`Pairing failed (${res.status})`);
  }
  const data = await res.json();
  if (!data?.cookie) {
    throw new Error('Phone did not return a session cookie.');
  }
  saveSettings({
    cookie: String(data.cookie),
    phoneHost: ip,
    phoneName: String(data.deviceName || 'Android Phone'),
  });
  return { cookie: String(data.cookie), deviceName: String(data.deviceName || 'Android Phone') };
}

/** What this TV is called in the cast buttons until it's renamed in Settings. */
export const TV_NAME = 'Ondelo TV';

/** Every phone and computer running Sonora on this Wi-Fi, not just the first. */
async function discoverAllOnLan(): Promise<DiscoveredPhone[]> {
  const prefix = await getSubnetPrefix();
  const found: DiscoveredPhone[] = [];
  const batchSize = 64;
  for (let start = 1; start <= 254; start += batchSize) {
    const batch: Array<Promise<DiscoveredPhone | null>> = [];
    for (let i = start; i < start + batchSize && i <= 254; i++) batch.push(probePhone(`${prefix}.${i}`));
    for (const hit of await Promise.all(batch)) if (hit) found.push(hit);
  }
  return found;
}

interface Source {
  host: string;
  name: string;
  online: boolean;
  failures: number;
  stop: () => void;
}

/**
 * Listens to every phone and computer running Sonora on this Wi-Fi, each found by a scan
 * of the network, so any of them can cast here without pairing.
 *
 * Each keeps a request open from this TV, which it answers the moment it has something to
 * say: start casting, the next song, a sync point, the volume, stop. Asking is also how
 * those devices know this TV is here, to list it, by [TizenSettings.tvName], in their cast
 * button. Whichever starts casting owns the session until it stops.
 *
 * @param onChange the names of the devices reachable now.
 */
export function startCastListening(onChange: (names: string[]) => void): () => void {
  const sources = new Map<string, Source>();
  let stopped = false;

  const report = () => {
    const names: string[] = [];
    sources.forEach((s) => {
      if (s.online) names.push(s.name);
    });
    onChange(names);
  };

  const listen = (host: string, name: string) => {
    if (sources.has(host)) return;
    let ended = false;
    let timer: number | null = null;
    const src: Source = {
      host,
      name,
      online: false,
      failures: 0,
      stop: () => {
        ended = true;
        if (timer !== null) window.clearTimeout(timer);
      },
    };
    sources.set(host, src);

    const poll = async () => {
      if (ended || stopped) return;
      let ok = false;
      // The device holds a poll for 15 s; past 25 s it's gone, not quiet.
      const controller = typeof AbortController !== 'undefined' ? new AbortController() : null;
      const guard = controller ? window.setTimeout(() => controller.abort(), 25_000) : null;
      try {
        const tvName = loadSettings().tvName.trim() || TV_NAME;
        const res = await fetch(`http://${host}:${BRIDGE_PORT}/remote/poll?name=${encodeURIComponent(tvName)}`, {
          signal: controller ? controller.signal : undefined,
        });
        ok = res.ok;
        if (ok) {
          const data = await res.json();
          const commands: any[] = (data && data.commands) || [];
          for (const cmd of commands) handle(cmd, host);
        }
      } catch {
        ok = false;
      } finally {
        if (guard !== null) window.clearTimeout(guard);
      }
      if (ended || stopped) return;
      if (ok !== src.online) {
        src.online = ok;
        report();
      }
      src.failures = ok ? 0 : src.failures + 1;
      // Gone for about a minute: let it go. The next scan finds it again when it's back.
      if (src.failures >= 20 && tizenPlayer.activeHost !== host) {
        sources.delete(host);
        src.stop();
        report();
        return;
      }
      timer = window.setTimeout(() => void poll(), ok ? 0 : 3000);
    };
    void poll();
  };

  const saved = loadSettings();
  if (saved.phoneHost) listen(saved.phoneHost, saved.phoneName || saved.phoneHost);

  const scan = async () => {
    // Not while casting: 254 requests compete with the stream on a low-end TV.
    if (stopped || tizenPlayer.receiving) return;
    const found = await discoverAllOnLan();
    if (stopped) return;
    for (const device of found) {
      const known = sources.get(device.ip);
      if (known) known.name = device.deviceName;
      else listen(device.ip, device.deviceName);
      // It just answered the scan: connected now, not when its first held poll returns.
      const source = sources.get(device.ip);
      if (source) source.online = true;
    }
    report();
  };
  let scanTimer: number | null = null;
  const scheduleScan = () => {
    if (stopped) return;
    let hasOnline = false;
    sources.forEach((s) => { if (s.online) hasOnline = true; });
    scanTimer = window.setTimeout(async () => {
      await scan();
      scheduleScan();
    }, hasOnline ? 15_000 : 3_000);
  };
  void scan().then(() => scheduleScan());

  return () => {
    stopped = true;
    if (scanTimer !== null) window.clearTimeout(scanTimer);
    sources.forEach((s) => s.stop());
  };
}

function handle(cmd: any, host: string) {
  if (!cmd) return;
  const track = {
    videoId: cmd.videoId,
    title: cmd.title,
    artist: cmd.artist,
    album: cmd.album,
    durationMs: typeof cmd.durationMs === 'number' ? cmd.durationMs : undefined,
    artworkUrl: cmd.artworkUrl,
  };
  if (cmd.action === 'receiver_start') {
    if (cmd.streamUrl) {
      tizenPlayer.start(String(cmd.streamUrl), track, typeof cmd.volume === 'number' ? cmd.volume : undefined, host);
    }
    return;
  }
  // Everything else is for the session, from the device that started it.
  if (host !== tizenPlayer.activeHost) return;
  switch (cmd.action) {
    case 'track':
      tizenPlayer.track(track, Number(cmd.streamSec) || 0);
      break;
    case 'sync':
      tizenPlayer.syncTo({
        videoId: cmd.videoId,
        positionMs: Number(cmd.positionMs) || 0,
        durationMs: typeof cmd.durationMs === 'number' ? cmd.durationMs : undefined,
        playing: Boolean(cmd.playing),
        streamSec: Number(cmd.streamSec) || 0,
      });
      break;
    case 'volume':
      if (typeof cmd.level === 'number') tizenPlayer.setVolume(cmd.level);
      break;
    case 'lyrics_sub': {
      const videoId = String(cmd.videoId || '');
      const raw: any[] = Array.isArray(cmd.lines) ? cmd.lines : [];
      const lines = raw.map((l) => ({
        timeMs: Number(l && l.timeMs) || 0,
        text: String((l && l.text) || ''),
        words: Array.isArray(l && l.words)
          ? l.words.map((w: any) => ({
              startMs: Number(w && w.startMs) || 0,
              endMs: Number(w && w.endMs) || 0,
              text: String((w && w.text) || ''),
            }))
          : [],
      }));
      tizenPlayer.setSubLyrics(videoId, lines);
      break;
    }
    case 'receiver_stop':
      tizenPlayer.stop();
      break;
  }
}