//! Automatic lyrics offset detection.
//!
//! Lyrics from a database are usually timed against one release of a song
//! (often the album version), while the audio being played may be a different
//! cut: a music video with an intro, a radio edit, an upload with silence at
//! the start. The words are right but every line arrives early or late by the
//! same amount.
//!
//! This module estimates that constant shift from the audio itself:
//!
//! 1. [`vocal_envelope`] turns audio into a "how much singing is there"
//!    curve: energy in the voice band (about 250 Hz – 4 kHz), one value per
//!    frame. Feeding it a separated vocal stem gives a much cleaner curve, but
//!    the full mix works too.
//! 2. [`lyrics_activity`] builds the matching curve from the lyrics: high
//!    while a line is being sung, with an extra bump at each line start.
//! 3. [`estimate_offset`] slides the lyrics curve over the audio curve and
//!    picks the shift where they agree best (normalised correlation), refined
//!    between frames with a parabola. The result is only marked `accepted`
//!    when that best shift clearly stands out from the others.
//!
//! The offset follows the convention "add this to every lyric timestamp".

/// Length of one analysis frame in milliseconds.
pub const FRAME_MS: u32 = 50;

/// One lyric line as timestamps in milliseconds. `end_ms` is `None` when the
/// source only gives start times.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct LineSpan {
    pub start_ms: i64,
    pub end_ms: Option<i64>,
    /// Number of words, used to guess the length of lines without an end time.
    pub words: u32,
}

/// Outcome of [`estimate_offset`].
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct SyncEstimate {
    /// Milliseconds to add to every lyric timestamp.
    pub offset_ms: i64,
    /// Correlation at the chosen offset, -1..1.
    pub score: f32,
    /// How far the best score stands above the typical score, in standard deviations.
    pub prominence: f32,
    /// True when the estimate is trustworthy enough to apply automatically.
    pub accepted: bool,
}

/// Tunables for [`estimate_offset`].
#[derive(Clone, Copy, Debug)]
pub struct SyncOptions {
    /// Largest shift to consider in either direction.
    pub max_shift_ms: i64,
    /// Minimum correlation for an estimate to be accepted.
    pub min_score: f32,
    /// Minimum prominence for an estimate to be accepted.
    pub min_prominence: f32,
    /// Shifts smaller than this are reported as zero; not worth correcting.
    pub dead_zone_ms: i64,
}

impl Default for SyncOptions {
    fn default() -> Self {
        SyncOptions { max_shift_ms: 20_000, min_score: 0.15, min_prominence: 4.0, dead_zone_ms: 120 }
    }
}

// ---------------------------------------------------------------------------
// Audio side
// ---------------------------------------------------------------------------

/// Second-order IIR filter (direct form I), coefficients normalised by a0.
#[derive(Clone, Copy)]
struct Biquad {
    b0: f32,
    b1: f32,
    b2: f32,
    a1: f32,
    a2: f32,
    x1: f32,
    x2: f32,
    y1: f32,
    y2: f32,
}

impl Biquad {
    fn new(b: [f64; 3], a: [f64; 3]) -> Self {
        let n = a[0];
        Biquad {
            b0: (b[0] / n) as f32,
            b1: (b[1] / n) as f32,
            b2: (b[2] / n) as f32,
            a1: (a[1] / n) as f32,
            a2: (a[2] / n) as f32,
            x1: 0.0,
            x2: 0.0,
            y1: 0.0,
            y2: 0.0,
        }
    }

    /// Butterworth-style high-pass (Q = 1/sqrt 2).
    fn high_pass(cutoff_hz: f64, rate: f64) -> Self {
        let (cos, alpha) = Self::angle(cutoff_hz, rate);
        let b0 = (1.0 + cos) / 2.0;
        Biquad::new([b0, -(1.0 + cos), b0], [1.0 + alpha, -2.0 * cos, 1.0 - alpha])
    }

    /// Butterworth-style low-pass (Q = 1/sqrt 2).
    fn low_pass(cutoff_hz: f64, rate: f64) -> Self {
        let (cos, alpha) = Self::angle(cutoff_hz, rate);
        let b0 = (1.0 - cos) / 2.0;
        Biquad::new([b0, 1.0 - cos, b0], [1.0 + alpha, -2.0 * cos, 1.0 - alpha])
    }

    fn angle(cutoff_hz: f64, rate: f64) -> (f64, f64) {
        let w = 2.0 * std::f64::consts::PI * cutoff_hz / rate;
        let q = std::f64::consts::FRAC_1_SQRT_2;
        (w.cos(), w.sin() / (2.0 * q))
    }

    #[inline]
    fn run(&mut self, x: f32) -> f32 {
        let y = self.b0 * x + self.b1 * self.x1 + self.b2 * self.x2 - self.a1 * self.y1 - self.a2 * self.y2;
        self.x2 = self.x1;
        self.x1 = x;
        self.y2 = self.y1;
        self.y1 = y;
        y
    }
}

/// Voice-band energy of mono audio, one value per [`FRAME_MS`] frame,
/// log-compressed. Returns an empty vector for empty input or a bad rate.
pub fn vocal_envelope(samples: &[f32], sample_rate: u32) -> Vec<f32> {
    if samples.is_empty() || sample_rate < 8_000 {
        return Vec::new();
    }
    let rate = sample_rate as f64;
    let upper = (rate / 2.0 * 0.9).min(4_000.0);
    // Two of each for a steeper slope: drums and bass below, cymbals above.
    let mut filters = [
        Biquad::high_pass(250.0, rate),
        Biquad::high_pass(250.0, rate),
        Biquad::low_pass(upper, rate),
        Biquad::low_pass(upper, rate),
    ];
    let hop = (sample_rate as usize * FRAME_MS as usize / 1000).max(1);
    let mut out = Vec::with_capacity(samples.len() / hop + 1);
    let mut sum = 0.0f64;
    let mut count = 0usize;
    for &s in samples {
        let mut v = s;
        for f in filters.iter_mut() {
            v = f.run(v);
        }
        sum += (v as f64) * (v as f64);
        count += 1;
        if count == hop {
            out.push(compress(sum / count as f64));
            sum = 0.0;
            count = 0;
        }
    }
    if count > hop / 2 {
        out.push(compress(sum / count as f64));
    }
    out
}

fn compress(mean_square: f64) -> f32 {
    // Roughly decibels, floored so digital silence doesn't dominate.
    (10.0 * (mean_square + 1e-9).log10()).max(-90.0) as f32
}

/// Mixes interleaved stereo down to mono.
pub fn downmix_stereo(interleaved: &[f32]) -> Vec<f32> {
    interleaved.chunks_exact(2).map(|p| 0.5 * (p[0] + p[1])).collect()
}

// ---------------------------------------------------------------------------
// Lyrics side
// ---------------------------------------------------------------------------

/// Typical sung word length when a line has no end time.
const MS_PER_WORD: i64 = 380;

/// "Singing expected" curve for the lyrics, one value per [`FRAME_MS`] frame,
/// `frames` long. Lines are 1.0 while sung, starts get an extra short bump
/// because singing onsets are the sharpest feature in the audio curve.
pub fn lyrics_activity(lines: &[LineSpan], frames: usize) -> Vec<f32> {
    let mut curve = vec![0.0f32; frames];
    let frame = FRAME_MS as i64;
    let mut sorted: Vec<LineSpan> = lines.iter().copied().filter(|l| l.start_ms >= 0).collect();
    sorted.sort_by_key(|l| l.start_ms);
    for (i, line) in sorted.iter().enumerate() {
        let next_start = sorted.get(i + 1).map(|n| n.start_ms);
        let guessed = line.start_ms + (line.words.max(1) as i64 * MS_PER_WORD).clamp(800, 6_000);
        let mut end = line.end_ms.filter(|&e| e > line.start_ms).unwrap_or(guessed);
        if let Some(n) = next_start {
            end = end.min(n.max(line.start_ms + frame));
        }
        let a = (line.start_ms / frame) as usize;
        let b = ((end + frame - 1) / frame) as usize;
        for t in a..b.min(frames) {
            curve[t] = curve[t].max(1.0);
        }
        // Onset bump over the first ~200 ms of the line.
        for k in 0..4usize {
            let t = a + k;
            if t < frames {
                curve[t] += 0.5 * (1.0 - k as f32 / 4.0);
            }
        }
    }
    curve
}

// ---------------------------------------------------------------------------
// Matching
// ---------------------------------------------------------------------------

/// Removes the slow trend from an envelope (a moving average over ~4 s) and
/// scales it to unit variance, so loudness changes across the song don't
/// outweigh the on/off pattern of the singing.
fn detrend_and_standardise(env: &[f32]) -> Vec<f32> {
    let n = env.len();
    if n == 0 {
        return Vec::new();
    }
    let radius = (2_000 / FRAME_MS as usize).max(1);
    let mut prefix = vec![0.0f64; n + 1];
    for i in 0..n {
        prefix[i + 1] = prefix[i] + env[i] as f64;
    }
    let mut out: Vec<f32> = (0..n)
        .map(|i| {
            let lo = i.saturating_sub(radius);
            let hi = (i + radius + 1).min(n);
            let mean = (prefix[hi] - prefix[lo]) / (hi - lo) as f64;
            (env[i] as f64 - mean) as f32
        })
        .collect();
    standardise(&mut out);
    out
}

fn standardise(v: &mut [f32]) {
    if v.is_empty() {
        return;
    }
    let mean = v.iter().map(|&x| x as f64).sum::<f64>() / v.len() as f64;
    let var = v.iter().map(|&x| (x as f64 - mean).powi(2)).sum::<f64>() / v.len() as f64;
    let sd = var.sqrt();
    for x in v.iter_mut() {
        *x = if sd > 1e-9 { ((*x as f64 - mean) / sd) as f32 } else { 0.0 };
    }
}

/// Pearson correlation of `audio[t]` with `lyrics[t - shift]` over the frames
/// where both exist. Needs a reasonable overlap to mean anything.
fn correlation_at(audio: &[f32], lyrics: &[f32], shift: isize) -> Option<f32> {
    let n = audio.len() as isize;
    let m = lyrics.len() as isize;
    let start = shift.max(0);
    let end = n.min(m + shift);
    let len = end - start;
    if len < (10_000 / FRAME_MS as isize) {
        return None;
    }
    let (mut sa, mut sl, mut saa, mut sll, mut sal) = (0.0f64, 0.0f64, 0.0f64, 0.0f64, 0.0f64);
    for t in start..end {
        let a = audio[t as usize] as f64;
        let l = lyrics[(t - shift) as usize] as f64;
        sa += a;
        sl += l;
        saa += a * a;
        sll += l * l;
        sal += a * l;
    }
    let k = len as f64;
    let cov = sal - sa * sl / k;
    let va = saa - sa * sa / k;
    let vl = sll - sl * sl / k;
    if va <= 1e-12 || vl <= 1e-12 {
        return None;
    }
    Some((cov / (va * vl).sqrt()) as f32)
}

/// Finds the shift that best lines the lyrics up with the singing in `envelope`
/// (output of [`vocal_envelope`]). Returns `None` when there is too little
/// audio or too few timed lines to say anything.
pub fn estimate_offset(envelope: &[f32], lines: &[LineSpan], options: SyncOptions) -> Option<SyncEstimate> {
    if envelope.len() < (20_000 / FRAME_MS as usize) || lines.len() < 4 {
        return None;
    }
    let audio = detrend_and_standardise(envelope);
    let mut lyrics = lyrics_activity(lines, envelope.len());
    if lyrics.iter().all(|&v| v == 0.0) {
        return None;
    }
    standardise(&mut lyrics);

    let max_shift = (options.max_shift_ms / FRAME_MS as i64) as isize;
    let shifts: Vec<isize> = (-max_shift..=max_shift).collect();
    let scores: Vec<Option<f32>> = shifts.iter().map(|&s| correlation_at(&audio, &lyrics, s)).collect();

    let valid: Vec<f32> = scores.iter().flatten().copied().collect();
    if valid.len() < 10 {
        return None;
    }
    let (best_i, best) = scores
        .iter()
        .enumerate()
        .filter_map(|(i, s)| s.map(|v| (i, v)))
        // Prefer the smaller shift on (near) ties.
        .max_by(|(ia, a), (ib, b)| {
            a.partial_cmp(b)
                .unwrap_or(std::cmp::Ordering::Equal)
                .then_with(|| shifts[*ib].abs().cmp(&shifts[*ia].abs()))
        })?;

    // Prominence: how unusual the peak is compared with the other shifts,
    // ignoring its immediate neighbourhood (which is high by construction).
    let guard = (1_000 / FRAME_MS as usize) as isize;
    let others: Vec<f32> = scores
        .iter()
        .enumerate()
        .filter(|(i, _)| (*i as isize - best_i as isize).abs() > guard)
        .filter_map(|(_, s)| *s)
        .collect();
    let prominence = if others.len() >= 5 {
        let mean = others.iter().map(|&x| x as f64).sum::<f64>() / others.len() as f64;
        let sd = (others.iter().map(|&x| (x as f64 - mean).powi(2)).sum::<f64>() / others.len() as f64).sqrt();
        if sd > 1e-9 { ((best as f64 - mean) / sd) as f32 } else { 0.0 }
    } else {
        0.0
    };

    // Sub-frame refinement with a parabola through the peak and its neighbours.
    let mut refined = shifts[best_i] as f64;
    if best_i > 0 && best_i + 1 < scores.len() {
        if let (Some(l), Some(r)) = (scores[best_i - 1], scores[best_i + 1]) {
            let denom = l as f64 - 2.0 * best as f64 + r as f64;
            if denom.abs() > 1e-9 {
                let delta = 0.5 * (l as f64 - r as f64) / denom;
                if delta.abs() <= 1.0 {
                    refined += delta;
                }
            }
        }
    }
    let mut offset_ms = (refined * FRAME_MS as f64).round() as i64;
    if offset_ms.abs() < options.dead_zone_ms {
        offset_ms = 0;
    }
    let accepted = best >= options.min_score && prominence >= options.min_prominence;
    Some(SyncEstimate { offset_ms, score: best, prominence, accepted })
}

/// Convenience: audio straight to an estimate.
pub fn estimate_offset_from_audio(
    mono: &[f32],
    sample_rate: u32,
    lines: &[LineSpan],
    options: SyncOptions,
) -> Option<SyncEstimate> {
    estimate_offset(&vocal_envelope(mono, sample_rate), lines, options)
}

#[cfg(test)]
mod tests;
