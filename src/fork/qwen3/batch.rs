//! The non-realtime model (`qwen-audio-3.1-asr-flash`): one HTTPS request
//! holding the whole recording, answered with its text. The dictionary goes in
//! `parameters.vocabulary`. DashScope's own error messages are read only to
//! tell a recording that is too long and are never kept.

use std::time::Instant;

use serde_json::{Map, Value, json};

use super::request::{self, Failure};
use super::settings::{self, Settings};
use super::{MAX_KEPT_SECONDS, Model, credentials};
use crate::fork::dropline::{audio, client};

const PATH: &str = "/api/v1/services/aigc/multimodal-generation/generation";

/// The request body: the recording as a Data URI, the dictionary's words, and the settings'
/// language hint and vocabulary ID. Filler words are never filtered.
pub(super) fn body(
    ogg: &[u8],
    hotwords: Option<&Map<String, Value>>,
    settings: &Settings,
) -> Vec<u8> {
    let mut parameters = json!({
        "format": "opus",
        "sample_rate": "16000",
        "keep_dialect": true,
    });
    if let Some(hotwords) = hotwords {
        parameters["vocabulary"] = Value::Object(hotwords.clone());
    }
    if let Some(id) = settings.vocabulary_id() {
        parameters["vocabulary_id"] = json!(id);
    }
    if let Some(hint) = settings.language.stream_hint() {
        parameters["language_hints"] = json!([hint]);
    }
    json!({
        "model": Model::Batch.id(),
        "input": {"messages": [{
            "role": "user",
            "content": [{"type": "input_audio", "input_audio": {
                "data": format!("data:audio/ogg;base64,{}", request::base64(ogg)),
            }}],
        }]},
        "parameters": parameters,
    })
    .to_string()
    .into_bytes()
}

/// The text of a response; an empty text is no speech.
pub(super) fn answer(status: u16, body: &[u8]) -> Result<String, Failure> {
    let json: Option<Value> = serde_json::from_slice(body).ok();
    match status {
        200 => json
            .as_ref()
            .and_then(|json| json["output"]["text"].as_str())
            .map(|text| crate::fork::dropline::traditional(text.trim()))
            .ok_or(Failure::InvalidResponse),
        400 => {
            let json = json.unwrap_or(Value::Null);
            let message = json["message"].as_str().unwrap_or_default().to_lowercase();
            if matches!(
                json["code"].as_str(),
                Some("AUDIO_DURATION_TOO_LONG" | "InvalidFile.AudioLengthError")
            ) || message.contains("too long")
            {
                return Err(Failure::TooLong);
            }
            Err(Failure::Http(400))
        }
        401 | 403 => Err(Failure::KeyRefused(status)),
        429 => Err(Failure::RateLimited),
        status => Err(Failure::Http(status)),
    }
}

/// The text of a clip (16 kHz mono): shortened at its long pauses, sent once
/// (twice after a gateway error or a network failure with time left).
pub(super) fn transcribe(
    samples: &[f32],
    vocabulary: &[String],
    deadline: Instant,
) -> Result<String, Failure> {
    let (host, key) = credentials()?;
    let settings = super::settings();
    send_clip(
        &client::Http,
        &host,
        &key,
        samples,
        vocabulary,
        &settings,
        deadline,
    )
}

fn send_clip(
    transport: &dyn client::Transport,
    host: &str,
    key: &str,
    samples: &[f32],
    vocabulary: &[String],
    settings: &Settings,
    deadline: Instant,
) -> Result<String, Failure> {
    let kept = audio::shorten_pauses(samples);
    if kept.len() > MAX_KEPT_SECONDS * 16_000 {
        return Err(Failure::TooLong);
    }
    let ogg = audio::ogg_opus(&kept).map_err(Failure::Encoding)?;
    let words = settings::words(settings, vocabulary);
    let hotwords = request::weighted_hotwords(&words, &settings.super_words());
    let body = body(&ogg, hotwords.as_ref(), settings);
    request::send_with_retry(
        transport,
        &format!("https://{host}{PATH}"),
        key,
        body,
        ogg.len(),
        deadline,
        &answer,
    )
}

/// A live test's clip sent with its own host and key.
#[cfg(test)]
pub(super) fn send_clip_for_live_test(
    host: &str,
    key: &str,
    samples: &[f32],
) -> Result<String, Failure> {
    let deadline = Instant::now() + std::time::Duration::from_secs(25);
    send_clip(
        &client::Http,
        host,
        key,
        samples,
        &[],
        &Settings::default(),
        deadline,
    )
}

#[cfg(test)]
mod tests {
    use std::cell::RefCell;
    use std::collections::VecDeque;
    use std::time::Duration;

    use super::*;
    use crate::fork::dropline::client::{Request, Response, Transport};

    const HOST: &str = "ws-qa1.cn-beijing.maas.aliyuncs.com";

    #[test]
    fn the_body_carries_the_audio_and_the_words() {
        let ogg: Vec<u8> = (0..=255).collect();
        let words = Map::from_iter([
            ("qa-詞一".to_owned(), json!(5)),
            ("Dropline".into(), json!(5)),
        ]);
        let json: Value =
            serde_json::from_slice(&body(&ogg, Some(&words), &Settings::default())).unwrap();
        assert_eq!(json["model"], "qwen-audio-3.1-asr-flash");
        let message = &json["input"]["messages"][0];
        assert_eq!(message["role"], "user");
        let data = message["content"][0]["input_audio"]["data"]
            .as_str()
            .unwrap();
        let encoded = data.strip_prefix("data:audio/ogg;base64,").unwrap();
        assert_eq!(request::base64(&ogg), encoded);
        assert_eq!(
            json["parameters"],
            json!({
                "format": "opus",
                "sample_rate": "16000",
                "keep_dialect": true,
                "vocabulary": {"qa-詞一": 5, "Dropline": 5},
            })
        );
        let json: Value = serde_json::from_slice(&body(&ogg, None, &Settings::default())).unwrap();
        let text = json.to_string();
        for absent in [
            "vocabulary",
            "language_hints",
            "vocabulary_id",
            "disfluency_removal_enabled",
        ] {
            assert!(!text.contains(absent), "{absent}");
        }
    }

    #[test]
    fn the_batch_body_carries_the_language_and_the_vocabulary_id_but_never_filler_removal() {
        use super::super::settings::Language;
        let settings = Settings {
            language: Language::Zh,
            disfluency_removal: true,
            vocabulary_id: " vocab-qa ".into(),
            ..Settings::default()
        };
        let json: Value = serde_json::from_slice(&body(b"qa", None, &settings)).unwrap();
        let parameters = &json["parameters"];
        assert_eq!(parameters["language_hints"], json!(["zh"]));
        assert_eq!(parameters["vocabulary_id"], "vocab-qa");
        assert!(!json.to_string().contains("disfluency_removal_enabled"));
        let cantonese = Settings {
            language: Language::Yue,
            ..Settings::default()
        };
        let json: Value = serde_json::from_slice(&body(b"qa", None, &cantonese)).unwrap();
        assert!(json["parameters"].get("language_hints").is_none());
    }

    #[test]
    fn answers_are_trimmed_and_traditional() {
        let reply = |text: &str| json!({"output": {"text": text}}).to_string().into_bytes();
        assert_eq!(
            answer(200, &reply(" 软件 Dropline \n")).unwrap(),
            "軟件 Dropline"
        );
        assert_eq!(answer(200, &reply("")), Ok(String::new()));
    }

    #[test]
    fn statuses_map_to_failures() {
        for body in [
            r#"{"code":"AUDIO_DURATION_TOO_LONG"}"#,
            r#"{"code":"InvalidFile.AudioLengthError"}"#,
            r#"{"message":"The audio is too long"}"#,
        ] {
            assert_eq!(answer(400, body.as_bytes()), Err(Failure::TooLong));
        }
        for (status, failure) in [
            (400, Failure::Http(400)),
            (401, Failure::KeyRefused(401)),
            (403, Failure::KeyRefused(403)),
            (429, Failure::RateLimited),
            (500, Failure::Http(500)),
        ] {
            assert_eq!(answer(status, b"{}"), Err(failure));
        }
        for body in [
            &b"not json"[..],
            br#"{"output":{}}"#,
            br#"{"output":{"text":3}}"#,
        ] {
            assert_eq!(answer(200, body), Err(Failure::InvalidResponse));
        }
    }

    type Sent = (String, String, String, Option<String>, Duration);

    #[derive(Default)]
    struct Script {
        answers: RefCell<VecDeque<Result<Response, client::Failure>>>,
        sent: RefCell<Vec<Sent>>,
    }

    impl Script {
        fn answer(self, status: u16, body: Vec<u8>) -> Self {
            self.answers.borrow_mut().push_back(Ok(Response {
                status,
                body,
                retry_after: None,
            }));
            self
        }
    }

    impl Transport for Script {
        fn send(&self, request: Request<'_>) -> Result<Response, client::Failure> {
            self.sent.borrow_mut().push((
                request.method.to_owned(),
                request.url.to_owned(),
                request.bearer.to_owned(),
                request.content_type.map(str::to_owned),
                request.timeout,
            ));
            self.answers
                .borrow_mut()
                .pop_front()
                .expect("an unscripted request")
        }
    }

    fn ok() -> Vec<u8> {
        r#"{"output":{"text":"qa-文字"}}"#.as_bytes().to_vec()
    }

    fn clip() -> Vec<f32> {
        (0..16_000).map(|i| (i as f32 * 0.05).sin() * 0.3).collect()
    }

    fn dictate(script: &Script) -> Result<String, Failure> {
        let deadline = Instant::now() + Duration::from_secs(25);
        send_clip(
            script,
            HOST,
            "sk-qa-key",
            &clip(),
            &[],
            &Settings::default(),
            deadline,
        )
    }

    #[test]
    fn a_batch_dictation_posts_once_to_the_saved_host() {
        let script = Script::default().answer(200, ok());
        assert_eq!(dictate(&script).unwrap(), "qa-文字");
        let sent = script.sent.borrow();
        assert_eq!(sent.len(), 1);
        let (method, url, bearer, content_type, wait) = &sent[0];
        assert_eq!(method, "POST");
        assert_eq!(
            url,
            &format!("https://{HOST}/api/v1/services/aigc/multimodal-generation/generation")
        );
        assert_eq!(bearer, "sk-qa-key");
        assert_eq!(content_type.as_deref(), Some("application/json"));
        let ogg = audio::ogg_opus(&audio::shorten_pauses(&clip())).unwrap();
        assert_eq!(*wait, request::timeout(ogg.len()));
    }

    #[test]
    fn a_gateway_error_is_sent_once_more() {
        let script = Script::default()
            .answer(502, b"{}".to_vec())
            .answer(200, ok());
        assert_eq!(dictate(&script).unwrap(), "qa-文字");
        assert_eq!(script.sent.borrow().len(), 2);
    }

    #[test]
    fn a_rate_limit_is_not_resent() {
        let script = Script::default().answer(429, b"{}".to_vec());
        assert_eq!(dictate(&script), Err(Failure::RateLimited));
        assert_eq!(script.sent.borrow().len(), 1);
    }

    #[test]
    #[ignore = "needs DASHSCOPE_API_KEY and QWEN_LIVE_WAV"]
    fn live_qwen_audio_batch_transcribes_a_recording() {
        let Some((host, key)) = super::super::live_env::credentials() else {
            return;
        };
        let samples = super::super::live_env::samples();
        let started = Instant::now();
        let text = send_clip(
            &client::Http,
            &host,
            &key,
            &samples,
            &[],
            &Settings::default(),
            Instant::now() + Duration::from_secs(25),
        );
        println!(
            "{} ms; text length: {}",
            started.elapsed().as_millis(),
            text.as_ref().map_or(0, |text| text.chars().count())
        );
        let text = text.unwrap();
        assert!(!text.is_empty());
        assert!(
            text.contains(&super::super::live_env::expected()),
            "the text lacks the expected words"
        );
    }

    #[test]
    #[ignore = "needs DASHSCOPE_API_KEY and QWEN_LIVE_WAV"]
    fn live_batch_accepts_the_language_hint() {
        let Some((host, key)) = super::super::live_env::credentials() else {
            return;
        };
        let samples = super::super::live_env::samples();
        let settings = Settings {
            language: super::super::settings::Language::Zh,
            ..Settings::default()
        };
        let text = send_clip(
            &client::Http,
            &host,
            &key,
            &samples,
            &[],
            &settings,
            Instant::now() + Duration::from_secs(25),
        );
        println!(
            "text length: {}",
            text.as_ref().map_or(0, |t| t.chars().count())
        );
        assert!(text.is_ok(), "the server refused language_hints: {text:?}");
    }
}
