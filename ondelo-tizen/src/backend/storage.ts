const STORAGE_KEY = 'ondelo_tv_settings_v1';
const LEGACY_STORAGE_KEY = 'sonora_tizen_settings_v1';

export interface TizenSettings {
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
  phoneHost: '',
  phoneName: '',
  lyricsFontScale: 1.0,
  tvName: 'Ondelo TV',
  language: 'auto',
  look: 'auto',
  dynamicBlur: false,
};

function sanitize(raw: any): TizenSettings {
  return {
    phoneHost: typeof raw?.phoneHost === 'string' ? raw.phoneHost : DEFAULT_SETTINGS.phoneHost,
    phoneName: typeof raw?.phoneName === 'string' ? raw.phoneName : DEFAULT_SETTINGS.phoneName,
    lyricsFontScale: typeof raw?.lyricsFontScale === 'number' ? raw.lyricsFontScale : DEFAULT_SETTINGS.lyricsFontScale,
    tvName: typeof raw?.tvName === 'string' ? raw.tvName : DEFAULT_SETTINGS.tvName,
    language: typeof raw?.language === 'string' ? raw.language : DEFAULT_SETTINGS.language,
    look: raw?.look === 'full' || raw?.look === 'light' || raw?.look === 'auto' ? raw.look : DEFAULT_SETTINGS.look,
    dynamicBlur: Boolean(raw?.dynamicBlur),
  };
}

export function loadSettings(): TizenSettings {
  try {
    const raw = localStorage.getItem(STORAGE_KEY);
    if (raw) return sanitize(JSON.parse(raw));
    const legacy = localStorage.getItem(LEGACY_STORAGE_KEY);
    if (legacy) {
      const migrated = sanitize(JSON.parse(legacy));
      try {
        localStorage.setItem(STORAGE_KEY, JSON.stringify(migrated));
        localStorage.removeItem(LEGACY_STORAGE_KEY);
      } catch {
        // Ignore quota errors
      }
      return migrated;
    }
    return { ...DEFAULT_SETTINGS };
  } catch {
    return { ...DEFAULT_SETTINGS };
  }
}

export function saveSettings(patch: Partial<TizenSettings>): TizenSettings {
  const next = sanitize({ ...loadSettings(), ...patch });
  try {
    localStorage.setItem(STORAGE_KEY, JSON.stringify(next));
  } catch {
    // Ignore quota errors
  }
  return next;
}
