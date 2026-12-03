//! Qwen3-ASR-Flash in the picker's custom services section (`crate::fork::qwen3`,
//! macOS): its row, the form that adds it, and the actions on a saved one.
//! Names and helpers shared with Dropline's row come from `super::macos`.

use std::sync::Arc;

use rune::{El, TextEdit, col, edit_access, row, text};
use rune_kit::{Button, ButtonVariant, TextInput};

use super::super::controls::{ButtonKind, Paint, PushSize, button, status_dot};
use super::super::{Ui, picker};
use super::macos::{Outcome, fallback_line, line, local_name, name};
use crate::fork::qwen3::{self as service, DEFAULT_HOST, NAME, Provider};

/// The add form and the service's pending actions.
#[derive(Default)]
pub(super) struct Form {
    adding: bool,
    host: TextEdit,
    key: TextEdit,
    /// The save running off the UI thread, then its outcome.
    saving: Option<Outcome>,
    /// A select or delete that failed.
    error: Option<String>,
    confirm_delete: bool,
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

    pub(super) fn clear_error(&mut self) {
        self.error = None;
    }
}

/// The service's place in the section: the saved service, its form, or the
/// row that starts the form.
pub(super) fn body(ui: &Ui, p: Paint) -> El {
    let form = &ui.fork_dropline.qwen3;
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
        .child(name(p, NAME).grow(1.0))
        .child(button(
            p,
            "fork-qwen3-new",
            "新增…",
            ButtonKind::Secondary,
            |ui: &mut Ui, _| {
                ui.fork_dropline.qwen3 = Form {
                    adding: true,
                    host: TextEdit::new(DEFAULT_HOST.to_owned()),
                    ..Form::default()
                };
            },
        ))
}

fn form_view(ui: &Ui, p: Paint) -> El {
    let form = &ui.fork_dropline.qwen3;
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
        .on_edit(edit_access(|ui: &mut Ui| &mut ui.fork_dropline.qwen3.host))
        .build(p.k)
        .key("fork-qwen3-host");
    let key = TextInput::new(&form.key)
        .secure()
        .placeholder("sk-…")
        .width(None)
        .on_edit(edit_access(|ui: &mut Ui| &mut ui.fork_dropline.qwen3.key))
        .on_submit(|ui: &mut Ui, _| save(ui))
        .build(p.k)
        .key("fork-qwen3-key");
    let mut view = col()
        .key("fork-qwen3-form")
        .py(12.0)
        .gap(8.0)
        .child(name(p, NAME))
        .child(field("host-row", "主機", host))
        .child(field("key-row", "API 金鑰", key));
    if let Some(error) = form.save_error() {
        view = view.child(line(p, "save-error", error, p.danger()));
    }
    let save_button = Button::new(if saving { "驗證中…" } else { "儲存" })
        .variant(ButtonVariant::Contrast)
        .disabled(saving)
        .on_press_tx(|ui: &mut Ui, _| save(ui))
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
                    .on_press_tx(|ui: &mut Ui, _| ui.fork_dropline.qwen3 = Form::default())
                    .build_push(p.k)
                    .key("fork-qwen3-cancel"),
            )
            .child(save_button),
    )
}

/// Checks the host and key with one read of DashScope's models list, off the
/// UI thread; the service is saved only when it works.
fn save(ui: &mut Ui) {
    if !ui.live() || ui.fork_dropline.qwen3.saving() {
        return;
    }
    let host = ui.fork_dropline.qwen3.host.text.clone();
    let key = ui.fork_dropline.qwen3.key.text.clone();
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
    let form = &mut ui.fork_dropline.qwen3;
    form.error = None;
    match started {
        Ok(_) => form.saving = Some(outcome),
        Err(error) => form.error = Some(error.to_string()),
    }
}

fn provider_row(ui: &Ui, p: Paint, provider: &Provider) -> El {
    let form = &ui.fork_dropline.qwen3;
    let mut copy = col()
        .key("copy")
        .grow(1.0)
        .shrink()
        .gap(2.0)
        .child(name(p, NAME))
        .child(line(
            p,
            "facts",
            format!("{} · 失敗時改用 {}", provider.host, local_name(ui)),
            p.faint(),
        ));
    if let Some(fallback) = service::last_fallback() {
        copy = copy.child(line(
            p,
            "fallback",
            fallback_line(ui, &fallback),
            p.warning(),
        ));
    }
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
            .on_press_tx(|ui: &mut Ui, _| ui.fork_dropline.qwen3.confirm_delete = true)
            .build_small_push(p.k)
            .key("fork-qwen3-delete")
    };
    let choice = if provider.selected {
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
            .on_press_tx(|ui: &mut Ui, _| use_service(ui))
            .build_small_push(p.k)
            .key("fork-qwen3-use")
    };
    row()
        .key("fork-qwen3-provider")
        .role("listitem")
        .label(NAME)
        .py(12.0)
        .gap(16.0)
        .center_y()
        .child(copy)
        .child(
            row()
                .key("actions")
                .gap(8.0)
                .center_y()
                .child(delete)
                .child(choice),
        )
}

fn use_service(ui: &mut Ui) {
    if !ui.live() {
        return;
    }
    match service::select(true) {
        Ok(()) => {
            ui.fork_dropline.qwen3 = Form::default();
            picker::close(ui);
        }
        Err(error) => ui.fork_dropline.qwen3.error = Some(error),
    }
}

fn delete(ui: &mut Ui) {
    if !ui.live() {
        return;
    }
    let deleted = service::delete();
    ui.fork_dropline.qwen3 = Form::default();
    if let Err(error) = deleted {
        ui.fork_dropline.qwen3.error = Some(error);
    }
}
