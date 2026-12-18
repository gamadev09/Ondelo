//! Thin Android JNI bridge for `sonora-core`.
//!
//! Uses non-GC-blocking JNI array access (`GetIntArrayElements` / `GetDoubleArrayRegion` /
//! `SetDoubleArrayRegion`) so ART garbage collection is never stalled during FFT or blur.

use std::ffi::c_void;

type JniEnv = *mut *const *const c_void;
type JObject = *mut c_void;
type JArray = *mut c_void;
type JInt = i32;
type JBoolean = u8;

const IDX_GET_ARRAY_LENGTH: usize = 171;
const IDX_GET_INT_ARRAY_ELEMENTS: usize = 187;
const IDX_RELEASE_INT_ARRAY_ELEMENTS: usize = 195;
const IDX_GET_DOUBLE_ARRAY_REGION: usize = 206;
const IDX_SET_DOUBLE_ARRAY_REGION: usize = 214;

type GetArrayLengthFn = unsafe extern "C" fn(JniEnv, JArray) -> JInt;
type GetIntArrayElementsFn = unsafe extern "C" fn(JniEnv, JArray, *mut JBoolean) -> *mut JInt;
type ReleaseIntArrayElementsFn = unsafe extern "C" fn(JniEnv, JArray, *mut JInt, JInt);
type GetDoubleArrayRegionFn = unsafe extern "C" fn(JniEnv, JArray, JInt, JInt, *mut f64);
type SetDoubleArrayRegionFn = unsafe extern "C" fn(JniEnv, JArray, JInt, JInt, *const f64);

#[no_mangle]
pub unsafe extern "C" fn Java_com_music_ondelo_ui_components_NativeBlur_boxBlur(
    env: JniEnv,
    _class: JObject,
    pixels_arr: JArray,
    width: JInt,
    height: JInt,
    radius: JInt,
    passes: JInt,
) {
    if env.is_null()
        || pixels_arr.is_null()
        || width <= 0
        || height <= 0
        || radius <= 0
        || passes <= 0
    {
        return;
    }

    let vtable = *env;
    let get_len: GetArrayLengthFn = std::mem::transmute(*vtable.add(IDX_GET_ARRAY_LENGTH));
    let get_elems: GetIntArrayElementsFn =
        std::mem::transmute(*vtable.add(IDX_GET_INT_ARRAY_ELEMENTS));
    let rel_elems: ReleaseIntArrayElementsFn =
        std::mem::transmute(*vtable.add(IDX_RELEASE_INT_ARRAY_ELEMENTS));

    let len = get_len(env, pixels_arr);
    let expected = (width as usize).saturating_mul(height as usize);
    if len <= 0 || (len as usize) < expected {
        return;
    }

    let mut is_copy: JBoolean = 0;
    let raw_ptr = get_elems(env, pixels_arr, &mut is_copy);
    if raw_ptr.is_null() {
        return;
    }

    let slice = std::slice::from_raw_parts_mut(raw_ptr as *mut u32, len as usize);
    sonora_core::dsp::box_blur_argb(
        slice,
        width as usize,
        height as usize,
        radius as usize,
        passes as usize,
    );

    rel_elems(env, pixels_arr, raw_ptr, 0);
}

#[no_mangle]
pub unsafe extern "C" fn Java_com_music_ondelo_playback_chords_NativeChordDspAndroid_computeChroma(
    env: JniEnv,
    _class: JObject,
    ring_arr: JArray,
    base: JInt,
    out_chroma_arr: JArray,
) -> JBoolean {
    if env.is_null() || ring_arr.is_null() || out_chroma_arr.is_null() {
        return 0;
    }

    let vtable = *env;
    let get_len: GetArrayLengthFn = std::mem::transmute(*vtable.add(IDX_GET_ARRAY_LENGTH));
    let get_region: GetDoubleArrayRegionFn =
        std::mem::transmute(*vtable.add(IDX_GET_DOUBLE_ARRAY_REGION));
    let set_region: SetDoubleArrayRegionFn =
        std::mem::transmute(*vtable.add(IDX_SET_DOUBLE_ARRAY_REGION));

    let ring_len = get_len(env, ring_arr);
    let out_len = get_len(env, out_chroma_arr);
    if ring_len < sonora_core::chords::FFT_SIZE as JInt || out_len < 12 {
        return 0;
    }

    // Copy ring into a local buffer so the 8192-point FFT runs completely outside any JVM GC lock.
    let mut ring_buf = [0.0f64; sonora_core::chords::FFT_SIZE];
    get_region(
        env,
        ring_arr,
        0,
        sonora_core::chords::FFT_SIZE as JInt,
        ring_buf.as_mut_ptr(),
    );

    let mut out_buf = [0.0f64; 12];
    let ok = sonora_core::chords::compute_chroma_frame(&ring_buf, base as usize, &mut out_buf);
    if !ok {
        return 0;
    }

    set_region(env, out_chroma_arr, 0, 12, out_buf.as_ptr());
    1
}

// --- Lyrics offset detection -------------------------------------------------

const IDX_GET_INT_ARRAY_REGION: usize = 203;
const IDX_GET_LONG_ARRAY_REGION: usize = 204;
const IDX_GET_FLOAT_ARRAY_REGION: usize = 205;

type GetIntArrayRegionFn = unsafe extern "C" fn(JniEnv, JArray, JInt, JInt, *mut JInt);
type GetLongArrayRegionFn = unsafe extern "C" fn(JniEnv, JArray, JInt, JInt, *mut i64);
type GetFloatArrayRegionFn = unsafe extern "C" fn(JniEnv, JArray, JInt, JInt, *mut f32);

/// `NativeLyricsSync.estimate(pcm, rate, starts, ends, words, out): Boolean`
///
/// `pcm` is mono audio at `rate`; `starts`/`ends`/`words` describe the lyric
/// lines (an end below 0 means unknown). On success writes
/// `[offsetMs, score, prominence, accepted (1/0)]` into `out` and returns true.
#[no_mangle]
pub unsafe extern "C" fn Java_com_music_ondelo_data_lyrics_NativeLyricsSync_estimate(
    env: JniEnv,
    _class: JObject,
    pcm_arr: JArray,
    rate: JInt,
    starts_arr: JArray,
    ends_arr: JArray,
    words_arr: JArray,
    out_arr: JArray,
) -> JBoolean {
    if env.is_null() || pcm_arr.is_null() || starts_arr.is_null() || ends_arr.is_null()
        || words_arr.is_null() || out_arr.is_null() || rate <= 0
    {
        return 0;
    }
    let vtable = *env;
    let get_len: GetArrayLengthFn = std::mem::transmute(*vtable.add(IDX_GET_ARRAY_LENGTH));
    let get_floats: GetFloatArrayRegionFn = std::mem::transmute(*vtable.add(IDX_GET_FLOAT_ARRAY_REGION));
    let get_longs: GetLongArrayRegionFn = std::mem::transmute(*vtable.add(IDX_GET_LONG_ARRAY_REGION));
    let get_ints: GetIntArrayRegionFn = std::mem::transmute(*vtable.add(IDX_GET_INT_ARRAY_REGION));
    let set_doubles: SetDoubleArrayRegionFn = std::mem::transmute(*vtable.add(IDX_SET_DOUBLE_ARRAY_REGION));

    let pcm_len = get_len(env, pcm_arr);
    let lines = get_len(env, starts_arr);
    if pcm_len <= 0 || lines <= 0 || get_len(env, ends_arr) != lines || get_len(env, words_arr) != lines
        || get_len(env, out_arr) < 4
    {
        return 0;
    }

    let mut pcm = vec![0.0f32; pcm_len as usize];
    get_floats(env, pcm_arr, 0, pcm_len, pcm.as_mut_ptr());
    let mut starts = vec![0i64; lines as usize];
    let mut ends = vec![0i64; lines as usize];
    let mut words = vec![0i32; lines as usize];
    get_longs(env, starts_arr, 0, lines, starts.as_mut_ptr());
    get_longs(env, ends_arr, 0, lines, ends.as_mut_ptr());
    get_ints(env, words_arr, 0, lines, words.as_mut_ptr());

    let spans: Vec<sonora_core::lyrics_sync::LineSpan> = (0..lines as usize)
        .map(|i| sonora_core::lyrics_sync::LineSpan {
            start_ms: starts[i],
            end_ms: if ends[i] >= 0 { Some(ends[i]) } else { None },
            words: words[i].max(0) as u32,
        })
        .collect();

    let estimate = sonora_core::lyrics_sync::estimate_offset_from_audio(
        &pcm,
        rate as u32,
        &spans,
        sonora_core::lyrics_sync::SyncOptions::default(),
    );
    match estimate {
        Some(e) => {
            let out = [e.offset_ms as f64, e.score as f64, e.prominence as f64, if e.accepted { 1.0 } else { 0.0 }];
            set_doubles(env, out_arr, 0, 4, out.as_ptr());
            1
        }
        None => 0,
    }
}
