const STORAGE_KEY = 'sonora_tizen_settings_v1';

export interface TizenSettings {
  setupCompleted: boolean;
  cookie: string;
  accountAvatarUrl: string;
  phoneHost: string;
  phoneName: string;
  lyricsFontScale: number;
  /** What phones and computers call this TV in their cast button. */
  tvName: string;
  /** A code from i18n's LANGUAGES, or 'auto' for the TV's own language. */
  language: string;
  /** How much the TV draws: 'auto', 'full' or 'light' (see quality.ts). */
  look: 'auto' | 'full' | 'light';
  /** When true in Full mode, the blurred backdrop shifts live with the animated cover. */
  dynamicBlur: boolean;
}

const DEFAULT_SETTINGS: TizenSettings = {
  setupCompleted: false,
  cookie: '',
  accountAvatarUrl: '',
  phoneHost: '',
  phoneName: '',
  lyricsFontScale: 1.2,
  tvName: 'Sonora TV',
  language: 'auto',
  look: 'auto',
  dynamicBlur: false,
};

export function loadSettings(): TizenSettings {
  try {
    const raw = localStorage.getItem(STORAGE_KEY);
    if (!raw) return { ...DEFAULT_SETTINGS };
    return { ...DEFAULT_SETTINGS, ...JSON.parse(raw) };
  } catch {
    return { ...DEFAULT_SETTINGS };
  }
}

export function saveSettings(patch: Partial<TizenSettings>): TizenSettings {
  const next = { ...loadSettings(), ...patch };
  try {
    localStorage.setItem(STORAGE_KEY, JSON.stringify(next));
  } catch {
    // Ignore quota errors
  }
  return next;
}
