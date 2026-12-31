/*
 * What differs between TV makers, for LG's webOS. Stands in for ../../ondelo-tizen/src/platform.ts
 * (see vite.config.ts) and exports the same things; the check at the bottom keeps the two in step.
 */

export const PLATFORM: string = 'webos';

/** LG's platformBack() handles the system exit prompt (webOS 6+) or Home navigation (webOS 5). */
export const USES_SYSTEM_EXIT_DIALOG: boolean = true;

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

function getServiceBridge(): any {
  return (window as any).webOSServiceBridge || (window as any).PalmServiceBridge;
}

function isStatusConnected(status: any): boolean {
  return Boolean(
    status?.wired?.state === 'connected' ||
      status?.wifi?.state === 'connected' ||
      status?.isInternetConnectionAvailable === true,
  );
}

/** One call to a webOS system service, answered once; null if it isn't there or doesn't answer. */
function luna(uri: string, params: object, timeoutMs = 2500): Promise<any> {
  return new Promise((resolve) => {
    const Bridge = getServiceBridge();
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

/** Checks whether the TV currently has a network connection. */
export async function isNetworkConnected(): Promise<boolean> {
  if (!getServiceBridge()) {
    return typeof navigator.onLine === 'boolean' ? navigator.onLine : true;
  }
  const uris = [
    'luna://com.webos.service.connectionmanager/getStatus',
    'luna://com.palm.connectionmanager/getStatus',
  ];
  for (const uri of uris) {
    const status = await luna(uri, {});
    if (status) return isStatusConnected(status);
  }
  return typeof navigator.onLine === 'boolean' ? navigator.onLine : true;
}

/** Subscribes to network connect/disconnect events via Luna connection manager and browser events. */
export function subscribeNetworkState(onChange: (connected: boolean) => void): () => void {
  let last: boolean | null = null;
  const emit = (connected: boolean) => {
    if (last === connected) return;
    last = connected;
    onChange(connected);
  };

  let bridge: any = null;
  try {
    const Bridge = getServiceBridge();
    if (Bridge) {
      bridge = new Bridge();
      bridge.onservicecallback = (message: string) => {
        try {
          const status = JSON.parse(message);
          if (status) emit(isStatusConnected(status));
        } catch {}
      };
      bridge.call('luna://com.webos.service.connectionmanager/getStatus', JSON.stringify({ subscribe: true }));
    }
  } catch {
    bridge = null;
  }

  const onOnline = () => emit(true);
  const onOffline = () => emit(false);
  window.addEventListener('online', onOnline);
  window.addEventListener('offline', onOffline);

  return () => {
    window.removeEventListener('online', onOnline);
    window.removeEventListener('offline', onOffline);
    try {
      bridge?.cancel?.();
    } catch {}
  };
}

/** webOS hands apps the remote's keys without asking. */
export function registerRemoteKeys(): void {}

/** No-op on webOS (platform handles screensaver policy). */
export function setScreenSaver(_enabled: boolean): void {}

/** The remote's Back key (LG webOS keyCode 461 + emulator/keyboard Back keys). */
export function isBackKey(e: KeyboardEvent): boolean {
  return (
    e.keyCode === 461 ||
    e.keyCode === 27 ||
    e.key === 'GoBack' ||
    e.key === 'BrowserBack' ||
    e.key === 'Escape'
  );
}

/** Back with nothing left to close: hand back to the TV, as webOS apps do. */
export function exitApp(): void {
  try {
    const sys = (window as any).webOSSystem || (window as any).PalmSystem;
    if (sys && sys.platformBack) sys.platformBack();
    else window.close();
  } catch {}
}

// Fails to compile if this file stops matching Samsung's.
type Platform = typeof import('../../ondelo-tizen/src/platform');
const _sameAsSamsung: Platform = {
  PLATFORM,
  USES_SYSTEM_EXIT_DIALOG,
  onTv,
  newerTv,
  localIp,
  isNetworkConnected,
  subscribeNetworkState,
  registerRemoteKeys,
  setScreenSaver,
  isBackKey,
  exitApp,
};
void _sameAsSamsung;
