import { render } from 'preact';
import { useEffect, useState } from 'preact/hooks';
import type { PlayerState } from './backend/models';
import { startCastListening, TV_NAME } from './backend/phoneBridge';
import { tizenPlayer } from './backend/player';
import { loadSettings, saveSettings, type TizenSettings } from './backend/storage';
import { t } from './i18n';
import { NowPlayingView } from './ui/NowPlayingView';
import { SettingsView } from './ui/SettingsView';
import { SonoraAppMark } from './ui/SonoraLogo';
import { installRemoteNav } from './ui/spatialNav';
import './styles.css';

/**
 * Sonora TV is a screen and speaker for Sonora on phones and computers. Any of them on this
 * Wi-Fi lists the TV in its cast button; picking it plays here, with the lyrics and the
 * animated artwork. Until then the TV waits.
 */
function App() {
  const [settings, setSettings] = useState<TizenSettings>(() => loadSettings());
  const [showSettings, setShowSettings] = useState(false);
  const [devices, setDevices] = useState<string[]>([]);
  const [player, setPlayer] = useState<PlayerState>(() => tizenPlayer.getState());

  useEffect(() => {
    const unsub = tizenPlayer.subscribe(setPlayer);
    const uninstallNav = installRemoteNav();
    const stopListening = startCastListening(setDevices);
    return () => {
      unsub();
      uninstallNav();
      stopListening();
    };
  }, []);

  // A cast takes over the screen, settings or not.
  useEffect(() => {
    if (player.song) setShowSettings(false);
  }, [player.song ? player.song.videoId : null]);

  const update = (patch: Partial<TizenSettings>) => setSettings(saveSettings(patch));
  const tvName = settings.tvName.trim() || TV_NAME;

  if (player.song) {
    // Back leaves Now Playing up: the device casting decides what plays here, and stops it.
    return <NowPlayingView player={player} lyricsFontScale={settings.lyricsFontScale} onClose={() => undefined} />;
  }

  if (showSettings) {
    return (
      <div class="tv-canvas">
        <main class="tv-page">
          <SettingsView settings={settings} onUpdate={update} />
        </main>
        <BackTo onBack={() => setShowSettings(false)} />
      </div>
    );
  }

  return (
    <div class="tv-wait">
      <SonoraAppMark size={148} />
      <h1 class="tv-wait-title">{t('waitTitle')}</h1>
      <p class="tv-wait-msg">{t('waitMsg', { name: tvName })}</p>
      <div class={`tv-wait-status ${devices.length > 0 ? 'online' : ''}`}>
        <span class="tv-wait-dot" />
        {devices.length > 0 ? t('connectedTo', { names: devices.join(', ') }) : t('searching')}
      </div>
      <button class="setup-btn focusable tv-wait-settings" onClick={() => setShowSettings(true)}>
        {t('settings')}
      </button>
    </div>
  );
}

/** Back on the remote closes Settings. */
function BackTo({ onBack }: { onBack: () => void }) {
  useEffect(() => {
    const handler = (e: Event) => {
      e.preventDefault();
      onBack();
    };
    window.addEventListener('sonora-back', handler);
    return () => window.removeEventListener('sonora-back', handler);
  }, [onBack]);
  return null;
}

render(<App />, document.getElementById('app')!);
