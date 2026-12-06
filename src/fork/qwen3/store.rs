//! The service's saved settings: `fork/dashscope-qwen3.json` in the data
//! folder's owner-only `fork` folder. The API key is in the Keychain, never
//! here. The file keeps the name Qwen3-ASR-Flash's first version gave it; a
//! file without a `model` reads as that model.

use std::path::PathBuf;

use serde::{Deserialize, Serialize};

use super::settings::{Language, Settings};
use super::{Model, Provider};

#[derive(Deserialize, Serialize)]
struct Saved {
    host: String,
    selected: bool,
    #[serde(default)]
    model: Option<String>,
    #[serde(default)]
    language: Option<String>,
    #[serde(default)]
    disfluency_removal: bool,
    #[serde(default)]
    super_words: String,
    #[serde(default)]
    vocabulary_id: String,
}

fn path() -> Option<PathBuf> {
    crate::app_paths::support_dir()
        .ok()
        .map(|support| support.join("fork").join("dashscope-qwen3.json"))
}

pub(super) fn load() -> Option<Provider> {
    let bytes = std::fs::read(path()?).ok()?;
    parse(&bytes)
}

fn parse(bytes: &[u8]) -> Option<Provider> {
    match serde_json::from_slice::<Saved>(bytes) {
        Ok(saved) if super::request::is_beijing(&saved.host) => Some(Provider {
            model: match saved.model.as_deref() {
                None => Model::Qwen3,
                Some(id) => Model::from_id(id).unwrap_or_else(|| {
                    tracing::warn!(
                        id,
                        "unknown Qwen model in the settings file; using Qwen3-ASR-Flash"
                    );
                    Model::Qwen3
                }),
            },
            settings: Settings {
                language: match saved.language.as_deref() {
                    None => Language::Auto,
                    Some(id) => Language::from_id(id).unwrap_or_else(|| {
                        tracing::warn!(
                            id,
                            "unknown Qwen language in the settings file; using auto"
                        );
                        Language::Auto
                    }),
                },
                disfluency_removal: saved.disfluency_removal,
                super_words: saved.super_words,
                vocabulary_id: saved.vocabulary_id,
            },
            host: saved.host,
            selected: saved.selected,
        }),
        Ok(_) => {
            tracing::warn!("ignoring Qwen settings with an unsupported host");
            None
        }
        Err(error) => {
            tracing::warn!(%error, "ignoring an unreadable Qwen settings file");
            None
        }
    }
}

pub(super) fn save(provider: &Provider) -> std::io::Result<()> {
    let path = path().ok_or_else(|| std::io::Error::other("no data folder"))?;
    if let Some(folder) = path.parent() {
        crate::app_paths::create_private_dir(folder)?;
    }
    let saved = Saved {
        host: provider.host.clone(),
        selected: provider.selected,
        model: Some(provider.model.id().to_owned()),
        language: provider.settings.language.id().map(str::to_owned),
        disfluency_removal: provider.settings.disfluency_removal,
        super_words: provider.settings.super_words.clone(),
        vocabulary_id: provider.settings.vocabulary_id.clone(),
    };
    let bytes = serde_json::to_vec(&saved).map_err(std::io::Error::other)?;
    crate::durable::write(&path, &bytes)
}

pub(super) fn remove() -> std::io::Result<()> {
    let Some(path) = path() else {
        return Ok(());
    };
    match std::fs::remove_file(path) {
        Err(error) if error.kind() != std::io::ErrorKind::NotFound => Err(error),
        _ => Ok(()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_saved_file_without_a_model_reads_as_qwen3() {
        let read = |text: &str| parse(text.as_bytes()).unwrap().model;
        let host = r#""host":"dashscope.aliyuncs.com","selected":true"#;
        assert_eq!(read(&format!("{{{host}}}")), Model::Qwen3);
        assert_eq!(
            read(&format!(r#"{{{host},"model":"qa-unknown"}}"#)),
            Model::Qwen3
        );
        assert_eq!(
            read(&format!(
                r#"{{{host},"model":"qwen-audio-3.1-asr-flash-message"}}"#
            )),
            Model::Stream
        );
    }

    #[test]
    fn a_file_from_before_the_settings_reads_with_the_defaults() {
        let text = r#"{"host":"dashscope.aliyuncs.com","selected":true,"model":"qwen-audio-3.1-asr-flash"}"#;
        let provider = parse(text.as_bytes()).unwrap();
        assert_eq!(provider.settings, Settings::default());
        assert_eq!(provider.model, Model::Batch);
    }

    #[test]
    fn settings_round_trip_through_the_file() {
        let settings = Settings {
            language: Language::Yue,
            disfluency_removal: true,
            super_words: "qa-甲, qa-乙".into(),
            vocabulary_id: " vocab-qa ".into(),
        };
        let saved = Saved {
            host: "dashscope.aliyuncs.com".into(),
            selected: false,
            model: Some(Model::Stream.id().into()),
            language: settings.language.id().map(str::to_owned),
            disfluency_removal: settings.disfluency_removal,
            super_words: settings.super_words.clone(),
            vocabulary_id: settings.vocabulary_id.clone(),
        };
        let bytes = serde_json::to_vec(&saved).unwrap();
        assert_eq!(parse(&bytes).unwrap().settings, settings);

        let auto = serde_json::to_value(Saved {
            language: Language::Auto.id().map(str::to_owned),
            ..saved
        })
        .unwrap();
        assert!(auto["language"].is_null());
        let unknown = r#"{"host":"dashscope.aliyuncs.com","selected":true,"language":"qa-xx"}"#;
        assert_eq!(
            parse(unknown.as_bytes()).unwrap().settings.language,
            Language::Auto
        );
    }
}
