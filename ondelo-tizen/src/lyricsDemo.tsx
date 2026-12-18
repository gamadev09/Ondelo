import { render } from 'preact';
import { useEffect, useState } from 'preact/hooks';
import type { LyricLine, LyricWord, PlayerState } from './backend/models';
import { LyricsPane } from './ui/NowPlayingView';
import './styles.css';

/**
 * The TV's lyrics, exactly as they run on the TV (the same LyricsPane and styles), on a fake
 * clock with placeholder words: for judging the animation in a browser. Not part of the app.
 */

/** A line whose words last [wordMs] each unless given as [text, ms] pairs. */
function line(timeMs: number, words: Array<string | [string, number]>, background?: Array<string | [string, number]>): LyricLine {
  const build = (list: Array<string | [string, number]>, from: number): LyricWord[] => {
    let at = from;
    return list.map((w) => {
      const [text, ms] = typeof w === 'string' ? [w, 380] : w;
      const word = { startMs: at, endMs: at + ms, text };
      at += ms;
      return word;
    });
  };
  const ws = build(words, timeMs);
  const bgWords = background ? build(background, ws[ws.length - 1].endMs + 150) : undefined;
  return {
    timeMs,
    text: ws.map((w) => w.text).join(' '),
    words: ws,
    background: bgWords ? { text: bgWords.map((w) => w.text).join(' '), words: bgWords } : undefined,
  };
}

const LINES: LyricLine[] = [
  line(1500, ['City', 'lights', 'are', 'fading', 'out', 'tonight']),
  // Backing vocals come with parentheses, as in real lyrics; the TV leaves them out.
  line(4400, ['I', 'keep', 'on', 'running', ['through', 300], ['the', 220], ['rain', 1400]], ['(through', ['the rain)', 700]]),
  line(8000, ['Every', 'window', 'tells', 'a', 'story']),
  line(12000, [['Hold', 900], ['on', 900], ['a', 300], ['little', 500], ['longer', 1600]]),
  line(17000, ['We', 'were', 'golden', 'in', 'the', 'summer', 'heat'], ['(Summer', 'heat)']),
  line(20200, ['Now', "it's", 'cold', 'and', 'I', "can't", 'feel', 'my', 'feet']),
  // An instrumental break: three dots that light up across it.
  { timeMs: 23800, text: '', words: [] },
  line(28500, [['Ooh', 1200], ['ooh', 1200]]),
  line(31500, ['Turn', 'the', 'radio', 'up', 'and', 'let', 'it', 'play']),
  line(35000, ['Sing', 'it', 'back', 'to', 'me', 'like', 'yesterday']),
];
const LOOP_MS = 40_000;

function Demo() {
  const [startedAt, setStartedAt] = useState(() => Date.now());
  const [scale, setScale] = useState(1);
  const [full, setFull] = useState(true);
  const [, setNow] = useState(0);

  useEffect(() => {
    const fit = () => setScale(Math.min(window.innerWidth / 1920, (window.innerHeight - 64) / 1080));
    fit();
    window.addEventListener('resize', fit);
    // Starts over at the end, as a song does.
    const loop = window.setInterval(() => {
      if (Date.now() - startedAt > LOOP_MS) setStartedAt(Date.now());
      setNow(Date.now());
    }, 500);
    return () => {
      window.removeEventListener('resize', fit);
      window.clearInterval(loop);
    };
  }, [startedAt]);

  const player: PlayerState = {
    song: { videoId: 'demo', title: 'Placeholder Song', artist: 'Demo Artist' },
    isPlaying: true,
    isLoading: false,
    position: { positionMs: 0, updatedAtMs: startedAt },
    durationMs: LOOP_MS,
    queue: [],
    queueIndex: 0,
  };

  return (
    <div>
      <div class="demo-bar">
        <span>Sonora TV lyrics — the TV's own code, placeholder words</span>
        <button onClick={() => setStartedAt(Date.now())}>Restart</button>
        <button onClick={() => setFull(!full)}>{full ? 'Showing: Full (newer TVs)' : 'Showing: Light (your TV)'}</button>
        <span>{((Date.now() - startedAt) / 1000).toFixed(0)} s</span>
      </div>
      <div style={{ width: `${1920 * scale}px`, height: `${1080 * scale}px`, overflow: 'hidden', position: 'relative' }}>
        <div style={{ width: '1920px', height: '1080px', transform: `scale(${scale})`, transformOrigin: '0 0', position: 'relative' }}>
          <div class={`fp-root ${full ? 'fp-full' : ''}`}>
            {full ? (
              <div class="fp-backdrop" aria-hidden="true">
                <div class="fp-backdrop-art"><div style={{ width: '100%', height: '100%', background: 'linear-gradient(135deg, #e85d75, #5b7cfa)' }} /></div>
                <div class="fp-backdrop-scrim" />
              </div>
            ) : null}
            <div class="fp-stage">
              <div class="fp-deck">
                <div class="fp-cover" style={{ background: 'linear-gradient(135deg, #e85d75, #5b7cfa)' }} />
                <div class="fp-meta">
                  <div class="fp-title">Placeholder Song</div>
                  <div class="fp-artist">Demo Artist</div>
                </div>
              </div>
              <LyricsPane key={startedAt} lines={LINES} player={player} fontScale={1.2} loading={false} source="Demo" full={full} />
            </div>
          </div>
        </div>
      </div>
    </div>
  );
}

render(<Demo />, document.getElementById('app')!);
