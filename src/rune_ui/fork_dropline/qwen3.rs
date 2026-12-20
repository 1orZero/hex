//! Qwen (阿里雲百煉) in the picker's custom services section (`crate::fork::qwen3`,
//! macOS): the service row, the form that adds it, and one row for each of
//! its three models. Names and helpers shared with Dropline's row come from
//! `super::macos`.

use std::sync::Arc;

use rune::{El, TextEdit, col, edit_access, row, text};
use rune_kit::{Button, ButtonVariant, TextInput};

use super::macos::{Outcome, fallback_line, line, name};
use crate::fork::qwen3::{self as service, DEFAULT_HOST, Model, PROVIDER_NAME, Provider};
use crate::rune_ui::controls::{ButtonKind, Paint, PushSize, button, status_dot};
use crate::rune_ui::{Ui, picker};

/// The add form and the service's pending actions.
#[derive(Default)]
pub(super) struct Form {
    adding: bool,
    host: TextEdit,
    key: TextEdit,
    /// The save running off the UI thread, then its outcome.
    saving: Option<Outcome>,
    /// A select or delete that failed.
    pub(super) error: Option<String>,
    confirm_delete: bool,
    /// The finished save's failure has been shown once.
    reported: bool,
    /// The settings panel under the service's models; None while collapsed.
    pub(super) settings: Option<super::qwen3_settings::Panel>,
}

impl Form {
    fn saving(&self) -> bool {
        self.saving
            .as_ref()
            .is_some_and(|outcome| outcome.lock().unwrap_or_else(|e| e.into_inner()).is_none())
    }

    fn save_error(&self) -> Option<String> {
        let outcome = self
            .saving
            .as_ref()?
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        outcome.as_ref()?.as_ref().err().cloned()
    }

    /// Adopts a save that finished off the UI thread, and the settings panel's host
    /// check; true when either should be drawn again. A saved service ends the form and
    /// drops the typed key; a failure stays on the form, once.
    pub(super) fn finish_save(&mut self) -> bool {
        let hosted = self
            .settings
            .as_mut()
            .is_some_and(super::qwen3_settings::Panel::finish_host);
        self.finish_add() | hosted
    }

    fn finish_add(&mut self) -> bool {
        let Some(outcome) = &self.saving else {
            return false;
        };
        let finished = outcome.lock().unwrap_or_else(|e| e.into_inner()).clone();
        match finished {
            None => false,
            Some(Ok(())) => {
                *self = Self::default();
                true
            }
            Some(Err(_)) => !std::mem::replace(&mut self.reported, true),
        }
    }

    pub(super) fn clear_error(&mut self) {
        self.error = None;
    }
}

/// The service's place in the section: the saved service, its form, or the
/// row that starts the form.
pub(super) fn body(ui: &Ui, p: Paint) -> El {
    let form = &ui.picker.fork_dropline.qwen3;
    let main = match service::provider() {
        Some(provider) => provider_row(ui, p, &provider),
        None if form.adding => form_view(ui, p),
        None => add_row(p),
    };
    let mut body = col().key("fork-qwen3").child(main);
    if let Some(error) = &form.error {
        body = body.child(line(p, "error", error.clone(), p.danger()));
    }
    body
}

fn add_row(p: Paint) -> El {
    row()
        .key("fork-qwen3-add")
        .py(12.0)
        .gap(16.0)
        .center_y()
        .child(name(p, PROVIDER_NAME).grow(1.0))
        .child(button(
            p,
            "fork-qwen3-new",
            "新增…",
            ButtonKind::Secondary,
            |ui: &mut Ui, _| {
                ui.picker.fork_dropline.qwen3 = Form {
                    adding: true,
                    host: TextEdit::new(DEFAULT_HOST.to_owned()),
                    ..Form::default()
                };
            },
        ))
}

fn form_view(ui: &Ui, p: Paint) -> El {
    let form = &ui.picker.fork_dropline.qwen3;
    let saving = form.saving();
    let field = |key: &str, label: &str, input: El| {
        row()
            .key(key.to_owned())
            .gap(12.0)
            .center_y()
            .child(
                text(label.to_owned())
                    .key("label")
                    .font(p.k.ty.small)
                    .color(p.muted())
                    .w(96.0),
            )
            .child(input.grow(1.0).shrink())
    };
    let host = TextInput::new(&form.host)
        .placeholder(DEFAULT_HOST)
        .width(None)
        .on_edit(edit_access(|ui: &mut Ui| {
            &mut ui.picker.fork_dropline.qwen3.host
        }))
        .build(p.k)
        .key("fork-qwen3-host");
    let key = TextInput::new(&form.key)
        .secure()
        .placeholder("sk-…")
        .width(None)
        .on_edit(edit_access(|ui: &mut Ui| {
            &mut ui.picker.fork_dropline.qwen3.key
        }))
        .on_submit(|ui: &mut Ui, _| save(ui))
        .build(p.k)
        .key("fork-qwen3-key");
    let mut view = col()
        .key("fork-qwen3-form")
        .py(12.0)
        .gap(8.0)
        .child(name(p, PROVIDER_NAME))
        .child(field("host-row", "主機", host))
        .child(field("key-row", "API 金鑰", key));
    if let Some(error) = form.save_error() {
        view = view.child(line(p, "save-error", error, p.danger()));
    }
    let save_button = Button::new(if saving { "驗證中…" } else { "儲存" })
        .variant(ButtonVariant::Contrast)
        .disabled(saving)
        .on_press(|ui: &mut Ui| save(ui))
        .build_push(p.k)
        .key("fork-qwen3-save");
    view.child(
        row()
            .key("form-actions")
            .gap(8.0)
            .center_y()
            .child(row().grow(1.0))
            .child(
                Button::new("取消")
                    .variant(ButtonVariant::Neutral)
                    .disabled(saving)
                    .on_press(|ui: &mut Ui| ui.picker.fork_dropline.qwen3 = Form::default())
                    .build_push(p.k)
                    .key("fork-qwen3-cancel"),
            )
            .child(save_button),
    )
}

/// Checks the host and key with one read of DashScope's models list, off the
/// UI thread; the service is saved only when it works.
fn save(ui: &mut Ui) {
    if !ui.live() || ui.picker.fork_dropline.qwen3.saving() {
        return;
    }
    let host = ui.picker.fork_dropline.qwen3.host.text.clone();
    let key = ui.picker.fork_dropline.qwen3.key.text.clone();
    let outcome: Outcome = Arc::default();
    let waker = ui.modes.waker.clone();
    let result = outcome.clone();
    let started = std::thread::Builder::new()
        .name("hex-qwen3-save".into())
        .spawn(move || {
            let saved = service::save(&host, &key);
            *result.lock().unwrap_or_else(|e| e.into_inner()) = Some(saved);
            if let Some(waker) = &waker {
                waker();
            }
        });
    let form = &mut ui.picker.fork_dropline.qwen3;
    form.error = None;
    form.reported = false;
    match started {
        Ok(_) => form.saving = Some(outcome),
        Err(error) => form.error = Some(error.to_string()),
    }
}

fn provider_row(ui: &Ui, p: Paint, provider: &Provider) -> El {
    let form = &ui.picker.fork_dropline.qwen3;
    let delete = if form.confirm_delete {
        button(
            p,
            "fork-qwen3-delete",
            "確定刪除？",
            ButtonKind::Danger,
            |ui: &mut Ui, _| delete(ui),
        )
    } else {
        Button::new("刪除")
            .variant(ButtonVariant::Ghost)
            .on_press(|ui: &mut Ui| ui.picker.fork_dropline.qwen3.confirm_delete = true)
            .build_small_push(p.k)
            .key("fork-qwen3-delete")
    };
    let service = row()
        .key("fork-qwen3-provider-row")
        .py(12.0)
        .gap(16.0)
        .center_y()
        .child(
            col()
                .key("copy")
                .grow(1.0)
                .shrink()
                .gap(2.0)
                .child(name(p, PROVIDER_NAME))
                .child(line(p, "facts", provider.host.clone(), p.faint())),
        )
        .child(
            row()
                .key("actions")
                .gap(8.0)
                .center_y()
                .child(settings_button(
                    p,
                    form.settings.is_some(),
                    form.settings
                        .as_ref()
                        .is_some_and(super::qwen3_settings::Panel::checking),
                ))
                .child(delete),
        );
    let mut view = Model::ALL.into_iter().fold(
        col().key("fork-qwen3-provider").child(service),
        |view, model| view.child(model_row(ui, p, provider, model)),
    );
    if form.settings.is_some() {
        view = view.child(super::qwen3_settings::view(ui, p, provider));
    }
    view
}

fn settings_button(p: Paint, open: bool, busy: bool) -> El {
    Button::new(if open { "收起" } else { "設定" })
        .variant(ButtonVariant::Neutral)
        .disabled(busy)
        .on_press(|ui: &mut Ui| {
            let form = &mut ui.picker.fork_dropline.qwen3;
            form.confirm_delete = false;
            form.settings = match form.settings {
                Some(_) => None,
                None => service::provider()
                    .map(|provider| super::qwen3_settings::Panel::open(&provider)),
            };
        })
        .build_small_push(p.k)
        .key("fork-qwen-settings")
}

/// One of the service's models: its name, why it last failed while in use, and
/// the button that makes it the dictation's model.
fn model_row(ui: &Ui, p: Paint, provider: &Provider, model: Model) -> El {
    let key = match model {
        Model::Stream => "stream",
        Model::Batch => "batch",
        Model::Qwen3 => "qwen3",
    };
    let in_use = provider.selected && provider.model == model;
    let mut copy = col()
        .key("copy")
        .grow(1.0)
        .shrink()
        .gap(2.0)
        .child(name(p, model.title()));
    if let Some(fallback) = service::last_fallback_for(model) {
        copy = copy.child(line(
            p,
            "fallback",
            fallback_line(ui, &fallback),
            p.warning(),
        ));
    }
    let choice = if in_use {
        row()
            .key("in-use")
            .h(28.0)
            .gap(8.0)
            .center_y()
            .child(status_dot(p.accent()))
            .child(
                text("使用中")
                    .key("label")
                    .font(p.k.ty.ui_medium)
                    .color(p.text()),
            )
    } else {
        Button::new("使用")
            .variant(ButtonVariant::Neutral)
            .on_press(move |ui: &mut Ui| use_model(ui, model))
            .build_small_push(p.k)
            .key(format!("fork-qwen-use-{key}"))
    };
    row()
        .key(format!("fork-qwen-model-{key}"))
        .role("listitem")
        .label(model.title())
        .pl(16.0)
        .py(8.0)
        .gap(16.0)
        .center_y()
        .child(copy)
        .child(choice)
}

fn use_model(ui: &mut Ui, model: Model) {
    if !ui.live() {
        return;
    }
    match service::select_model(model) {
        Ok(()) => {
            ui.picker.fork_dropline.qwen3 = Form::default();
            picker::close(ui);
        }
        Err(error) => ui.picker.fork_dropline.qwen3.error = Some(error),
    }
}

fn delete(ui: &mut Ui) {
    if !ui.live() {
        return;
    }
    let deleted = service::delete();
    ui.picker.fork_dropline.qwen3 = Form::default();
    if let Err(error) = deleted {
        ui.picker.fork_dropline.qwen3.error = Some(error);
    }
}

#[cfg(test)]
mod tests {
    use std::sync::Mutex;

    use super::*;

    fn saving(result: Option<Result<(), String>>) -> Form {
        Form {
            adding: true,
            key: TextEdit::new("sk-qa-key".to_owned()),
            saving: Some(Arc::new(Mutex::new(result))),
            ..Form::default()
        }
    }

    #[test]
    fn a_saved_service_ends_the_form_and_drops_the_key() {
        let mut form = saving(Some(Ok(())));
        assert!(form.finish_save());
        assert!(!form.adding && form.saving.is_none() && form.key.text.is_empty());
        assert!(!form.finish_save());
    }

    #[test]
    fn a_failed_save_stays_on_the_form_and_redraws_once() {
        let mut form = saving(Some(Err("qa-failure".into())));
        assert!(form.finish_save());
        assert!(!form.finish_save());
        assert!(form.adding && form.key.text == "sk-qa-key");
        assert_eq!(form.save_error().as_deref(), Some("qa-failure"));
    }

    #[test]
    fn a_save_still_running_changes_nothing() {
        let mut form = saving(None);
        assert!(!form.finish_save());
        assert!(form.saving());
    }
}
