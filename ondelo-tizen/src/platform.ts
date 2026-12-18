/*
 * What differs between TV makers, for Samsung's Tizen. Everything else in Sonora TV is plain web
 * code. The LG webOS build (../../webos) swaps this file for its own src/platform.ts, which must
 * export the same things.
 */

export const PLATFORM: string = 'tizen';

/**
 * The TV's Tizen version, from its browser's name; 0 off a TV. "Tizen 5.5" on a 2020 TV, but
 * just "Tizen 10." on Tizen 10, with nothing after the point.
 */
function tizenVersion(): number {
  const m = /Tizen (\d+)(?:\.(\d+))?/.exec(navigator.userAgent);
  return m ? Number(m[1]) + Number(m[2] || 0) / 10 : 0;
}

/** Whether this is a TV at all, rather than a browser showing the demo page. */
export function onTv(): boolean {
  return tizenVersion() > 0;
}

/**
 * Whether the TV is new enough for the full look and the animated cover: Samsung's 2022 TVs
 * on (Tizen 6.5 and later). A 2020 T4300 (Tizen 5.5) manages neither.
 */
export function newerTv(): boolean {
  return tizenVersion() >= 6.5;
}

/** The TV's own address on the network, to know which addresses to look for Sonora on. */
export async function localIp(): Promise<string | null> {
  try {
    const ip = (window as any).webapis?.network?.getIp?.();
    if (typeof ip === 'string' && /^\d+\.\d+\.\d+\.\d+$/.test(ip)) return ip;
  } catch {}
  return null;
}

/** Asks for the remote's media keys, which Tizen keeps from apps unless they ask. */
export function registerRemoteKeys(): void {
  try {
    const tvInput = (window as any).tizen?.tvinputdevice;
    if (tvInput?.registerKey) {
      ['MediaPlayPause', 'MediaPlay', 'MediaPause', 'MediaTrackNext', 'MediaTrackPrevious'].forEach((k) => {
        try { tvInput.registerKey(k); } catch {}
      });
    }
  } catch {}
}

/** The remote's Return key. */
export function isBackKey(e: KeyboardEvent): boolean {
  return e.keyCode === 10009;
}

/** Back with nothing left to close: leave the app. */
export function exitApp(): void {
  try {
    (window as any).tizen?.application?.getCurrentApplication?.()?.exit?.();
  } catch {}
}
