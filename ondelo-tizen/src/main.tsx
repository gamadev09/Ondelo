import { render } from 'preact';
import { useCallback, useEffect, useRef, useState } from 'preact/hooks';
import type { PlayerState } from './backend/models';
import { startCastListening, TV_NAME } from './backend/phoneBridge';
import { tizenPlayer } from './backend/player';
import { loadSettings, saveSettings, type TizenSettings } from './backend/storage';
import { currentLanguage, t } from './i18n';
import {
  exitApp,
  isNetworkConnected,
  setScreenSaver,
  subscribeNetworkState,
  USES_SYSTEM_EXIT_DIALOG,
} from './platform';
import { NowPlayingView } from './ui/NowPlayingView';
import { SettingsView } from './ui/SettingsView';
import { SonoraAppMark } from './ui/SonoraLogo';
import { installRemoteNav } from './ui/spatialNav';
import './styles.css';

function isDocumentHidden(): boolean {
  return Boolean(document.hidden || (document as any).webkitHidden);
}

/**
 * Ondelo TV is a screen and speaker for Ondelo on phones and computers. Any of them on this
 * Wi-Fi lists the TV in its cast button; picking it plays here, with the lyrics and the
 * animated artwork. Until then the TV waits.
 */
function App() {
  const [settings, setSettings] = useState<TizenSettings>(() => loadSettings());
  const [showSettings, setShowSettings] = useState(false);
  const [showExitDialog, setShowExitDialog] = useState(false);
  const [networkOnline, setNetworkOnline] = useState(true);
  const [appHidden, setAppHidden] = useState<boolean>(() => isDocumentHidden());
  const [devices, setDevices] = useState<string[]>([]);
  const [player, setPlayer] = useState<PlayerState>(() => tizenPlayer.getState());

  const showExitDialogRef = useRef(showExitDialog);
  showExitDialogRef.current = showExitDialog;
  const networkOnlineRef = useRef(networkOnline);
  networkOnlineRef.current = networkOnline;
  const hasSongRef = useRef(Boolean(player.song));
  hasSongRef.current = Boolean(player.song);
  const showSettingsRef = useRef(showSettings);
  showSettingsRef.current = showSettings;
  const cancelNameEditRef = useRef<(() => void) | null>(null);

  const registerCancelNameEdit = useCallback((cancel: (() => void) | null) => {
    cancelNameEditRef.current = cancel;
  }, []);

  const stopFromUser = useCallback(() => {
    tizenPlayer.stopByUser();
  }, []);

  const checkNetwork = useCallback(() => {
    void isNetworkConnected().then((connected) => setNetworkOnline(connected));
  }, []);

  useEffect(() => {
    const unsub = tizenPlayer.subscribe(setPlayer);
    const uninstallNav = installRemoteNav();
    const unsubNetwork = subscribeNetworkState(setNetworkOnline);
    checkNetwork();

    const onVisibility = () => {
      const hidden = isDocumentHidden();
      setAppHidden(hidden);
      if (!hidden) checkNetwork();
    };
    document.addEventListener('visibilitychange', onVisibility);
    document.addEventListener('webkitvisibilitychange', onVisibility);

    const onBack = (e: Event) => {
      e.preventDefault();
      if (showExitDialogRef.current) {
        setShowExitDialog(false);
      } else if (!networkOnlineRef.current) {
        if (USES_SYSTEM_EXIT_DIALOG) exitApp();
        else setShowExitDialog(true);
      } else if (hasSongRef.current) {
        tizenPlayer.stopByUser();
      } else if (showSettingsRef.current) {
        if (cancelNameEditRef.current) cancelNameEditRef.current();
        else setShowSettings(false);
      } else {
        if (USES_SYSTEM_EXIT_DIALOG) exitApp();
        else setShowExitDialog(true);
      }
    };
    window.addEventListener('ondelo-back', onBack);

    return () => {
      unsub();
      uninstallNav();
      unsubNetwork();
      document.removeEventListener('visibilitychange', onVisibility);
      document.removeEventListener('webkitvisibilitychange', onVisibility);
      window.removeEventListener('ondelo-back', onBack);
      setScreenSaver(true);
    };
  }, [checkNetwork]);

  // Keep <html lang> and text direction in sync with the active UI language.
  useEffect(() => {
    const lang = currentLanguage();
    document.documentElement.lang = lang;
    document.documentElement.dir = lang === 'ar' ? 'rtl' : 'ltr';
  }, [settings.language]);

  // Prevent the TV screensaver during active playback, and re-enable it when paused, stopped, or hidden.
  const activePlayback = Boolean(player.song && player.isPlaying && !appHidden);
  useEffect(() => {
    setScreenSaver(!activePlayback);
  }, [activePlayback]);

  // Stop playback and pause LAN discovery whenever offline or backgrounded.
  const canListen = networkOnline && !appHidden;
  useEffect(() => {
    if (!canListen) {
      tizenPlayer.stop();
      setDevices([]);
      setScreenSaver(true);
      return;
    }
    const stopListening = startCastListening(setDevices);
    return () => stopListening();
  }, [canListen]);

  // A cast takes over the screen, settings or not.
  useEffect(() => {
    if (player.song) setShowSettings(false);
  }, [player.song ? player.song.videoId : null]);

  const update = (patch: Partial<TizenSettings>) => setSettings(saveSettings(patch));
  const tvName = settings.tvName.trim() || TV_NAME;

  let screen;
  if (player.song) {
    screen = <NowPlayingView player={player} lyricsFontScale={settings.lyricsFontScale} onClose={stopFromUser} />;
  } else if (showSettings) {
    screen = (
      <div class="tv-canvas">
        <main class="tv-page">
          <SettingsView settings={settings} onUpdate={update} onRegisterCancel={registerCancelNameEdit} />
        </main>
      </div>
    );
  } else {
    screen = (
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

  return (
    <div class="tv-canvas">
      {screen}
      {!networkOnline && !showExitDialog ? (
        <div class="tv-modal-overlay" data-modal="true" role="dialog" aria-modal="true">
          <div class="tv-modal-card">
            <h2 class="tv-modal-title">{t('networkDisconnectedTitle')}</h2>
            <p class="tv-modal-msg">{t('networkDisconnectedMsg')}</p>
            <div class="tv-modal-actions">
              <button class="setup-btn primary focusable" onClick={checkNetwork}>
                {t('retry')}
              </button>
            </div>
          </div>
        </div>
      ) : null}
      {showExitDialog ? (
        <div class="tv-modal-overlay" data-modal="true" role="dialog" aria-modal="true">
          <div class="tv-modal-card">
            <h2 class="tv-modal-title">{t('exitTitle')}</h2>
            <p class="tv-modal-msg">{t('exitMsg')}</p>
            <div class="tv-modal-actions">
              <button class="setup-btn primary focusable" onClick={() => setShowExitDialog(false)}>
                {t('cancel')}
              </button>
              <button class="setup-btn focusable" onClick={() => exitApp()}>
                {t('exit')}
              </button>
            </div>
          </div>
        </div>
      ) : null}
    </div>
  );
}

render(<App />, document.getElementById('app')!);
