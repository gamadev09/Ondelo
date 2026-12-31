/*
 * What differs between TV makers, for Samsung's Tizen. Everything else in Ondelo TV is plain web
 * code. The LG webOS build (../../ondelo-webos) swaps this file for its own src/platform.ts, which
 * must export the same things.
 */

export const PLATFORM: string = 'tizen';

/** Samsung requires an HTML exit confirmation popup instead of a native system dialog. */
export const USES_SYSTEM_EXIT_DIALOG: boolean = false;

/**
 * The TV's Tizen version, from its browser's name; 0 off a TV. "Tizen 5.5" on a 2020 TV, but
 * just "Tizen 10." on Tizen 10, with nothing after the point.
 */
function tizenVersion(): number {
  const m = /Tizen (\d+)(?:\.(\d+))?/.exec(navigator.userAgent);
  return m ? Number(m[1]) + Number(m[2] || 0) / 10 : 0;
}

/** Whether this is a TV at all, rather than a browser. */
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

/** The TV's own address on the network, to know which addresses to look for Ondelo on. */
export async function localIp(): Promise<string | null> {
  try {
    const ip = (window as any).webapis?.network?.getIp?.();
    if (typeof ip === 'string' && /^\d+\.\d+\.\d+\.\d+$/.test(ip)) return ip;
  } catch {}
  return null;
}

/** Checks whether the TV currently has a network connection. */
export async function isNetworkConnected(): Promise<boolean> {
  try {
    const network = (window as any).webapis?.network;
    if (typeof network?.isConnectedToGateway === 'function') {
      return Boolean(network.isConnectedToGateway());
    }
    if (typeof network?.getActiveConnectionType === 'function') {
      return network.getActiveConnectionType() !== 0;
    }
  } catch {}
  return typeof navigator.onLine === 'boolean' ? navigator.onLine : true;
}

/** Subscribes to network connect/disconnect events via Samsung Product API and browser events. */
export function subscribeNetworkState(onChange: (connected: boolean) => void): () => void {
  let last: boolean | null = null;
  const emit = (connected: boolean) => {
    if (last === connected) return;
    last = connected;
    onChange(connected);
  };

  let listenerId: number | null = null;
  try {
    const network = (window as any).webapis?.network;
    if (typeof network?.addNetworkStateChangeListener === 'function') {
      const states = network.NetworkState;
      listenerId = network.addNetworkStateChangeListener((value: number) => {
        if (states && value === states.GATEWAY_DISCONNECTED) emit(false);
        else if (states && value === states.GATEWAY_CONNECTED) emit(true);
      });
    }
  } catch {}

  const onOnline = () => emit(true);
  const onOffline = () => emit(false);
  window.addEventListener('online', onOnline);
  window.addEventListener('offline', onOffline);

  return () => {
    window.removeEventListener('online', onOnline);
    window.removeEventListener('offline', onOffline);
    try {
      const network = (window as any).webapis?.network;
      if (listenerId !== null && typeof network?.removeNetworkStateChangeListener === 'function') {
        network.removeNetworkStateChangeListener(listenerId);
      }
    } catch {}
  };
}

/** Asks for the remote's media keys, which Tizen keeps from apps unless they ask. */
export function registerRemoteKeys(): void {
  try {
    const tvInput = (window as any).tizen?.tvinputdevice;
    if (tvInput?.registerKey) {
      ['MediaPlayPause', 'MediaPlay', 'MediaPause', 'MediaStop', 'MediaTrackNext', 'MediaTrackPrevious'].forEach((k) => {
        try { tvInput.registerKey(k); } catch {}
      });
    }
  } catch {}
}

/** Enables or disables the TV screensaver during active playback. */
export function setScreenSaver(enabled: boolean): void {
  try {
    const appcommon = (window as any).webapis?.appcommon;
    const states = appcommon?.AppCommonScreenSaverState;
    if (typeof appcommon?.setScreenSaver === 'function' && states) {
      appcommon.setScreenSaver(
        enabled ? states.SCREEN_SAVER_ON : states.SCREEN_SAVER_OFF,
        () => undefined,
        () => undefined,
      );
    }
  } catch {}
}

/** The remote's Return / Back key (Samsung TV keyCode 10009 + Tizen 10 / emulator Back keys). */
export function isBackKey(e: KeyboardEvent): boolean {
  return (
    e.keyCode === 10009 ||
    e.keyCode === 27 ||
    e.key === 'XF86Back' ||
    e.key === 'GoBack' ||
    e.key === 'BrowserBack' ||
    e.key === 'Escape'
  );
}

/** Back with nothing left to close: leave the app. */
export function exitApp(): void {
  try {
    (window as any).tizen?.application?.getCurrentApplication?.()?.exit?.();
  } catch {}
}
