//! The streaming model's wire format: the run-task and finish-task frames,
//! the events DashScope answers with, and the sentences they build. Pure
//! functions; [`super::run`] holds the socket.

use std::collections::BTreeMap;

use serde_json::{Map, Value, json};

use super::settings::Settings;

/// 100 ms of 16 kHz audio, the least a capture chunk sends.
pub(super) const CHUNK_SAMPLES: usize = 1_600;
/// The bytes of the Ogg stream one resend frame carries.
pub(super) const RESEND_BYTES: usize = 3_200;

/// The run-task frame: `format` is `pcm` while recording, `opus` for a resent
/// recording. The dictionary is optional; `settings` adds the filler removal, the language hint,
/// and the precompiled vocabulary ID.
pub(super) fn run_task(
    task_id: &str,
    format: &str,
    hotwords: Option<&Map<String, Value>>,
    settings: &Settings,
) -> String {
    let mut parameters = json!({
        "format": format,
        "sample_rate": 16_000,
        "intermediate_result_enabled": true,
        "heartbeat": true,
        "keep_dialect": true,
        "disfluency_removal_enabled": settings.disfluency_removal,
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
        "header": {"action": "run-task", "task_id": task_id, "streaming": "duplex"},
        "payload": {
            "task_group": "audio",
            "task": "asr",
            "function": "recognition",
            "model": super::Model::Stream.id(),
            "parameters": parameters,
            "input": {},
        },
    })
    .to_string()
}

pub(super) fn finish_task(task_id: &str) -> String {
    json!({
        "header": {"action": "finish-task", "task_id": task_id, "streaming": "duplex"},
        "payload": {"input": {}},
    })
    .to_string()
}

#[derive(Debug, PartialEq, Eq)]
pub(super) enum Event {
    Started,
    Sentence {
        id: u64,
        text: String,
        end: bool,
        heartbeat: bool,
    },
    Finished,
    Failed(String),
    Other,
}

/// What one frame from DashScope says. Its error messages are never read:
/// they may carry the request.
pub(super) fn event(frame: &str) -> Event {
    let Ok(json) = serde_json::from_str::<Value>(frame) else {
        return Event::Other;
    };
    match json["header"]["event"].as_str() {
        Some("task-started") => Event::Started,
        Some("task-finished") => Event::Finished,
        Some("task-failed") => Event::Failed(
            json["header"]["error_code"]
                .as_str()
                .unwrap_or("unknown")
                .to_owned(),
        ),
        Some("result-generated") => {
            let sentence = &json["payload"]["output"]["sentence"];
            match (sentence["sentence_id"].as_u64(), sentence["text"].as_str()) {
                (Some(id), Some(text)) => Event::Sentence {
                    id,
                    text: text.to_owned(),
                    end: sentence["sentence_end"].as_bool().unwrap_or(false),
                    heartbeat: sentence["heartbeat"].as_bool().unwrap_or(false),
                },
                _ => Event::Other,
            }
        }
        _ => Event::Other,
    }
}

/// The sentences heard so far: the ended ones in order, and the one still
/// being said.
#[derive(Default)]
pub(super) struct Sentences {
    ended: BTreeMap<u64, String>,
    current: Option<(u64, String)>,
}

impl Sentences {
    /// Whether the words changed; a heartbeat never changes them.
    pub(super) fn apply(&mut self, id: u64, text: &str, end: bool, heartbeat: bool) -> bool {
        if heartbeat {
            return false;
        }
        if end {
            self.ended.insert(id, text.to_owned());
            if self
                .current
                .as_ref()
                .is_some_and(|(current, _)| *current == id)
            {
                self.current = None;
            }
        } else {
            self.current = Some((id, text.to_owned()));
        }
        true
    }

    pub(super) fn settled(&self) -> String {
        crate::transcription::cjk_spacing::join_pieces(self.ended.values().map(String::as_str))
    }

    pub(super) fn tentative(&self) -> String {
        self.current
            .as_ref()
            .map(|(_, text)| text.clone())
            .unwrap_or_default()
    }
}

/// 16-bit little-endian PCM of `samples`.
pub(super) fn pcm16(samples: &[f32]) -> Vec<u8> {
    samples
        .iter()
        .flat_map(|sample| ((sample.clamp(-1.0, 1.0) * 32_767.0).round() as i16).to_le_bytes())
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn frame(event: &str, rest: Value) -> String {
        let mut value = json!({"header": {"event": event, "task_id": "qa"}});
        if let Value::Object(rest) = rest {
            for (key, entry) in rest {
                value[key] = entry;
            }
        }
        value.to_string()
    }

    fn sentence(fields: Value) -> String {
        frame(
            "result-generated",
            json!({"payload": {"output": {"sentence": fields}}}),
        )
    }

    #[test]
    fn the_run_task_carries_every_parameter() {
        let words = Map::from_iter([("qa-詞一".to_owned(), json!(5))]);
        for format in ["pcm", "opus"] {
            let json: Value = serde_json::from_str(&run_task(
                "qa-task",
                format,
                Some(&words),
                &Settings::default(),
            ))
            .unwrap();
            assert_eq!(json["header"]["action"], "run-task");
            assert_eq!(json["header"]["task_id"], "qa-task");
            assert_eq!(json["header"]["streaming"], "duplex");
            let payload = &json["payload"];
            assert_eq!(payload["task_group"], "audio");
            assert_eq!(payload["task"], "asr");
            assert_eq!(payload["function"], "recognition");
            assert_eq!(payload["model"], "qwen-audio-3.1-asr-flash-message");
            assert_eq!(payload["input"], json!({}));
            assert_eq!(
                payload["parameters"],
                json!({
                    "format": format,
                    "sample_rate": 16000,
                    "intermediate_result_enabled": true,
                    "heartbeat": true,
                    "keep_dialect": true,
                    "disfluency_removal_enabled": false,
                    "vocabulary": {"qa-詞一": 5},
                })
            );
        }
        let json: Value =
            serde_json::from_str(&run_task("qa-task", "pcm", None, &Settings::default())).unwrap();
        let parameters = json["payload"]["parameters"].as_object().unwrap();
        for absent in ["vocabulary", "language_hints", "vocabulary_id"] {
            assert!(!parameters.contains_key(absent), "{absent}");
        }
    }

    #[test]
    fn the_run_task_carries_the_settings() {
        use super::super::settings::Language;
        let mut settings = Settings {
            language: Language::Zh,
            disfluency_removal: true,
            vocabulary_id: " vocab-qa ".into(),
            ..Settings::default()
        };
        let parameters = |settings: &Settings| -> Value {
            let json: Value =
                serde_json::from_str(&run_task("qa-task", "pcm", None, settings)).unwrap();
            json["payload"]["parameters"].clone()
        };
        let carried = parameters(&settings);
        assert_eq!(carried["language_hints"], json!(["zh"]));
        assert_eq!(carried["disfluency_removal_enabled"], true);
        assert_eq!(carried["vocabulary_id"], "vocab-qa");
        settings.language = Language::Yue;
        assert!(parameters(&settings).get("language_hints").is_none());
        settings.language = Language::En;
        assert_eq!(parameters(&settings)["language_hints"], json!(["en"]));
    }

    #[test]
    fn the_finish_task_names_the_same_task() {
        let json: Value = serde_json::from_str(&finish_task("qa-task")).unwrap();
        assert_eq!(
            json,
            json!({
                "header": {"action": "finish-task", "task_id": "qa-task", "streaming": "duplex"},
                "payload": {"input": {}},
            })
        );
    }

    #[test]
    fn frames_read_as_events() {
        assert_eq!(event(&frame("task-started", json!({}))), Event::Started);
        assert_eq!(event(&frame("task-finished", json!({}))), Event::Finished);
        let failed = |header: Value| event(&json!({"header": header}).to_string());
        assert_eq!(
            failed(json!({"event": "task-failed", "error_code": "qa-code", "error_message": "qa"})),
            Event::Failed("qa-code".into())
        );
        assert_eq!(
            failed(json!({"event": "task-failed"})),
            Event::Failed("unknown".into())
        );
        assert_eq!(
            event(&sentence(
                json!({"sentence_id": 2, "text": "qa-你好", "sentence_end": true})
            )),
            Event::Sentence {
                id: 2,
                text: "qa-你好".into(),
                end: true,
                heartbeat: false,
            }
        );
        assert_eq!(
            event(&sentence(
                json!({"sentence_id": 0, "text": "", "heartbeat": true})
            )),
            Event::Sentence {
                id: 0,
                text: String::new(),
                end: false,
                heartbeat: true,
            }
        );
        for other in [
            sentence(json!({"text": "qa"})),
            sentence(json!({"sentence_id": 1})),
            frame("task-unknown", json!({})),
            "not json".to_owned(),
        ] {
            assert_eq!(event(&other), Event::Other, "{other}");
        }
    }

    #[test]
    fn sentences_settle_in_order_and_skip_heartbeats() {
        let mut sentences = Sentences::default();
        assert!(sentences.apply(1, "qa-中間", false, false));
        assert_eq!(sentences.settled(), "");
        assert_eq!(sentences.tentative(), "qa-中間");
        assert!(sentences.apply(1, "qa-一", true, false));
        assert_eq!(sentences.settled(), "qa-一");
        assert_eq!(sentences.tentative(), "");
        assert!(sentences.apply(0, "qa-零", true, false));
        assert_eq!(sentences.settled(), "qa-零 qa-一");
        assert!(!sentences.apply(2, "qa-心跳", false, true));
        assert_eq!(sentences.tentative(), "");
        assert_eq!(sentences.settled(), "qa-零 qa-一");
    }

    #[test]
    fn sentences_join_like_the_other_engines_do() {
        let settled = |parts: &[&str]| {
            let mut sentences = Sentences::default();
            for (id, part) in parts.iter().enumerate() {
                sentences.apply(id as u64, part, true, false);
            }
            sentences.settled()
        };
        assert_eq!(settled(&["Hello", "world"]), "Hello world");
        assert_eq!(settled(&["你好", "world"]), "你好 world");
        assert_eq!(settled(&["你好", "再見"]), "你好再見");
        assert_eq!(settled(&["v3.6", "1"]), "v3.6 1");
        assert_eq!(settled(&["", "qa", "", "go"]), "qa go");
    }

    #[test]
    fn pcm16_clamps_and_rounds() {
        let expected: Vec<u8> = [0_i16, 32_767, -32_767, 32_767, 16_384]
            .into_iter()
            .flat_map(i16::to_le_bytes)
            .collect();
        assert_eq!(pcm16(&[0.0, 1.0, -1.0, 2.0, 0.5]), expected);
    }
}
