/*
 * What differs between TV makers, for LG's webOS. Stands in for ../../ondelo-tizen/src/platform.ts
 * (see vite.config.ts) and exports the same things; the check at the bottom keeps the two in step.
 */

export const PLATFORM: string = 'webos';

/**
 * The browser's Chrome version on a webOS TV, 0 elsewhere. LG names the year in the browser's
 * name only loosely ("Web0S; Linux/SmartTV"); its Chrome version says it: webOS 5 (2020) is
 * Chrome 68, webOS 6 (2021) 79, webOS 22 87, webOS 23 94, webOS 24 108.
 */
function webosChrome(): number {
  const ua = navigator.userAgent;
  if (!/Web0S|webOS/i.test(ua)) return 0;
  const m = /Chrome\/(\d+)/.exec(ua);
  return m ? Number(m[1]) : 1;
}

/** Whether this is a TV at all, rather than a browser. */
export function onTv(): boolean {
  return webosChrome() > 0;
}

/** Whether the TV is new enough for the full look and the animated cover: LG's 2022 TVs on (webOS 22). */
export function newerTv(): boolean {
  return webosChrome() >= 87;
}

/** One call to a webOS system service, answered once; null if it isn't there or doesn't answer. */
function luna(uri: string, params: object, timeoutMs = 2500): Promise<any> {
  return new Promise((resolve) => {
    const Bridge = (window as any).PalmServiceBridge;
    if (!Bridge) return resolve(null);
    let done = false;
    const finish = (value: any) => {
      if (done) return;
      done = true;
      resolve(value);
    };
    try {
      const bridge = new Bridge();
      bridge.onservicecallback = (message: string) => {
        try {
          finish(JSON.parse(message));
        } catch {
          finish(null);
        }
      };
      bridge.call(uri, JSON.stringify(params));
      window.setTimeout(() => finish(null), timeoutMs);
    } catch {
      finish(null);
    }
  });
}

/** The TV's own address on the network, wired first, from the connection manager. */
export async function localIp(): Promise<string | null> {
  const uris = [
    'luna://com.webos.service.connectionmanager/getStatus',
    'luna://com.palm.connectionmanager/getStatus',
  ];
  for (const uri of uris) {
    const status = await luna(uri, {});
    for (const link of [status && status.wired, status && status.wifi]) {
      const ip = link && link.ipAddress;
      if (link && link.state === 'connected' && typeof ip === 'string' && /^\d+\.\d+\.\d+\.\d+$/.test(ip)) return ip;
    }
  }
  return null;
}

/** webOS hands apps the remote's keys without asking. */
export function registerRemoteKeys(): void {}

/** The remote's Back key. */
export function isBackKey(e: KeyboardEvent): boolean {
  return e.keyCode === 461;
}

/** Back with nothing left to close: hand back to the TV, as webOS apps do. */
export function exitApp(): void {
  try {
    const palm = (window as any).PalmSystem;
    if (palm && palm.platformBack) palm.platformBack();
    else window.close();
  } catch {}
}

// Fails to compile if this file stops matching Samsung's.
type Platform = typeof import('../../ondelo-tizen/src/platform');
const _sameAsSamsung: Platform = { PLATFORM, onTv, newerTv, localIp, registerRemoteKeys, isBackKey, exitApp };
void _sameAsSamsung;
