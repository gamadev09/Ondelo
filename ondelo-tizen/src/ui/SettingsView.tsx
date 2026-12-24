import { useEffect, useRef, useState } from 'preact/hooks';
import { TV_NAME } from '../backend/phoneBridge';
import type { TizenSettings } from '../backend/storage';
import { LANGUAGES, t } from '../i18n';
import { lookChanged } from '../quality';
import { SonoraAppMark } from './SonoraLogo';

interface SettingsViewProps {
  settings: TizenSettings;
  onUpdate: (patch: Partial<TizenSettings>) => void;
  onRegisterCancel?: (cancel: (() => void) | null) => void;
}

const FONT_SCALES = [0.9, 1.0, 1.25, 1.5, 2.0];
const LANGUAGE_CHOICES: string[] = ['auto', ...LANGUAGES.map((l) => l.code)];
const LOOK_CHOICES = ['auto', 'full', 'light'] as const;

/** Samsung remote keys the on-screen keyboard sends: Done and Cancel. */
const KEY_IME_DONE = 65376;
const KEY_IME_CANCEL = 65385;

export function SettingsView({ settings, onUpdate, onRegisterCancel }: SettingsViewProps) {
  const [blurb, setBlurb] = useState<string | null>(null);
  const [editingName, setEditingName] = useState(false);
  const nameBtnRef = useRef<HTMLButtonElement>(null);
  const tvName = settings.tvName.trim() || TV_NAME;
  const chosen = LANGUAGES.find((l) => l.code === settings.language);
  const languageName = chosen ? chosen.name : t('automatic');
  const look = settings.look || 'auto';
  const lookName = look === 'full' ? t('lookFull') : look === 'light' ? t('lookLight') : t('automatic');

  const closeNameEdit = (name: string | null) => {
    setEditingName(false);
    if (name !== null) onUpdate({ tvName: name.trim() || TV_NAME });
    window.setTimeout(() => nameBtnRef.current?.focus({ preventScroll: true }), 0);
  };

  return (
    <div class="settings-split">
      <div class="settings-hero">
        <SonoraAppMark size={156} />
        <p class="settings-blurb">{blurb || t('settingsBlurb')}</p>
      </div>

      <div class="settings-list">
        <div class="settings-header">{t('thisTv')}</div>
        {editingName ? (
          <NameField
            initial={tvName}
            onDone={closeNameEdit}
            onRegisterCancel={onRegisterCancel}
          />
        ) : (
          <button
            ref={nameBtnRef}
            class="setting-row focusable"
            onFocus={() => setBlurb(t('tvNameBlurb'))}
            onClick={() => setEditingName(true)}
          >
            <span>{t('tvName')}</span>
            <span class="setting-val">{tvName}</span>
          </button>
        )}
        <button
          class="setting-row focusable"
          onFocus={() => setBlurb(t('languageBlurb'))}
          onClick={() => {
            const idx = LANGUAGE_CHOICES.indexOf(settings.language);
            onUpdate({ language: LANGUAGE_CHOICES[(idx + 1) % LANGUAGE_CHOICES.length] });
            // The blurb on screen was written in the language just left.
            setBlurb(null);
          }}
        >
          <span>{t('language')}</span>
          <span class="setting-val">{languageName}</span>
        </button>

        <div class="settings-header">{t('lyrics')}</div>
        <button
          class="setting-row focusable"
          onFocus={() => setBlurb(t('lyricsSizeBlurb'))}
          onClick={() => {
            const idx = FONT_SCALES.findIndex((s) => Math.abs(s - settings.lyricsFontScale) < 0.05);
            onUpdate({ lyricsFontScale: FONT_SCALES[(idx + 1) % FONT_SCALES.length] });
          }}
        >
          <span>{t('lyricsSize')}</span>
          <span class="setting-val">{Math.round(settings.lyricsFontScale * 100)}%</span>
        </button>
        <button
          class="setting-row focusable"
          onFocus={() => setBlurb(t('lookBlurb'))}
          onClick={() => {
            const idx = LOOK_CHOICES.indexOf(look);
            onUpdate({ look: LOOK_CHOICES[(idx + 1) % LOOK_CHOICES.length] });
            // Settings are saved by the time the screen redraws; let the player know.
            window.setTimeout(lookChanged, 0);
          }}
        >
          <span>{t('look')}</span>
          <span class="setting-val">{lookName}</span>
        </button>
        <button
          class="setting-row focusable"
          onFocus={() => setBlurb(t('dynamicBlurBlurb'))}
          onClick={() => onUpdate({ dynamicBlur: !settings.dynamicBlur })}
        >
          <span>{t('dynamicBlur')}</span>
          <span class="setting-val">{settings.dynamicBlur ? t('on') : t('off')}</span>
        </button>
      </div>
    </div>
  );
}

/** The TV name, typed with the TV's on-screen keyboard. [onDone] gets null when cancelled. */
function NameField({
  initial,
  onDone,
  onRegisterCancel,
}: {
  initial: string;
  onDone: (name: string | null) => void;
  onRegisterCancel?: (cancel: (() => void) | null) => void;
}) {
  const input = useRef<HTMLInputElement>(null);
  const finished = useRef(false);
  const onDoneRef = useRef(onDone);
  onDoneRef.current = onDone;

  const finish = (name: string | null) => {
    if (finished.current) return;
    finished.current = true;
    onDoneRef.current(name);
  };

  useEffect(() => {
    onRegisterCancel?.(() => finish(null));
    return () => {
      onRegisterCancel?.(null);
    };
  }, [onRegisterCancel]);

  useEffect(() => {
    const el = input.current;
    if (!el) return;
    el.focus();
    el.select();
  }, []);

  return (
    <input
      ref={input}
      class="setting-row setting-input focusable"
      data-own-arrows
      type="text"
      maxLength={40}
      defaultValue={initial}
      onKeyDown={(e) => {
        const code = e.keyCode;
        if (e.key === 'Enter' || code === 13 || code === KEY_IME_DONE) {
          e.preventDefault();
          finish((e.currentTarget as HTMLInputElement).value);
        } else if (e.key === 'Escape' || code === KEY_IME_CANCEL) {
          e.preventDefault();
          e.stopPropagation();
          finish(null);
        }
      }}
      onBlur={(e) => finish((e.currentTarget as HTMLInputElement).value)}
    />
  );
}
