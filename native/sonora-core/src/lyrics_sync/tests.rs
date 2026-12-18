use super::*;

const RATE: u32 = 16_000;

/// Small deterministic generator so tests never depend on a crate or the clock.
struct Rng(u64);

impl Rng {
    fn next(&mut self) -> f32 {
        self.0 = self.0.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
        ((self.0 >> 33) as f32) / (u32::MAX >> 1) as f32
    }
    fn range(&mut self, lo: f32, hi: f32) -> f32 {
        lo + (hi - lo) * self.next()
    }
}

/// Irregular lyric lines over `song_ms`, starting after `intro_ms`.
fn make_lines(seed: u64, intro_ms: i64, song_ms: i64, with_end: bool) -> Vec<LineSpan> {
    let mut rng = Rng(seed);
    let mut lines = Vec::new();
    let mut t = intro_ms;
    while t < song_ms - 6_000 {
        let len = rng.range(1_500.0, 4_000.0) as i64;
        let words = (len / 400).max(2) as u32;
        lines.push(LineSpan { start_ms: t, end_ms: if with_end { Some(t + len) } else { None }, words });
        t += len + rng.range(300.0, 4_000.0) as i64;
    }
    lines
}

/// A fake song: constant bass, a beat, broadband noise, and a voice that is
/// only present while a line is sung, `vocal_shift_ms` later than the lyrics say.
fn make_song(lines: &[LineSpan], song_ms: i64, vocal_shift_ms: i64, voice_level: f32, seed: u64) -> Vec<f32> {
    let n = (song_ms as usize) * RATE as usize / 1000;
    let mut rng = Rng(seed);
    let mut out = vec![0.0f32; n];
    let two_pi = 2.0 * std::f32::consts::PI;
    for (i, s) in out.iter_mut().enumerate() {
        let t = i as f32 / RATE as f32;
        let beat_phase = (t * 2.0).fract(); // 120 bpm
        let kick = (-beat_phase * 30.0).exp() * (two_pi * 55.0 * t).sin();
        let bass = 0.3 * (two_pi * 82.0 * t).sin();
        let noise = 0.05 * (rng.next() * 2.0 - 1.0);
        *s = 0.5 * kick + bass + noise;
    }
    for line in lines {
        let end = line.end_ms.unwrap_or(line.start_ms + line.words as i64 * 380);
        let a = ((line.start_ms + vocal_shift_ms).max(0) as usize) * RATE as usize / 1000;
        let b = (((end + vocal_shift_ms).max(0) as usize) * RATE as usize / 1000).min(n);
        for i in a..b {
            let t = i as f32 / RATE as f32;
            let pitch = 220.0 * (1.0 + 0.01 * (two_pi * 5.0 * t).sin());
            let mut v = 0.0;
            for h in 1..=6 {
                v += (two_pi * pitch * h as f32 * t).sin() / h as f32;
            }
            // Syllable-like wobble so the voice isn't a flat block.
            let syllables = 0.6 + 0.4 * (two_pi * 3.0 * t).sin().abs();
            out[i] += voice_level * v * syllables;
        }
    }
    out
}

fn assert_close(actual: i64, expected: i64, tolerance: i64) {
    assert!((actual - expected).abs() <= tolerance, "offset {actual} ms, expected {expected} ms ± {tolerance}");
}

#[test]
fn finds_lyrics_that_run_early() {
    // Music video with a 3.2 s intro: singing happens 3.2 s after the lyrics say.
    let song = 120_000;
    let lines = make_lines(7, 8_000, song, true);
    let audio = make_song(&lines, song, 3_200, 0.25, 1);
    let est = estimate_offset_from_audio(&audio, RATE, &lines, SyncOptions::default()).unwrap();
    eprintln!("{est:?}");
    assert!(est.accepted, "{est:?}");
    assert_close(est.offset_ms, 3_200, 60);
}

#[test]
fn finds_lyrics_that_run_late() {
    let song = 120_000;
    let lines = make_lines(11, 12_000, song, true);
    let audio = make_song(&lines, song, -1_500, 0.25, 2);
    let est = estimate_offset_from_audio(&audio, RATE, &lines, SyncOptions::default()).unwrap();
    eprintln!("{est:?}");
    assert!(est.accepted, "{est:?}");
    assert_close(est.offset_ms, -1_500, 60);
}

#[test]
fn leaves_correct_lyrics_alone() {
    let song = 120_000;
    let lines = make_lines(23, 6_000, song, true);
    let audio = make_song(&lines, song, 0, 0.25, 3);
    let est = estimate_offset_from_audio(&audio, RATE, &lines, SyncOptions::default()).unwrap();
    eprintln!("{est:?}");
    assert!(est.accepted, "{est:?}");
    assert_eq!(est.offset_ms, 0);
}

#[test]
fn works_without_line_end_times() {
    // Plain LRC: only start stamps, lengths guessed from word counts.
    let song = 120_000;
    let lines = make_lines(31, 9_000, song, false);
    let audio = make_song(&lines, song, 2_000, 0.25, 4);
    let est = estimate_offset_from_audio(&audio, RATE, &lines, SyncOptions::default()).unwrap();
    eprintln!("{est:?}");
    assert!(est.accepted, "{est:?}");
    assert_close(est.offset_ms, 2_000, 100);
}

#[test]
fn quiet_voice_under_the_band_still_works() {
    let song = 150_000;
    let lines = make_lines(41, 10_000, song, true);
    let audio = make_song(&lines, song, 4_500, 0.08, 5);
    let est = estimate_offset_from_audio(&audio, RATE, &lines, SyncOptions::default()).unwrap();
    eprintln!("{est:?}");
    assert!(est.accepted, "{est:?}");
    assert_close(est.offset_ms, 4_500, 100);
}

#[test]
fn instrumental_audio_is_not_accepted() {
    // Lyrics for a song, but the audio has no voice at all: must not guess.
    let song = 120_000;
    let lines = make_lines(53, 8_000, song, true);
    let audio = make_song(&lines, song, 0, 0.0, 6);
    if let Some(est) = estimate_offset_from_audio(&audio, RATE, &lines, SyncOptions::default()) {
        eprintln!("{est:?}");
        assert!(!est.accepted, "{est:?}");
    }
}

#[test]
fn wrong_lyrics_are_not_accepted() {
    // Lines from a different song than the one playing.
    let song = 120_000;
    let sung = make_lines(61, 8_000, song, true);
    let other = make_lines(62, 5_000, song, true);
    let audio = make_song(&sung, song, 0, 0.25, 7);
    if let Some(est) = estimate_offset_from_audio(&audio, RATE, &other, SyncOptions::default()) {
        eprintln!("{est:?}");
        assert!(!est.accepted, "{est:?}");
    }
}

#[test]
fn too_little_to_go_on_returns_none() {
    let lines = vec![LineSpan { start_ms: 1_000, end_ms: Some(2_000), words: 3 }];
    let audio = vec![0.0f32; RATE as usize * 30];
    assert!(estimate_offset_from_audio(&audio, RATE, &lines, SyncOptions::default()).is_none());
    assert!(estimate_offset_from_audio(&[], RATE, &make_lines(1, 0, 60_000, true), SyncOptions::default()).is_none());
}

#[test]
fn activity_curve_marks_lines_and_onsets() {
    let lines = [
        LineSpan { start_ms: 1_000, end_ms: Some(2_000), words: 3 },
        LineSpan { start_ms: 3_000, end_ms: None, words: 2 },
    ];
    // Frames are 50 ms: 1 000 ms is frame 20.
    let curve = lyrics_activity(&lines, 100);
    assert_eq!(curve[20], 1.5); // onset bump on the first frame of line 1
    assert_eq!(curve[30], 1.0); // inside line 1
    assert_eq!(curve[50], 0.0); // between lines
    assert!(curve[61] > 0.0); // line 2, guessed length 800 ms
    assert_eq!(curve[80], 0.0);
}

#[test]
fn downmix_averages_channels() {
    assert_eq!(downmix_stereo(&[1.0, 0.0, 0.5, 0.5, 0.2]), vec![0.5, 0.5]);
}
