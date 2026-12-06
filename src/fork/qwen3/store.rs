//! The service's saved settings: `fork/dashscope-qwen3.json` in the data
//! folder's owner-only `fork` folder. The API key is in the Keychain, never
//! here. The file keeps the name Qwen3-ASR-Flash's first version gave it; a
//! file without a `model` reads as that model.

use std::path::PathBuf;

use serde::{Deserialize, Serialize};

use super::{Model, Provider};

#[derive(Deserialize, Serialize)]
struct Saved {
    host: String,
    selected: bool,
    #[serde(default)]
    model: Option<String>,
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
}
