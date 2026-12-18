import { useEffect, useState } from 'preact/hooks';
import { loadSettings } from './backend/storage';
import { newerTv, onTv } from './platform';

/*
 * How much the TV is asked to draw.
 *
 * Full: the cover blurred behind everything, a sweep of light across each word as it's sung
 * (lifting it, with a glow on held notes), lines that shrink back as they pass, and the
 * animated cover. Light: a black background, each word fading to white, still covers. The
 * light look is what a 2020 T4300 can keep at 60 frames a second; the full one took it to
 * 1 to 44.
 *
 * Automatic gives Full to TVs from 2022 on (platform.ts: Tizen 6.5, webOS 22), then watches the frame rate
 * once the lyrics are moving: below [MIN_FPS] it drops to Light for the rest of the session.
 */

export type Look = 'full' | 'light';
/** The Settings choice. */
export type LookSetting = 'auto' | Look;


/** What the full look must hold, measured over a few seconds of lyrics, to keep it. */
export const MIN_FPS = 48;


let slow = false;
const listeners = new Set<() => void>();

export function currentLook(): Look {
  const setting = loadSettings().look;
  if (setting === 'full' || setting === 'light') return setting;
  if (slow) return 'light';
  // Off a TV (a browser showing the demo page) the full look is the one to see.
  return !onTv() || newerTv() ? 'full' : 'light';
}

/** Whether the frame rate is still being judged: Automatic, and the full look so far. */
export function judgingFrameRate(): boolean {
  const setting = loadSettings().look;
  return (setting === 'auto' || !setting) && !slow && currentLook() === 'full';
}

/**
 * Whether to try the animated cover: newer TVs only, whatever the look. A 2020 T4300 can't
 * decode the clips, and failed tries froze its picture (ANIMATED_COVER.md), so forcing Full in
 * Settings doesn't bring it back there.
 */
export function animatedCoverAllowed(): boolean {
  return !onTv() || newerTv();
}

/** A measured frame rate: too low, and Automatic falls back to the light look. */
export function reportFrameRate(fps: number) {
  if (!judgingFrameRate() || fps >= MIN_FPS) return;
  slow = true;
  lookChanged();
}

/** For Settings, after the choice changes. */
export function lookChanged() {
  listeners.forEach((l) => l());
}

/** The look, kept current as it changes. */
export function useLook(): Look {
  const [look, setLook] = useState(currentLook);
  useEffect(() => {
    const update = () => setLook(currentLook());
    listeners.add(update);
    return () => {
      listeners.delete(update);
    };
  }, []);
  return look;
}
