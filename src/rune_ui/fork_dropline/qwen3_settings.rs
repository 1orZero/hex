//! Qwen's settings panel in the picker (macOS): the language, filler
//! removal for the streaming model, the super words, a precompiled
//! vocabulary ID, and the host, as on the iPhone.

use std::sync::Arc;

use rune::{El, TextEdit, col, edit_access, row, text};
use rune_kit::{Button, ButtonVariant, TextInput};

use super::macos::{Outcome, line};
use crate::fork::qwen3::{self as service, DEFAULT_HOST, Language, Model, Provider, Settings};
use crate::rune_ui::Ui;
use crate::rune_ui::controls::{Paint, PushSize, pressable_row, row_switch, segmented};

/// The panel's text fields and the host check it runs.
#[derive(Default)]
pub(super) struct Panel {
    super_words: TextEdit,
    vocabulary_id: TextEdit,
    host: TextEdit,
    /// The host check running off the UI thread, then its outcome.
    checking: Option<Outcome>,
    host_error: Option<String>,
    word_count: usize,
}

impl Panel {
    pub(super) fn open(provider: &Provider) -> Self {
        Self {
            super_words: TextEdit::new(provider.settings.super_words.clone()),
            vocabulary_id: TextEdit::new(provider.settings.vocabulary_id.clone()),
            host: TextEdit::new(provider.host.clone()),
            checking: None,
            host_error: None,
            word_count: count(&provider.settings),
        }
    }

    pub(super) fn checking(&self) -> bool {
        self.checking
            .as_ref()
            .is_some_and(|outcome| outcome.lock().unwrap_or_else(|e| e.into_inner()).is_none())
    }

    /// Adopts a host check that finished off the UI thread; true when the
    /// panel should be drawn again. A moved service shows the saved host; a
    /// failure shows its reason under the panel. Either is reported once.
    pub(super) fn finish_host(&mut self) -> bool {
        let Some(outcome) = &self.checking else {
            return false;
        };
        let finished = outcome.lock().unwrap_or_else(|e| e.into_inner()).clone();
        match finished {
            None => false,
            Some(Ok(())) => {
                self.checking = None;
                self.host_error = None;
                if let Some(provider) = service::provider() {
                    self.host = TextEdit::new(provider.host);
                }
                true
            }
            Some(Err(error)) => {
                self.checking = None;
                self.host_error = Some(error);
                true
            }
        }
    }
}

pub(super) fn view(ui: &Ui, p: Paint, provider: &Provider) -> El {
    let Some(panel) = &ui.picker.fork_dropline.qwen3.settings else {
        return col().key("fork-qwen-settings-panel");
    };
    let settings = &provider.settings;
    let mut rows = vec![language_row(p, settings.language)];
    if provider.model == Model::Stream {
        rows.push(filler_row(p, settings.disfluency_removal));
    }
    rows.push(
        labeled(p, "fork-qwen-word-count", "字典").child(
            text(format!("{} 個詞", panel.word_count))
                .key("count")
                .font(p.k.ty.ui)
                .color(p.muted()),
        ),
    );
    rows.push(
        labeled(p, "fork-qwen-super-words-row", "超級熱詞").child(
            TextInput::new(&panel.super_words)
                .label("超級熱詞")
                .placeholder("逗號分隔，最多 50 個")
                .width(None)
                .on_edit(edit_access(|ui: &mut Ui| &mut panel_mut(ui).super_words))
                .on_change(|ui: &mut Ui, _| super_words_changed(ui))
                .build(p.k)
                .key("fork-qwen-super-words")
                .grow(1.0)
                .shrink(),
        ),
    );
    rows.push(
        labeled(p, "fork-qwen-vocabulary-id-row", "預編譯熱詞 ID").child(
            TextInput::new(&panel.vocabulary_id)
                .label("預編譯熱詞 ID")
                .placeholder("vocab-…")
                .width(None)
                .on_edit(edit_access(|ui: &mut Ui| &mut panel_mut(ui).vocabulary_id))
                .on_change(|ui: &mut Ui, _| vocabulary_id_changed(ui))
                .build(p.k)
                .key("fork-qwen-vocabulary-id")
                .grow(1.0)
                .shrink(),
        ),
    );
    rows.push(host_row(p, provider, panel));
    let last = rows.len() - 1;
    let rows = rows.into_iter().enumerate().fold(
        col()
            .key("rows")
            .radius(8.0)
            .border(p.hair, p.k.c.border_weak),
        |list, (index, item)| {
            list.child(if index == last {
                item
            } else {
                item.border_sides([0.0, 0.0, p.hair, 0.0], p.k.c.border_weak)
            })
        },
    );
    let mut view = col()
        .key("fork-qwen-settings-panel")
        .pl(16.0)
        .pt(8.0)
        .pb(4.0)
        .gap(6.0)
        .child(rows);
    if let Some(error) = &panel.host_error {
        view = view.child(line(p, "fork-qwen-host-error", error.clone(), p.danger()));
    }
    view
}

fn labeled(p: Paint, key: &str, label: &str) -> El {
    row()
        .key(key.to_owned())
        .px(12.0)
        .py(8.0)
        .gap(12.0)
        .center_y()
        .child(
            text(label.to_owned())
                .key("label")
                .font(p.k.ty.ui)
                .color(p.muted())
                .w(120.0),
        )
}

fn language_row(p: Paint, language: Language) -> El {
    let titles = Language::ALL.map(Language::title);
    let index = Language::ALL
        .iter()
        .position(|candidate| *candidate == language)
        .unwrap_or_default();
    labeled(p, "fork-qwen-language-row", "語言").child(
        segmented(
            p,
            "fork-qwen-language",
            &titles,
            index,
            |ui: &mut Ui, index| {
                let language = Language::ALL[index];
                apply(ui, |settings| settings.language = language);
            },
        )
        .label("語言"),
    )
}

fn filler_row(p: Paint, on: bool) -> El {
    pressable_row(
        labeled(p, "fork-qwen-filler", "過濾語氣詞並潤色")
            .label("過濾語氣詞並潤色")
            .child(row().grow(1.0))
            .child(row_switch(p, on)),
        on,
    )
    .on_press(|ui: &mut Ui| apply(ui, |settings| settings.disfluency_removal ^= true))
}

fn host_row(p: Paint, provider: &Provider, panel: &Panel) -> El {
    let checking = panel.checking();
    let changed = service::normalized_host(&panel.host.text) != provider.host;
    let mut field = row()
        .key("field")
        .gap(8.0)
        .center_y()
        .grow(1.0)
        .shrink()
        .child(
            TextInput::new(&panel.host)
                .label("主機")
                .placeholder(DEFAULT_HOST)
                .width(None)
                .invalid(panel.host_error.is_some())
                .disabled(checking)
                .on_edit(edit_access(|ui: &mut Ui| &mut panel_mut(ui).host))
                .on_change(|ui: &mut Ui, _| panel_mut(ui).host_error = None)
                .on_submit(|ui: &mut Ui, _| save_host(ui))
                .build(p.k)
                .key("fork-qwen-host")
                .grow(1.0)
                .shrink(),
        );
    if changed || checking {
        field = field.child(
            Button::new(if checking { "驗證中…" } else { "儲存" })
                .variant(ButtonVariant::Neutral)
                .disabled(checking)
                .on_press(|ui: &mut Ui| save_host(ui))
                .build_small_push(p.k)
                .key("fork-qwen-host-save"),
        );
    }
    labeled(p, "fork-qwen-host-row", "主機").child(field)
}

fn count(settings: &Settings) -> usize {
    service::word_count(settings, &crate::dictation::vocabulary::terms())
}

fn panel_mut(ui: &mut Ui) -> &mut Panel {
    ui.picker
        .fork_dropline
        .qwen3
        .settings
        .get_or_insert_with(Panel::default)
}

/// Saves the saved settings changed by `change`; a failure shows under the service.
fn apply(ui: &mut Ui, change: impl FnOnce(&mut Settings)) {
    if !ui.live() {
        return;
    }
    let mut settings = service::settings();
    change(&mut settings);
    let saved = service::set_settings(settings);
    ui.picker.fork_dropline.qwen3.error = saved.err();
}

fn super_words_changed(ui: &mut Ui) {
    let words = panel_mut(ui).super_words.text.clone();
    apply(ui, |settings| settings.super_words = words);
    if ui.live() {
        panel_mut(ui).word_count = count(&service::settings());
    }
}

fn vocabulary_id_changed(ui: &mut Ui) {
    let id = panel_mut(ui).vocabulary_id.text.clone();
    apply(ui, |settings| settings.vocabulary_id = id);
}

/// Moves the service to the typed host once the saved key works there, off
/// the UI thread.
fn save_host(ui: &mut Ui) {
    if !ui.live() || panel_mut(ui).checking() {
        return;
    }
    let host = panel_mut(ui).host.text.clone();
    let outcome: Outcome = Arc::default();
    let waker = ui.modes.waker.clone();
    let result = outcome.clone();
    let started = std::thread::Builder::new()
        .name("hex-qwen-host".into())
        .spawn(move || {
            let moved = service::update_host(&host);
            *result.lock().unwrap_or_else(|e| e.into_inner()) = Some(moved);
            if let Some(waker) = &waker {
                waker();
            }
        });
    let panel = panel_mut(ui);
    panel.host_error = None;
    match started {
        Ok(_) => panel.checking = Some(outcome),
        Err(error) => panel.host_error = Some(error.to_string()),
    }
}

#[cfg(test)]
mod tests {
    use std::sync::Mutex;

    use super::*;

    fn checking(result: Option<Result<(), String>>) -> Panel {
        Panel {
            host: TextEdit::new("qa.example.com".to_owned()),
            checking: Some(Arc::new(Mutex::new(result))),
            ..Panel::default()
        }
    }

    #[test]
    fn the_host_check_redraws_once_with_its_outcome() {
        let mut failed = checking(Some(Err("qa-failure".into())));
        assert!(failed.finish_host());
        assert_eq!(failed.host_error.as_deref(), Some("qa-failure"));
        assert_eq!(failed.host.text, "qa.example.com");
        assert!(!failed.checking() && !failed.finish_host());

        let mut running = checking(None);
        assert!(!running.finish_host());
        assert!(running.checking());

        let mut moved = checking(Some(Ok(())));
        moved.host_error = Some("qa-old".into());
        assert!(moved.finish_host());
        assert!(moved.host_error.is_none() && !moved.checking());
        assert!(!moved.finish_host());
    }
}
