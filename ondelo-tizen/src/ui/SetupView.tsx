import { useState } from 'preact/hooks';
import { discoverPhoneOnLan, pairWithPhone } from '../backend/phoneBridge';
import type { TizenSettings } from '../backend/storage';
import { SonoraAppMark } from './SonoraLogo';

type SetupStep = 'welcome' | 'signin' | 'done';

interface SetupViewProps {
  settings: TizenSettings;
  onUpdateSettings: (patch: Partial<TizenSettings>) => void;
  onComplete: () => void;
}

export function SetupView({ onUpdateSettings, onComplete }: SetupViewProps) {
  const [step, setStep] = useState<SetupStep>('welcome');
  const [pairStatus, setPairStatus] = useState<string>('Open Sonora on your phone or computer, then press Connect on Wi-Fi.');
  const [pairing, setPairing] = useState(false);

  const handleLanPair = async () => {
    setPairing(true);
    setPairStatus('Searching your Wi-Fi for Sonora…');
    try {
      const phone = await discoverPhoneOnLan();
      if (!phone) {
        setPairStatus('Nothing found. Open Sonora on your computer, or Settings → Pair with TV on your phone, and try again.');
        return;
      }
      setPairStatus(`Found ${phone.deviceName} (${phone.ip}). Signing in…`);
      const res = await pairWithPhone(phone.ip);
      onUpdateSettings({ cookie: res.cookie, phoneHost: phone.ip, phoneName: res.deviceName });
      setPairStatus(`Signed in via ${res.deviceName}!`);
      window.setTimeout(() => setStep('done'), 900);
    } catch (e: any) {
      setPairStatus(e?.message ?? 'Could not connect to your phone on Wi-Fi.');
    } finally {
      setPairing(false);
    }
  };

  if (step === 'welcome') {
    return (
      <div class="setup-root">
        <div class="setup-page">
          <div class="setup-hero">
            <SonoraAppMark size={136} />
          </div>
          <h1 class="setup-title">Welcome to Sonora</h1>
          <div class="setup-stack">
            <button class="setup-btn primary focusable" onClick={() => setStep('signin')}>
              Continue
            </button>
          </div>
        </div>
      </div>
    );
  }

  if (step === 'signin') {
    return (
      <div class="setup-root">
        <div class="setup-page">
          <h1 class="setup-title">Connect Your Phone or Computer</h1>
          <p class="setup-msg">
            Connect over your local Wi-Fi — no camera needed.
          </p>
          <div class="setup-qr-card">
            <div class="setup-qr-steps">
              <div class="setup-step-line"><span>1</span> Put your phone or computer on the same Wi-Fi.</div>
              <div class="setup-step-line"><span>2</span> Open Sonora (on a phone: Settings → Pair with TV).</div>
              <div class="setup-step-line"><span>3</span> Press Connect on Wi-Fi below.</div>
              <p class="setup-msg" style={{ fontSize: '18px', marginTop: '8px' }}>{pairStatus}</p>
            </div>
          </div>
          <div class="setup-stack">
            <button class="setup-btn primary focusable" disabled={pairing} onClick={() => void handleLanPair()}>
              {pairing ? 'Connecting…' : 'Connect on Wi-Fi'}
            </button>

          </div>
        </div>
      </div>
    );
  }

  return (
    <div class="setup-root">
      <div class="setup-page">
        <div class="setup-hero">
          <svg viewBox="0 0 24 24" width="92" height="92" fill="#FFFFFF">
            <path d="M12 2C6.48 2 2 6.48 2 12s4.48 10 10 10 10-4.48 10-10S17.52 2 12 2zm-2 15-5-5 1.41-1.41L10 14.17l7.59-7.59L19 8l-9 9z" />
          </svg>
        </div>
        <h1 class="setup-title">You&apos;re All Set</h1>
        <p class="setup-msg">Now play something in Ondelo and choose Ondelo TV from AirPlay or Output.</p>
        <div class="setup-stack">
          <button class="setup-btn primary focusable" onClick={onComplete}>
            Done
          </button>
        </div>
      </div>
    </div>
  );
}
