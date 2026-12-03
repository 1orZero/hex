//! The service's saved settings: `fork/dashscope-qwen3.json` in the data
//! folder's owner-only `fork` folder. The API key is in the Keychain, never
//! here.

use std::path::PathBuf;

use serde::{Deserialize, Serialize};

use super::Provider;

#[derive(Deserialize, Serialize)]
struct Saved {
    host: String,
    selected: bool,
}

fn path() -> Option<PathBuf> {
    crate::app_paths::support_dir()
        .ok()
        .map(|support| support.join("fork").join("dashscope-qwen3.json"))
}

pub(super) fn load() -> Option<Provider> {
    let bytes = std::fs::read(path()?).ok()?;
    match serde_json::from_slice::<Saved>(&bytes) {
        Ok(saved) if super::request::is_beijing(&saved.host) => Some(Provider {
            host: saved.host,
            selected: saved.selected,
        }),
        Ok(_) => {
            tracing::warn!("ignoring Qwen3-ASR-Flash settings with an unsupported host");
            None
        }
        Err(error) => {
            tracing::warn!(%error, "ignoring an unreadable Qwen3-ASR-Flash settings file");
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
