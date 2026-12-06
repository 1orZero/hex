//! DashScope's (阿里雲百煉) three Qwen models as one cloud dictation service
//! (macOS): they share one host and one key. The streaming model hears the
//! recording while it is made; the other two get the whole recording after
//! it ends. When the service is selected, [`crate::fork::dropline`] routes the
//! clip here (`job` and `wait`) and keeps one failure path for every cloud
//! service: the local model transcribes the clip only after DashScope fails,
//! and General shows why.

mod batch;
pub(crate) mod live;
#[cfg(test)]
mod live_env;
mod request;
mod run;
mod settings;
mod socket;
mod store;
mod stream;

use std::sync::{Mutex, MutexGuard};
use std::time::{Duration, Instant};

pub use settings::{Language, Settings, word_count};

use crate::fork::dropline::{self, Fallback, client, keychain};

/// The service's name in the picker's provider row and its form.
pub const PROVIDER_NAME: &str = "Qwen（阿里雲百煉）";
pub const DEFAULT_HOST: &str = "dashscope.aliyuncs.com";
const HOST_ERROR: &str = "這不是北京區域的 DashScope 主機";
const KEYCHAIN_SERVICE: &str = "anomaly.hex.fork.dashscope";
/// The batch models take 5 minutes of audio; a clip stops short of that at 298 s.
const MAX_KEPT_SECONDS: usize = 298;
/// The whole wait for one dictation, the one retry included.
const DICTATE_BUDGET: Duration = Duration::from_secs(25);

/// Which DashScope model transcribes a dictation, in the picker's order.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Model {
    Stream,
    Batch,
    Qwen3,
}

impl Model {
    pub const ALL: [Model; 3] = [Model::Stream, Model::Batch, Model::Qwen3];

    pub fn id(self) -> &'static str {
        match self {
            Self::Stream => "qwen-audio-3.1-asr-flash-message",
            Self::Batch => "qwen-audio-3.1-asr-flash",
            Self::Qwen3 => "qwen3-asr-flash",
        }
    }

    /// The name the picker, General, and History show.
    pub fn title(self) -> &'static str {
        match self {
            Self::Stream => "Qwen-Audio 3.1 串流",
            Self::Batch => "Qwen-Audio 3.1 非即時",
            Self::Qwen3 => "Qwen3-ASR-Flash",
        }
    }

    pub(crate) fn log_name(self) -> &'static str {
        match self {
            Self::Stream => "dashscope-stream",
            Self::Batch => "dashscope-batch",
            Self::Qwen3 => "dashscope-qwen3",
        }
    }

    fn from_id(id: &str) -> Option<Self> {
        Self::ALL.into_iter().find(|model| model.id() == id)
    }
}

/// The saved service: its host, the model dictation uses, whether it does, and the settings
/// its models share.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Provider {
    pub host: String,
    pub selected: bool,
    pub model: Model,
    pub settings: Settings,
}

struct State {
    loaded: bool,
    provider: Option<Provider>,
    key: Option<String>,
    /// Why the newest dictation fell back, and the model that failed.
    fallback: Option<(Model, Fallback)>,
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

/// `text` as a bare host, as the service saves it.
pub fn normalized_host(text: &str) -> String {
    request::normalized_host(text)
}

/// The saved settings, or the defaults without a service.
pub fn settings() -> Settings {
    state()
        .provider
        .as_ref()
        .map(|provider| provider.settings.clone())
        .unwrap_or_default()
}

/// Saves `settings` with the service.
pub fn set_settings(settings: Settings) -> Result<(), String> {
    let Some(provider) = provider() else {
        return Err("沒有設定 Qwen".into());
    };
    save_provider(Provider {
        settings,
        ..provider
    })
}

/// Moves the service to `host` once the saved key works there. Blocks on the network (it reads
/// DashScope's models list): call it off the UI thread.
pub fn update_host(host: &str) -> Result<(), String> {
    let host = request::normalized_host(host);
    if !request::is_beijing(&host) {
        return Err(HOST_ERROR.into());
    }
    let Some(provider) = provider() else {
        return Err("沒有設定 Qwen".into());
    };
    if provider.host == host {
        return Ok(());
    }
    let (_, key) = credentials().map_err(|failure| failure.to_string())?;
    request::check_key(&client::Http, &host, &key)?;
    let mut state = state();
    let Some(current) = state.provider.clone() else {
        return Err("沒有設定 Qwen".into());
    };
    let moved = Provider { host, ..current };
    store::save(&moved).map_err(|error| format!("無法儲存設定：{error}"))?;
    state.provider = Some(moved);
    state.fallback = None;
    Ok(())
}

/// Whether dictation goes to a Qwen model. Tests never read the saved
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
    static MODEL_FOR_TEST: std::cell::Cell<Model> = const { std::cell::Cell::new(Model::Qwen3) };
}

/// The model dictation uses; Qwen3-ASR-Flash while nothing is saved. Tests
/// never read the saved provider ([`use_model_for_test`]).
pub fn model() -> Model {
    #[cfg(test)]
    return MODEL_FOR_TEST.with(std::cell::Cell::get);
    #[cfg(not(test))]
    state()
        .provider
        .as_ref()
        .map_or(Model::Qwen3, |provider| provider.model)
}

/// Makes [`model`] answer `model` on this test thread.
#[cfg(test)]
pub(crate) fn use_model_for_test(model: Model) {
    MODEL_FOR_TEST.with(|cell| cell.set(model));
}

/// Makes [`selected`] answer `selected` on this test thread.
#[cfg(test)]
pub(crate) fn select_for_test(selected: bool) {
    SELECTED_FOR_TEST.with(|cell| cell.set(selected));
}

/// Why the newest dictation fell back, when the model now in use failed.
pub fn last_fallback() -> Option<Fallback> {
    last_fallback_for(model())
}

/// Why the newest dictation fell back, when `model` was the one that failed.
pub fn last_fallback_for(model: Model) -> Option<Fallback> {
    state()
        .fallback
        .clone()
        .filter(|(failed, _)| *failed == model)
        .map(|(_, fallback)| fallback)
}

pub(crate) fn set_fallback(model: Model, fallback: Option<Fallback>) {
    state().fallback = fallback.map(|fallback| (model, fallback));
}

/// Uses the saved model for dictation, or stops using Qwen. Using it stops
/// Dropline: one dictation goes to one cloud service. When Qwen cannot be
/// selected after Dropline was stopped, Dropline is selected again.
pub fn select(selected: bool) -> Result<(), String> {
    if !selected {
        return set_selected(false);
    }
    let Some(provider) = provider() else {
        return Err("沒有設定 Qwen".into());
    };
    select_model(provider.model)
}

/// Uses `model` for dictation, with the same exclusion as [`select`].
pub fn select_model(model: Model) -> Result<(), String> {
    let Some(provider) = provider() else {
        return Err("沒有設定 Qwen".into());
    };
    if provider.selected && provider.model == model {
        return Ok(());
    }
    let dropline_was_selected = dropline::selected();
    if dropline_was_selected {
        dropline::select(false)?;
    }
    let result = save_provider(Provider {
        model,
        selected: true,
        ..provider
    });
    if result.is_err()
        && dropline_was_selected
        && let Err(error) = dropline::select(true)
    {
        tracing::warn!(%error, "could not select Dropline again");
    }
    result
}

fn set_selected(selected: bool) -> Result<(), String> {
    let Some(provider) = provider() else {
        return Err("沒有設定 Qwen".into());
    };
    if provider.selected == selected {
        return Ok(());
    }
    save_provider(Provider {
        selected,
        ..provider
    })
}

fn save_provider(saved: Provider) -> Result<(), String> {
    let mut state = state();
    if state.provider.is_none() {
        return Err("沒有設定 Qwen".into());
    }
    store::save(&saved).map_err(|error| format!("無法儲存設定：{error}"))?;
    state.provider = Some(saved);
    Ok(())
}

/// Dropline or a local model was chosen: dictation stops using Qwen.
pub fn deselect() {
    if selected()
        && let Err(error) = select(false)
    {
        tracing::warn!(%error, "could not stop using Qwen");
    }
}

/// Saves the service once one read of DashScope's models list with `key`
/// works; nothing is saved otherwise. Blocks on the network: call it off the
/// UI thread.
pub fn save(host: &str, key: &str) -> Result<(), String> {
    let host = request::normalized_host(host);
    if !request::is_beijing(&host) {
        return Err(HOST_ERROR.into());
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
    let (selected, model, settings) = state()
        .provider
        .as_ref()
        .map_or((false, Model::Qwen3, Settings::default()), |p| {
            (p.selected, p.model, p.settings.clone())
        });
    let provider = Provider {
        host,
        selected,
        model,
        settings,
    };
    if let Err(error) = store::save(&provider) {
        let restored = match &previous {
            Some(previous) => keychain::write(KEYCHAIN_SERVICE, &account, previous),
            None => keychain::delete(KEYCHAIN_SERVICE, &account),
        };
        if let Err(restore) = restored {
            tracing::warn!(%restore, "could not restore the Qwen key");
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

/// The text of one dictation's clip (16 kHz mono) from DashScope's `model`.
/// `submitted` names the dictation to the streaming model's session.
pub(crate) fn transcribe(
    model: Model,
    samples: &[f32],
    vocabulary: &[String],
    submitted: Instant,
) -> Result<String, request::Failure> {
    let deadline = Instant::now() + DICTATE_BUDGET;
    match model {
        Model::Qwen3 => transcribe_qwen3(samples, vocabulary),
        Model::Batch => batch::transcribe(samples, vocabulary, deadline),
        Model::Stream => live::final_text(samples, vocabulary, submitted, deadline),
    }
}

fn transcribe_qwen3(samples: &[f32], vocabulary: &[String]) -> Result<String, request::Failure> {
    let (host, key) = credentials()?;
    let kept = dropline::audio::shorten_pauses(samples);
    if kept.len() > MAX_KEPT_SECONDS * 16_000 {
        return Err(request::Failure::TooLong);
    }
    let ogg = dropline::audio::ogg_opus(&kept).map_err(request::Failure::Encoding)?;
    let settings = settings();
    let words = settings::words(&settings, vocabulary);
    let terms = request::terms(&words);
    let body = request::body(&ogg, terms.as_deref(), settings.language.id())?;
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
pub(crate) fn credentials() -> Result<(String, String), request::Failure> {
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
    fn a_new_host_must_be_in_beijing() {
        assert_eq!(
            update_host("qa.example.com"),
            Err("這不是北京區域的 DashScope 主機".into())
        );
    }

    #[test]
    fn a_fallback_belongs_to_the_model_that_failed() {
        let fallback = Fallback {
            reason: "qa-reason".into(),
            at: std::time::SystemTime::now(),
        };
        set_fallback(Model::Batch, Some(fallback));
        assert!(last_fallback_for(Model::Batch).is_some());
        assert!(last_fallback_for(Model::Stream).is_none());
        assert!(last_fallback().is_none(), "the model in use is Qwen3 here");
        use_model_for_test(Model::Batch);
        assert!(last_fallback().is_some());
        use_model_for_test(Model::Qwen3);
        set_fallback(Model::Batch, None);
        assert!(last_fallback_for(Model::Batch).is_none());
    }

    #[test]
    fn models_round_trip_through_their_ids() {
        for model in Model::ALL {
            assert_eq!(Model::from_id(model.id()), Some(model));
        }
        assert_eq!(Model::ALL, [Model::Stream, Model::Batch, Model::Qwen3]);
        assert_eq!(
            Model::ALL.map(Model::title),
            [
                "Qwen-Audio 3.1 串流",
                "Qwen-Audio 3.1 非即時",
                "Qwen3-ASR-Flash"
            ]
        );
        assert_eq!(Model::from_id("qa-unknown"), None);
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
