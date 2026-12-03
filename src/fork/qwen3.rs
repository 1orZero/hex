//! Qwen3-ASR-Flash (DashScope) as a cloud dictation service (macOS).
//!
//! When the service is selected, a finished dictation's clip is shortened at
//! its long pauses, encoded as Ogg Opus, and sent once to DashScope's
//! OpenAI-compatible endpoint; the text it returns replaces the local
//! model's. [`crate::fork::dropline`] routes the clip here (`job` and `wait`)
//! and keeps one failure path for both services: the local model transcribes
//! the clip only after DashScope fails, and General shows why.

mod request;
mod store;

use std::sync::{Mutex, MutexGuard};
use std::time::{Duration, Instant};

use crate::fork::dropline::{self, Fallback, client, keychain};

/// The service's name, as the picker, General, and History show it.
pub const NAME: &str = "Qwen3-ASR-Flash";
pub const DEFAULT_HOST: &str = "dashscope.aliyuncs.com";
const KEYCHAIN_SERVICE: &str = "anomaly.hex.fork.dashscope";
/// The model takes 5 minutes of audio; a clip stops short of that at 298 s.
const MAX_KEPT_SECONDS: usize = 298;
/// The whole wait for one dictation, the one retry included.
const DICTATE_BUDGET: Duration = Duration::from_secs(25);

/// The saved service: its host and whether dictation uses it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Provider {
    pub host: String,
    pub selected: bool,
}

struct State {
    loaded: bool,
    provider: Option<Provider>,
    key: Option<String>,
    fallback: Option<Fallback>,
}

static STATE: Mutex<State> = Mutex::new(State {
    loaded: false,
    provider: None,
    key: None,
    fallback: None,
});

fn state() -> MutexGuard<'static, State> {
    let mut state = STATE.lock().unwrap_or_else(|error| error.into_inner());
    if !state.loaded {
        state.loaded = true;
        state.provider = store::load();
    }
    state
}

pub fn provider() -> Option<Provider> {
    state().provider.clone()
}

/// Whether dictation goes to Qwen3-ASR-Flash. Tests never read the saved
/// provider: each test thread starts unselected ([`select_for_test`]).
pub fn selected() -> bool {
    #[cfg(test)]
    return SELECTED_FOR_TEST.with(std::cell::Cell::get);
    #[cfg(not(test))]
    state()
        .provider
        .as_ref()
        .is_some_and(|provider| provider.selected)
}

#[cfg(test)]
thread_local! {
    static SELECTED_FOR_TEST: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
}

/// Makes [`selected`] answer `selected` on this test thread.
#[cfg(test)]
pub(crate) fn select_for_test(selected: bool) {
    SELECTED_FOR_TEST.with(|cell| cell.set(selected));
}

pub fn last_fallback() -> Option<Fallback> {
    state().fallback.clone()
}

pub(crate) fn set_fallback(fallback: Option<Fallback>) {
    state().fallback = fallback;
}

/// Uses Qwen3-ASR-Flash for dictation, or stops using it. Using it stops
/// Dropline: one dictation goes to one cloud service. When Qwen3-ASR-Flash
/// cannot be selected after Dropline was stopped, Dropline is selected again.
pub fn select(selected: bool) -> Result<(), String> {
    if !selected {
        return set_selected(false);
    }
    if provider().is_none() {
        return Err("沒有設定 Qwen3-ASR-Flash".into());
    }
    let dropline_was_selected = dropline::selected();
    if dropline_was_selected {
        dropline::select(false)?;
    }
    let result = set_selected(true);
    if result.is_err()
        && dropline_was_selected
        && let Err(error) = dropline::select(true)
    {
        tracing::warn!(%error, "could not select Dropline again");
    }
    result
}

fn set_selected(selected: bool) -> Result<(), String> {
    let mut state = state();
    let Some(provider) = state.provider.as_mut() else {
        return Err("沒有設定 Qwen3-ASR-Flash".into());
    };
    if provider.selected == selected {
        return Ok(());
    }
    let saved = Provider {
        selected,
        ..provider.clone()
    };
    store::save(&saved).map_err(|error| format!("無法儲存設定：{error}"))?;
    provider.selected = selected;
    Ok(())
}

/// Dropline or a local model was chosen: dictation stops using Qwen3-ASR-Flash.
pub fn deselect() {
    if selected()
        && let Err(error) = select(false)
    {
        tracing::warn!(%error, "could not stop using Qwen3-ASR-Flash");
    }
}

/// Saves the service once one read of DashScope's models list with `key`
/// works; nothing is saved otherwise. Blocks on the network: call it off the
/// UI thread.
pub fn save(host: &str, key: &str) -> Result<(), String> {
    let host = request::normalized_host(host);
    if !request::is_beijing(&host) {
        return Err("這不是北京區域的 DashScope 主機".into());
    }
    let key = key.trim();
    if key.is_empty() || key.chars().any(char::is_whitespace) {
        return Err("API 金鑰不能是空的或含空白".into());
    }
    request::check_key(&client::Http, &host, key)?;
    let account = dropline::keychain_account();
    let previous = keychain::read(KEYCHAIN_SERVICE, &account)
        .map_err(|error| format!("讀不到鑰匙圈的金鑰：{error}"))?;
    keychain::write(KEYCHAIN_SERVICE, &account, key)?;
    let provider = Provider {
        host,
        selected: state().provider.as_ref().is_some_and(|p| p.selected),
    };
    if let Err(error) = store::save(&provider) {
        let restored = match &previous {
            Some(previous) => keychain::write(KEYCHAIN_SERVICE, &account, previous),
            None => keychain::delete(KEYCHAIN_SERVICE, &account),
        };
        if let Err(restore) = restored {
            tracing::warn!(%restore, "could not restore the Qwen3-ASR-Flash key");
        }
        return Err(format!("無法儲存設定：{error}"));
    }
    let mut state = state();
    state.provider = Some(provider);
    state.key = Some(key.to_owned());
    state.fallback = None;
    Ok(())
}

/// Removes the service and its key. The key goes first, so a failure leaves
/// the service listed and the deletion can be tried again.
pub fn delete() -> Result<(), String> {
    keychain::delete(KEYCHAIN_SERVICE, &dropline::keychain_account())?;
    store::remove().map_err(|error| format!("無法刪除設定：{error}"))?;
    let mut state = state();
    state.provider = None;
    state.key = None;
    state.fallback = None;
    Ok(())
}

/// The text of one dictation's clip (16 kHz mono) from DashScope.
pub(crate) fn transcribe(
    samples: &[f32],
    vocabulary: &[String],
) -> Result<String, request::Failure> {
    let (host, key) = credentials()?;
    let kept = dropline::audio::shorten_pauses(samples);
    if kept.len() > MAX_KEPT_SECONDS * 16_000 {
        return Err(request::Failure::TooLong);
    }
    let ogg = dropline::audio::ogg_opus(&kept).map_err(request::Failure::Encoding)?;
    let terms = request::terms(vocabulary);
    let body = request::body(&ogg, terms.as_deref())?;
    request::recognize(
        &client::Http,
        &host,
        &key,
        body,
        ogg.len(),
        terms.as_deref(),
        Instant::now() + DICTATE_BUDGET,
    )
}

/// The saved host and key. The Keychain is read without holding the state,
/// which the audio loop reads on every chunk through [`selected`].
fn credentials() -> Result<(String, String), request::Failure> {
    let (host, key) = {
        let state = state();
        let host = state
            .provider
            .as_ref()
            .map(|provider| provider.host.clone())
            .ok_or(request::Failure::NotConfigured)?;
        (host, state.key.clone())
    };
    if let Some(key) = key {
        return Ok((host, key));
    }
    let key = keychain::read(KEYCHAIN_SERVICE, &dropline::keychain_account())
        .map_err(request::Failure::Keychain)?
        .ok_or(request::Failure::NotConfigured)?;
    let mut state = state();
    if state.provider.is_some() {
        state.key.get_or_insert_with(|| key.clone());
    }
    Ok((host, key))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn saving_checks_the_host_and_the_key_before_the_network() {
        assert_eq!(
            save("dashscope-intl.aliyuncs.com", "sk-qa-key"),
            Err("這不是北京區域的 DashScope 主機".into())
        );
        for key in ["", "  ", "sk-qa key"] {
            assert_eq!(
                save("dashscope.aliyuncs.com", key),
                Err("API 金鑰不能是空的或含空白".into())
            );
        }
    }

    #[test]
    fn tests_never_read_the_saved_selection() {
        assert!(!selected());
        select_for_test(true);
        assert!(selected());
        select_for_test(false);
        assert!(!selected());
    }
}
