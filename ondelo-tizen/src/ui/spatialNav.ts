import { exitApp, isBackKey, registerRemoteKeys } from '../platform';

function getFocusableElements(): HTMLElement[] {
  const modal = document.querySelector<HTMLElement>('[data-modal="true"]');
  const root: ParentNode = modal || document;
  return Array.from(root.querySelectorAll<HTMLElement>('.focusable')).filter((el) => {
    const rect = el.getBoundingClientRect();
    return rect.width > 0 && rect.height > 0 && !el.hasAttribute('disabled');
  });
}

export function focusFirst(): void {
  const list = getFocusableElements();
  if (list.length > 0) {
    list[0].focus({ preventScroll: false });
  }
}

function findNextInDirection(
  current: HTMLElement,
  dir: 'up' | 'down' | 'left' | 'right',
): HTMLElement | null {
  const candidates = getFocusableElements().filter((el) => el !== current);
  if (candidates.length === 0) return null;

  const cr = current.getBoundingClientRect();
  const cx = cr.left + cr.width / 2;
  const cy = cr.top + cr.height / 2;

  let best: HTMLElement | null = null;
  let bestScore = Infinity;

  for (const el of candidates) {
    const r = el.getBoundingClientRect();
    const x = r.left + r.width / 2;
    const y = r.top + r.height / 2;
    const dx = x - cx;
    const dy = y - cy;

    if (dir === 'up' && dy >= -4) continue;
    if (dir === 'down' && dy <= 4) continue;
    if (dir === 'left' && dx >= -4) continue;
    if (dir === 'right' && dx <= 4) continue;

    const primary = dir === 'up' || dir === 'down' ? Math.abs(dy) : Math.abs(dx);
    const secondary = dir === 'up' || dir === 'down' ? Math.abs(dx) : Math.abs(dy);
    const score = primary + secondary * 2.5;
    if (score < bestScore) {
      bestScore = score;
      best = el;
    }
  }

  return best;
}

function scrollIntoSafeZone(el: HTMLElement): void {
  const page = document.querySelector<HTMLElement>('.tv-page');
  if (el.closest('.tv-topbar')) {
    if (page) page.scrollTop = 0;
    return;
  }

  if (page && page.contains(el)) {
    const r = el.getBoundingClientRect();
    const topSafe = 136; // clear the floating top bar
    const bottomSafe = window.innerHeight - 56;
    if (r.top < topSafe) {
      page.scrollTop -= topSafe - r.top;
    } else if (r.bottom > bottomSafe) {
      page.scrollTop += r.bottom - bottomSafe;
    }
  }

  const row = el.closest<HTMLElement>('.tv-row');
  if (row) {
    const r = el.getBoundingClientRect();
    const leftSafe = 64;
    const rightSafe = window.innerWidth - 64;
    if (r.left < leftSafe) {
      row.scrollLeft -= leftSafe - r.left;
    } else if (r.right > rightSafe) {
      row.scrollLeft += r.right - rightSafe;
    }
  }
}

export function installRemoteNav(): () => void {
  registerRemoteKeys();

  const ensureFocus = () => {
    const active = document.activeElement as HTMLElement | null;
    const modal = document.querySelector<HTMLElement>('[data-modal="true"]');
    const outsideModal = modal !== null && (!active || !modal.contains(active));
    if (outsideModal || !active || active === document.body || !document.body.contains(active) || !active.classList.contains('focusable')) {
      focusFirst();
    }
  };

  const onMouseOver = (e: MouseEvent) => {
    const target = e.target as HTMLElement | null;
    const el = target?.closest?.('.focusable') as HTMLElement | null;
    if (!el || el.hasAttribute('disabled')) return;
    const modal = document.querySelector<HTMLElement>('[data-modal="true"]');
    if (modal && !modal.contains(el)) return;
    const rect = el.getBoundingClientRect();
    if (rect.width <= 0 || rect.height <= 0) return;
    const active = document.activeElement as HTMLElement | null;
    if (active && active.tagName === 'INPUT') return;
    if (active !== el) el.focus({ preventScroll: true });
  };

  const onKeyDown = (e: KeyboardEvent) => {
    const code = e.keyCode;
    let dir: 'up' | 'down' | 'left' | 'right' | null = null;
    if (e.key === 'ArrowUp' || code === 38) dir = 'up';
    else if (e.key === 'ArrowDown' || code === 40) dir = 'down';
    else if (e.key === 'ArrowLeft' || code === 37) dir = 'left';
    else if (e.key === 'ArrowRight' || code === 39) dir = 'right';

    if (dir) {
      const active = document.activeElement as HTMLElement | null;
      // A control that uses left/right itself (the scrubber seeks with them) keeps them.
      if ((dir === 'left' || dir === 'right') && active?.hasAttribute('data-own-arrows')) return;
      e.preventDefault();
      if (!active || !active.classList.contains('focusable')) {
        focusFirst();
        return;
      }
      const next = findNextInDirection(active, dir);
      if (next) {
        next.focus({ preventScroll: true });
        scrollIntoSafeZone(next);
      }
      return;
    }

    if (e.key === 'Enter' || code === 13) {
      const active = document.activeElement as HTMLElement | null;
      if (!active || !active.classList.contains('focusable')) {
        e.preventDefault();
        focusFirst();
      }
      return;
    }

    // The remote's Return / Back key (Samsung's or LG's; see platform.ts).
    if (isBackKey(e)) {
      e.preventDefault();
      // A screen or dialog that handles Back cancels this event; only otherwise does the app exit.
      const closedSomething = !window.dispatchEvent(new CustomEvent('ondelo-back', { cancelable: true }));
      if (closedSomething) return;
      exitApp();
    }
  };

  // Tizen hardware key event (fired by hwkey-event="enable" on some Tizen TVs & emulators).
  const onTizenHwKey = (e: Event) => {
    if ((e as any).keyName === 'back') {
      e.preventDefault();
      const closedSomething = !window.dispatchEvent(new CustomEvent('ondelo-back', { cancelable: true }));
      if (closedSomething) return;
      exitApp();
    }
  };

  window.addEventListener('keydown', onKeyDown, true);
  window.addEventListener('tizenhwkey', onTizenHwKey, true);
  document.addEventListener('mouseover', onMouseOver, true);

  const observer = new MutationObserver(() => {
    requestAnimationFrame(ensureFocus);
  });
  observer.observe(document.body, { childList: true, subtree: true });

  requestAnimationFrame(ensureFocus);

  return () => {
    window.removeEventListener('keydown', onKeyDown, true);
    window.removeEventListener('tizenhwkey', onTizenHwKey, true);
    document.removeEventListener('mouseover', onMouseOver, true);
    observer.disconnect();
  };
}
