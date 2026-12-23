//! The fork's cloud dictation services in the window (`crate::fork::dropline`
//! and `crate::fork::qwen3`, macOS): a section closing the speech model
//! picker that adds, uses, and deletes each service, the picker's local model
//! marked as the fallback, and General's Speech model row naming the service
//! while dictation uses it. Elsewhere, and in scenes and tests, every hook
//! leaves the window as it is.

#[cfg(target_os = "macos")]
#[path = "fork_dropline/qwen3.rs"]
mod qwen3;
#[cfg(target_os = "macos")]
#[path = "fork_dropline/qwen3_settings.rs"]
mod qwen3_settings;

#[cfg(not(target_os = "macos"))]
mod other {
    use rune::{El, Tx};

    use crate::rune_ui::Ui;
    use crate::rune_ui::controls::Paint;

    pub(in crate::rune_ui) fn section(_ui: &Ui, _p: Paint) -> Option<El> {
        None
    }

    pub(in crate::rune_ui) fn model_name<'a>(_ui: &Ui, name: &'a str) -> &'a str {
        name
    }

    pub(in crate::rune_ui) fn status(_ui: &Ui, _p: Paint) -> Option<(String, rune::Color)> {
        None
    }

    pub(in crate::rune_ui) fn model_chosen() {}

    pub(in crate::rune_ui) fn poll(_ui: &mut Ui, _tx: &mut Tx) -> bool {
        false
    }

    /// `Ui` holds the macOS form's place so its field needs no `cfg`.
    #[derive(Default)]
    pub(in crate::rune_ui) struct Form;
}

#[cfg(not(target_os = "macos"))]
pub(in crate::rune_ui) use other::{Form, model_chosen, model_name, poll, section, status};

#[cfg(target_os = "macos")]
pub(in crate::rune_ui) use macos::{
    Form, fallback_badge, general_rows, local_is_fallback, model_chosen, model_name, poll, section,
    status,
};

#[cfg(target_os = "macos")]
mod macos {
    use std::sync::{Arc, Mutex};
    use std::time::SystemTime;

    use rune::{El, TextEdit, Tx, col, edit_access, el, row, text};
    use rune_kit::{Button, ButtonVariant, TextInput};

    use crate::fork::dropline::{self, DEFAULT_ENDPOINT, NAME, Provider};
    use crate::fork::qwen3 as service;
    use crate::rune_ui::controls::{
        ButtonKind, CardRow, Paint, PushSize, button, icon_toggle_row, status_dot,
    };
    use crate::rune_ui::icons::GLOBE;
    use crate::rune_ui::lists::group_label;
    use crate::rune_ui::{Ui, picker};
    use crate::transcription::models as transcription_models;

    const TITLE: &str = "自訂辨識服務";
    /// These start the pane errors a failed General switch shows, so the
    /// next switch that works clears them and no one else's.
    const SWITCH_ERROR: &str = "無法切換 Dropline：";
    const QWEN3_SWITCH_ERROR: &str = "無法切換 Qwen：";

    pub(super) type Outcome = Arc<Mutex<Option<Result<(), String>>>>;

    /// The add form and the provider's pending actions.
    #[derive(Default)]
    pub(in crate::rune_ui) struct Form {
        adding: bool,
        endpoint: TextEdit,
        bearer: TextEdit,
        /// The save running off the UI thread, then its outcome.
        saving: Option<Outcome>,
        /// A select or delete that failed.
        error: Option<String>,
        confirm_delete: bool,
        /// The finished save's failure has been shown once.
        reported: bool,
        pub(super) qwen3: super::qwen3::Form,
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

        /// Adopts a save that finished off the UI thread; true when the
        /// form should be drawn again. A saved provider ends the form and
        /// drops the typed bearer; a failure stays on the form, once.
        fn finish_save(&mut self) -> bool {
            let Some(outcome) = &self.saving else {
                return false;
            };
            let finished = outcome.lock().unwrap_or_else(|e| e.into_inner()).clone();
            match finished {
                None => false,
                Some(Ok(())) => {
                    self.adding = false;
                    self.endpoint = TextEdit::default();
                    self.bearer = TextEdit::default();
                    self.saving = None;
                    true
                }
                Some(Err(_)) => !std::mem::replace(&mut self.reported, true),
            }
        }
    }

    /// Runs before every frame: adopts the saves that finished off the UI
    /// thread, then polls the Output pane's switches (`fork_output`). True
    /// when anything shown changed.
    pub(in crate::rune_ui) fn poll(ui: &mut Ui, tx: &mut Tx) -> bool {
        let outputs = crate::rune_ui::output::fork_output::poll(ui, tx);
        if !ui.live() {
            return outputs;
        }
        let form = &mut ui.picker.fork_dropline;
        outputs | form.finish_save() | form.qwen3.finish_save()
    }

    /// The local model dictation falls back to.
    pub(super) fn local_name(ui: &Ui) -> String {
        transcription_models::definition(ui.settings.transcription.model)
            .name
            .to_string()
    }

    fn in_use(ui: &Ui) -> bool {
        ui.live() && dropline::cloud_selected()
    }

    /// General names the cloud service as the speech model while dictation
    /// uses it.
    pub(in crate::rune_ui) fn model_name<'a>(ui: &Ui, name: &'a str) -> &'a str {
        if !ui.live() {
            return name;
        }
        match dropline::cloud() {
            Some(dropline::Cloud::Dropline) => NAME,
            Some(dropline::Cloud::Qwen(model)) => model.title(),
            None => name,
        }
    }

    /// General's line under the speech model while a cloud service is in use
    /// and nothing about the local model needs saying: the last fallback and
    /// why, else which model answers when the service fails.
    pub(in crate::rune_ui) fn status(ui: &Ui, p: Paint) -> Option<(String, rune::Color)> {
        if !ui.live() {
            return None;
        }
        let fallback = match dropline::cloud()? {
            dropline::Cloud::Dropline => dropline::last_fallback(),
            dropline::Cloud::Qwen(_) => service::last_fallback(),
        };
        Some(match fallback {
            Some(fallback) => (fallback_line(ui, &fallback), p.warning()),
            None => (format!("失敗時改用 {}", local_name(ui)), p.muted()),
        })
    }

    pub(super) fn fallback_line(ui: &Ui, fallback: &dropline::Fallback) -> String {
        let minutes = SystemTime::now()
            .duration_since(fallback.at)
            .map_or(0, |age| age.as_secs() / 60);
        let when = match minutes {
            0 => "剛才".to_owned(),
            minutes if minutes < 60 => format!("{minutes} 分鐘前"),
            minutes => format!("{} 小時前", minutes / 60),
        };
        format!("{when}改用 {}：{}", local_name(ui), fallback.reason)
    }

    /// General's switches under the speech model, one for each cloud service
    /// that is set up. A switch flips its service's selection, the same one
    /// the picker's 使用 and a local model's Use change: on, dictation goes
    /// to that service and falls back to the local model; off, the local
    /// model alone. Turning one on turns the other off.
    pub(in crate::rune_ui) fn general_rows(ui: &Ui, p: Paint) -> Vec<CardRow> {
        if !ui.live() {
            return Vec::new();
        }
        let mut rows = Vec::new();
        if dropline::provider().is_some() {
            rows.push(
                switch_row(
                    p,
                    "fork-dropline-switch",
                    "使用 Dropline 辨識",
                    dropline::selected(),
                    dropline::select,
                    SWITCH_ERROR,
                )
                .into(),
            );
        }
        if service::provider().is_some() {
            rows.push(
                switch_row(
                    p,
                    "fork-qwen3-switch",
                    "使用 Qwen 辨識",
                    service::selected(),
                    service::select,
                    QWEN3_SWITCH_ERROR,
                )
                .into(),
            );
        }
        rows
    }

    fn switch_row(
        p: Paint,
        key: &str,
        title: &str,
        on: bool,
        select: fn(bool) -> Result<(), String>,
        error_prefix: &'static str,
    ) -> El {
        icon_toggle_row(p, key, &GLOBE, title, None, on, move |ui: &mut Ui| {
            if !ui.live() {
                return;
            }
            match select(!on) {
                Ok(()) => {
                    ui.picker.fork_dropline.error = None;
                    ui.picker.fork_dropline.qwen3.clear_error();
                    if ui.error.as_deref().is_some_and(|error| {
                        error.starts_with(SWITCH_ERROR) || error.starts_with(QWEN3_SWITCH_ERROR)
                    }) {
                        ui.error = None;
                    }
                }
                Err(error) => ui.error = Some(format!("{error_prefix}{error}")),
            }
        })
    }

    /// Whether the picker's model in use only answers when Dropline fails.
    pub(in crate::rune_ui) fn local_is_fallback(ui: &Ui) -> bool {
        in_use(ui)
    }

    /// Takes the place of the local model's In use while Dropline is in use.
    pub(in crate::rune_ui) fn fallback_badge(p: Paint) -> El {
        row()
            .key("fork-dropline-fallback")
            .h(28.0)
            .gap(8.0)
            .center_y()
            .child(status_dot(p.faint()))
            .child(
                text("失敗時改用")
                    .key("label")
                    .font(p.k.ty.ui_medium)
                    .color(p.muted()),
            )
    }

    /// A local model was chosen in the picker.
    pub(in crate::rune_ui) fn model_chosen() {
        dropline::deselect();
    }

    /// The picker's last section: the provider, or adding it.
    pub(in crate::rune_ui) fn section(ui: &Ui, p: Paint) -> Option<El> {
        if !ui.live() {
            return None;
        }
        let form = &ui.picker.fork_dropline;
        let body = match dropline::provider() {
            Some(provider) => provider_row(ui, p, &provider),
            None if form.adding => form_view(ui, p),
            None => add_row(p),
        };
        let mut section = col()
            .key("fork-dropline")
            .role("group")
            .label(TITLE)
            .px(24.0)
            .pb(16.0)
            .child(group_label(p, "heading", TITLE, false).px(0.0))
            .child(body)
            .child(
                el().key("fork-providers-sep")
                    .h(p.hair)
                    .w_full()
                    .fill(p.k.c.border_weak)
                    .a11y_hidden(),
            )
            .child(super::qwen3::body(ui, p));
        if let Some(error) = &form.error {
            section = section.child(line(p, "error", error.clone(), p.danger()));
        }
        Some(section)
    }

    pub(super) fn line(p: Paint, key: &str, copy: String, color: rune::Color) -> El {
        text(copy)
            .key(key.to_owned())
            .font(p.k.ty.small)
            .color(color)
            .wrap()
    }

    pub(super) fn name(p: Paint, title: &str) -> El {
        text(title.to_owned())
            .key("name")
            .font(p.k.ty.ui_medium)
            .color(p.text())
    }

    fn add_row(p: Paint) -> El {
        row()
            .key("fork-dropline-add")
            .py(12.0)
            .gap(16.0)
            .center_y()
            .child(name(p, NAME).grow(1.0))
            .child(button(
                p,
                "fork-dropline-new",
                "新增…",
                ButtonKind::Secondary,
                |ui: &mut Ui, _| {
                    ui.picker.fork_dropline = Form {
                        adding: true,
                        endpoint: TextEdit::new(DEFAULT_ENDPOINT.to_owned()),
                        ..Form::default()
                    };
                },
            ))
    }

    fn form_view(ui: &Ui, p: Paint) -> El {
        let form = &ui.picker.fork_dropline;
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
        let endpoint = TextInput::new(&form.endpoint)
            .placeholder(DEFAULT_ENDPOINT)
            .width(None)
            .on_edit(edit_access(|ui: &mut Ui| {
                &mut ui.picker.fork_dropline.endpoint
            }))
            .build(p.k)
            .key("fork-dropline-endpoint");
        let bearer = TextInput::new(&form.bearer)
            .secure()
            .placeholder("Derek Voice 的 API token")
            .width(None)
            .on_edit(edit_access(|ui: &mut Ui| {
                &mut ui.picker.fork_dropline.bearer
            }))
            .on_submit(|ui: &mut Ui, _| save(ui))
            .build(p.k)
            .key("fork-dropline-bearer");
        let mut view = col()
            .key("fork-dropline-form")
            .py(12.0)
            .gap(8.0)
            .child(name(p, NAME))
            .child(field("endpoint-row", "Token 端點", endpoint))
            .child(field("bearer-row", "Bearer token", bearer));
        if let Some(error) = form.save_error() {
            view = view.child(line(p, "save-error", error, p.danger()));
        }
        let save_button = Button::new(if saving { "驗證中…" } else { "儲存" })
            .variant(ButtonVariant::Contrast)
            .disabled(saving)
            .on_press(|ui: &mut Ui| save(ui))
            .build_push(p.k)
            .key("fork-dropline-save");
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
                        .on_press(|ui: &mut Ui| ui.picker.fork_dropline = Form::default())
                        .build_push(p.k)
                        .key("fork-dropline-cancel"),
                )
                .child(save_button),
        )
    }

    /// Checks the endpoint and bearer with one token fetch, off the UI
    /// thread; the provider is saved only when it works.
    fn save(ui: &mut Ui) {
        if !ui.live() || ui.picker.fork_dropline.saving() {
            return;
        }
        let endpoint = ui.picker.fork_dropline.endpoint.text.clone();
        let bearer = ui.picker.fork_dropline.bearer.text.clone();
        let outcome: Outcome = Arc::default();
        let waker = ui.modes.waker.clone();
        let result = outcome.clone();
        let started = std::thread::Builder::new()
            .name("hex-dropline-save".into())
            .spawn(move || {
                let saved = dropline::save(&endpoint, &bearer);
                *result.lock().unwrap_or_else(|e| e.into_inner()) = Some(saved);
                if let Some(waker) = &waker {
                    waker();
                }
            });
        let form = &mut ui.picker.fork_dropline;
        form.error = None;
        form.reported = false;
        match started {
            Ok(_) => form.saving = Some(outcome),
            Err(error) => form.error = Some(error.to_string()),
        }
    }

    fn provider_row(ui: &Ui, p: Paint, provider: &Provider) -> El {
        let form = &ui.picker.fork_dropline;
        let mut copy = col()
            .key("copy")
            .grow(1.0)
            .shrink()
            .gap(2.0)
            .child(name(p, NAME))
            .child(line(
                p,
                "facts",
                format!(
                    "{} · 失敗時改用 {}",
                    crate::net::host(&provider.endpoint),
                    local_name(ui)
                ),
                p.faint(),
            ));
        if let Some(fallback) = dropline::last_fallback() {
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
                "fork-dropline-delete",
                "確定刪除？",
                ButtonKind::Danger,
                |ui: &mut Ui, _| delete(ui),
            )
        } else {
            Button::new("刪除")
                .variant(ButtonVariant::Ghost)
                .on_press(|ui: &mut Ui| ui.picker.fork_dropline.confirm_delete = true)
                .build_small_push(p.k)
                .key("fork-dropline-delete")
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
                .on_press(|ui: &mut Ui| use_dropline(ui))
                .build_small_push(p.k)
                .key("fork-dropline-use")
        };
        row()
            .key("fork-dropline-provider")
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

    fn use_dropline(ui: &mut Ui) {
        if !ui.live() {
            return;
        }
        match dropline::select(true) {
            Ok(()) => {
                ui.picker.fork_dropline.error = None;
                picker::close(ui);
            }
            Err(error) => ui.picker.fork_dropline.error = Some(error),
        }
    }

    fn delete(ui: &mut Ui) {
        if !ui.live() {
            return;
        }
        let deleted = dropline::delete();
        ui.picker.fork_dropline = Form::default();
        if let Err(error) = deleted {
            ui.picker.fork_dropline.error = Some(error);
        }
    }
}

#[cfg(all(test, target_os = "macos"))]
mod tests {
    /// General places rows by key prefix; an unplaced switch drops to More.
    #[test]
    fn cloud_switches_sit_in_the_transcription_group() {
        for key in ["fork-dropline-switch", "fork-qwen3-switch"] {
            assert_eq!(
                crate::rune_ui::general::search_group(key),
                crate::desktop::i18n::tr("Transcription")
            );
        }
    }
}
