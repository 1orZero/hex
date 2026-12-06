//! What the ignored live tests read from the environment: the key, the host,
//! and the recording. Only their presence and sizes are ever printed.

use super::request::normalized_host;

/// The host and key of `DASHSCOPE_HOST` and `DASHSCOPE_API_KEY`, or None
/// (after a skip note) without a key.
pub(super) fn credentials() -> Option<(String, String)> {
    let key = std::env::var("DASHSCOPE_API_KEY").unwrap_or_default();
    if key.trim().is_empty() {
        println!("skipped: DASHSCOPE_API_KEY is not set");
        return None;
    }
    let host = std::env::var("DASHSCOPE_HOST").unwrap_or_else(|_| super::DEFAULT_HOST.into());
    Some((normalized_host(&host), key.trim().to_owned()))
}

/// The 16 kHz mono 16-bit WAV `QWEN_LIVE_WAV` names, as samples.
pub(super) fn samples() -> Vec<f32> {
    let path = std::env::var("QWEN_LIVE_WAV").expect("QWEN_LIVE_WAV names a WAV");
    let mut reader = hound::WavReader::open(path).unwrap();
    let spec = reader.spec();
    assert!(
        spec.sample_rate == 16_000
            && spec.channels == 1
            && spec.bits_per_sample == 16
            && spec.sample_format == hound::SampleFormat::Int,
        "QWEN_LIVE_WAV must be 16 kHz mono 16-bit PCM, not {spec:?}"
    );
    reader
        .samples::<i16>()
        .map(|sample| f32::from(sample.unwrap()) / 32_768.0)
        .collect()
}

/// The words the text must contain.
pub(super) fn expected() -> String {
    std::env::var("QWEN_LIVE_EXPECT").unwrap_or_else(|_| "測試".into())
}
