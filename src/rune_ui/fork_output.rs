//! The fork's switches in the Output pane (macOS): 讀取螢幕文字 turns
//! screen text off and on (`crate::fork::screen_text`, FORK.md "Screen
//! text"), and 使用 Jev adds or removes Derek's `jev` transformation in the
//! Global mode (FORK.md "Output switches").

use rune::{El, Tx};

use crate::fork::jev::{JEV, has_jev, with_jev, without_jev};
use crate::fork::screen_text;
use crate::rune_ui::Ui;
use crate::rune_ui::controls::{self, CardRow, Paint, setting_row, toggle_row};

#[path = "fork_output/jev_key.rs"]
mod jev_key;

pub(in crate::rune_ui) fn section(ui: &Ui, p: Paint) -> El {
    let rows: Vec<CardRow> = vec![
        screen_text_row(ui, p).into(),
        jev_row(ui, p).into(),
        jev_key::row_el(ui, p).into(),
    ];
    controls::section(p, "fork-switches", "轉換選項", rows)
}

fn screen_text_row(ui: &Ui, p: Paint) -> El {
    let on = !ui.live() || screen_text::enabled();
    toggle_row(
        p,
        "fork-screen-text",
        "讀取螢幕文字",
        None,
        on,
        move |ui: &mut Ui| {
            if !ui.live() {
                return;
            }
            if let Err(error) = screen_text::set_enabled(!on) {
                ui.error = Some(format!("無法儲存讀取螢幕文字：{error}"));
            }
        },
    )
}

fn jev_row(ui: &Ui, p: Paint) -> El {
    let on = has_jev(
        &ui.settings
            .dictation_processing
            .default_mode
            .transformations,
    );
    let registered = ui
        .modes
        .status
        .transformations
        .iter()
        .any(|transformation| transformation.id == JEV);
    if !registered {
        let switch = rune_kit::Switch::new(on)
            .disabled(true)
            .build(p.k)
            .key("switch")
            .focusable(false)
            .a11y_hidden();
        return setting_row(
            p,
            "fork-jev",
            "使用 Jev",
            Some("hex.config.ts 沒有註冊 jev"),
            switch,
        )
        .role("switch")
        .checked(on)
        .disabled(true);
    }
    toggle_row(p, "fork-jev", "使用 Jev", None, on, move |ui: &mut Ui| {
        let current = &ui
            .settings
            .dictation_processing
            .default_mode
            .transformations;
        let next = if on {
            without_jev(current)
        } else {
            with_jev(current)
        };
        ui.update(|settings| settings.dictation_processing.default_mode.transformations = next);
    })
}

/// The Jev key's recorder, on every poll.
pub(in crate::rune_ui) fn poll(ui: &mut Ui, tx: &mut Tx) -> bool {
    jev_key::poll(ui, tx)
}

#[cfg(test)]
mod tests {
    use crate::rune_ui::picker::fork_dropline::tests::{element, window};

    /// 轉換選項 follows Every dictation and lines up with it, in the default
    /// window and in Labs › New settings window.
    #[test]
    fn the_section_follows_every_dictation_in_both_windows() {
        for new_settings in [false, true] {
            let rt = window("output", new_settings);
            let every = element(&rt, "every-dictation");
            let fork = element(&rt, "fork-switches");
            let (parent, _) = every.path.rsplit_once('/').unwrap();
            let below = rt
                .elements()
                .into_iter()
                .filter(|e| e.path.rsplit_once('/').is_some_and(|(p, _)| p == parent))
                .filter(|e| e.rect[1] > every.rect[1])
                .min_by(|a, b| a.rect[1].total_cmp(&b.rect[1]))
                .unwrap();
            assert_eq!(below.path, fork.path, "new settings: {new_settings}");
            for part in ["header", "card"] {
                assert_eq!(
                    element(&rt, &format!("every-dictation/{part}")).rect[0],
                    element(&rt, &format!("fork-switches/{part}")).rect[0],
                    "{part}, new settings: {new_settings}"
                );
            }
            for key in ["fork-screen-text", "fork-jev", "fork-jev-key"] {
                assert!(element(&rt, key).path.starts_with(&fork.path), "{key}");
            }
        }
    }
}
