//! Fork (macOS): the live text plate wraps the dictation's words onto up to
//! LINES lines instead of one, so a long dictation shows its whole latest
//! stretch. The plate starts at the HUD and grows away from it; past LINES
//! lines the oldest are cut off at the top. Failure notices stay one line.

use std::sync::atomic::{AtomicBool, Ordering};

use rune::{Anim, El, OverlayPlacement, ScreenEdge, Span, col, rich, text};

use super::{PAD, PLATE_H, Plate, Spot};
use crate::rune_ui::controls::Paint;

/// The overlay's width.
const WIDTH: f32 = 560.0;
/// One line of the UI font (`rune-theme-opencode`'s `ty.ui`).
const LINE_H: f32 = 20.0;
/// How many lines the plate grows to before the oldest are cut off.
const LINES: usize = 6;
/// The plate's room above and below its words: a single line is `PLATE_H`.
const PLATE_PY: f32 = 6.0;
/// The tallest the plate gets.
const MAX_PLATE_H: f32 = LINES as f32 * LINE_H + 2.0 * PLATE_PY;
/// The overlay's size: the tallest plate and its room around it.
const SIZE: (f32, f32) = (WIDTH, MAX_PLATE_H + 2.0 * PAD);

/// Whether the plate wraps its words in this build.
pub(super) fn enabled() -> bool {
    cfg!(target_os = "macos")
}

/// The overlay's size: tall enough for the wrapped plate when it wraps.
pub(super) fn overlay_size(upstream: (f32, f32)) -> (f32, f32) {
    if enabled() { SIZE } else { upstream }
}

/// Which way the plate grows from the HUD, as of the last placement. Both
/// the placement and the view run on the app's thread, and a placement
/// always comes in the same overlay update before the plate shows, so the
/// next draw reads the direction of the placement it follows.
static GROWS_DOWN: AtomicBool = AtomicBool::new(true);

pub(super) fn grows_down() -> bool {
    GROWS_DOWN.load(Ordering::Relaxed)
}

/// The overlay's placement for the plate to start at `spot` and grow away
/// from the HUD; `None` when the plate doesn't wrap.
pub(super) fn placement(spot: Spot) -> Option<OverlayPlacement> {
    if !enabled() {
        return None;
    }
    let (placement, down) = match spot {
        Spot::Edge(edge, margin) => (
            OverlayPlacement::Edge {
                edge,
                margin: margin - PAD,
                align: rune::Align::Center,
                inset: 0.0,
            },
            edge != ScreenEdge::Bottom,
        ),
        Spot::Global { x, y, below } => (
            OverlayPlacement::Rect {
                x: x - WIDTH / 2.0,
                y: if below { y - PAD } else { y - SIZE.1 + PAD },
                width: WIDTH,
                height: SIZE.1,
            },
            below,
        ),
    };
    GROWS_DOWN.store(down, Ordering::Relaxed);
    Some(placement)
}

/// Whether the words come from Qwen-Audio 3.1 streaming, whose tentative
/// text is the next sentence with no leading space.
fn qwen_stream() -> bool {
    #[cfg(target_os = "macos")]
    {
        use crate::fork::dropline::Cloud;
        crate::fork::dropline::cloud() == Some(Cloud::Qwen(crate::fork::qwen3::Model::Stream))
    }
    #[cfg(not(target_os = "macos"))]
    false
}

/// The words as one paragraph, and where the tentative part starts in it.
/// With `sentences` (Qwen) they join the way the transcript joins them. A
/// local model's tentative text continues its stable text as decoded (a space
/// when a word starts, none inside a word or before punctuation), so it is
/// appended as is.
pub(super) fn paragraph(stable: &str, tentative: &str, sentences: bool) -> (String, usize) {
    let tentative = tentative.trim_end();
    let content = if sentences {
        crate::transcription::cjk_spacing::join_pieces([stable, tentative])
    } else {
        let tentative = if stable.ends_with(char::is_whitespace) {
            tentative.trim_start()
        } else {
            tentative
        };
        format!("{stable}{tentative}").trim().to_owned()
    };
    let at = content.len() - tentative.trim().len();
    (content, at)
}

/// The plate with its words wrapped, growing `down` from the HUD or up.
pub(super) fn view(state: &Plate, p: &Paint, down: bool) -> El {
    let c = &p.k.c;
    let root = col()
        .key("live-text")
        .w_full()
        .h_full()
        .items_center()
        .px(4.0)
        .py(PAD)
        .hover_motion_within(Anim::INSTANT, Anim::INSTANT);
    let root = if down { root } else { root.justify_end() };
    if let Some(failure) = &state.failure {
        let line = text(failure.clone())
            .key("failure")
            .truncate()
            .font(p.k.ty.ui)
            .color(p.danger());
        return root.child(super::plate(p, line));
    }
    if state.stable.trim().is_empty() && state.tentative.trim().is_empty() {
        return root;
    }
    let (content, at) = paragraph(&state.stable, &state.tentative, qwen_stream());
    let spans = [(0, at, p.text()), (at, content.len(), p.faint())]
        .into_iter()
        .filter(|(start, end, _)| start < end)
        .map(|(start, end, color)| Span::new(start, end).color(color))
        .collect();
    let words = rich(content, spans)
        .key("words")
        .font(p.k.ty.ui)
        .color(p.text());
    let words = if super::is_right_to_left(&state.stable, &state.tentative) {
        words.align(rune::Align::End)
    } else {
        words
    };
    let window = col()
        .key("window")
        .max_h(LINES as f32 * LINE_H)
        .justify_end()
        .clip_rounded(0.0)
        .child(words);
    let plate = col()
        .key("plate")
        .max_w(WIDTH - 8.0)
        .px(14.0)
        .py(PLATE_PY)
        .radius(PLATE_H / 2.0)
        .fill(c.bg_base)
        .border(p.hair, c.border_base)
        .child(window);
    root.child(plate)
}

#[cfg(test)]
mod tests {
    use rune::text::TextSystem;
    use rune::{Cx, Runtime};

    use super::*;

    const SHORT: &str = "So the plan for today";
    const LONG: &str = "So the plan for today is to finish the release notes, then check the \
        streaming numbers on the M4, and after lunch we can review the onboarding flow together";

    fn view_down(s: &Plate, cx: &mut Cx<Plate>) -> El {
        view(s, &Paint::new(cx.system_dark(), cx.env().scale), true)
    }

    fn view_up(s: &Plate, cx: &mut Cx<Plate>) -> El {
        view(s, &Paint::new(cx.system_dark(), cx.env().scale), false)
    }

    fn runtime_plate(plate: Plate, dark: bool, down: bool) -> Runtime<Plate> {
        let mut rt = crate::rune_ui::offscreen::runtime(
            plate,
            if down { view_down } else { view_up },
            SIZE,
            rune::Env {
                system_dark: dark,
                scale: 2.0,
            },
            TextSystem::new(rune_theme_opencode::FONTS, rune_theme_opencode::FAMILIES),
        );
        rt.settle_all();
        rt.frame(0.0);
        rt
    }

    fn runtime(stable: &str, tentative: &str, dark: bool, down: bool) -> Runtime<Plate> {
        runtime_plate(
            Plate {
                stable: stable.into(),
                tentative: tentative.into(),
                wrap: true,
                ..Plate::default()
            },
            dark,
            down,
        )
    }

    fn rect(rt: &Runtime<Plate>, key: &str) -> Option<[f32; 4]> {
        rt.elements()
            .into_iter()
            .find(|e| !e.exiting && e.key.as_deref() == Some(key))
            .map(|e| e.rect)
    }

    const TOLERANCE: f32 = 0.5;

    #[test]
    fn a_long_dictation_keeps_its_newest_line_in_view() {
        let long = [LONG; 4].join(" ");
        for down in [true, false] {
            let rt = runtime(&long, " together with the team", false, down);
            let [_, plate_y, _, plate_h] = rect(&rt, "plate").expect("the plate draws");
            assert!((plate_h - MAX_PLATE_H).abs() < TOLERANCE, "full: {plate_h}");
            let [_, window_y, _, window_h] = rect(&rt, "window").unwrap();
            let [_, words_y, _, words_h] = rect(&rt, "words").unwrap();
            assert!(
                words_y + words_h <= window_y + window_h + TOLERANCE,
                "the newest line stays at the bottom: {words_y} {words_h}"
            );
            assert!(
                words_y < window_y,
                "the older lines run off the top: {words_y} {window_y}"
            );
            assert!(plate_y >= 0.0 && plate_y + plate_h <= SIZE.1, "inside");
        }
    }

    #[test]
    fn a_short_line_is_the_same_pill_as_before() {
        let rt = runtime(SHORT, "", false, true);
        let [x, y, w, h] = rect(&rt, "plate").expect("the plate draws");
        assert!((h - PLATE_H).abs() < TOLERANCE, "one line: {h}");
        assert!(w < WIDTH / 2.0, "the plate hugs a short line: {w}");
        assert!((x + w / 2.0 - WIDTH / 2.0).abs() < 1.0, "centred: {x} {w}");
        assert!((y - PAD).abs() < TOLERANCE, "starts at the top: {y}");
        let up = runtime(SHORT, "", false, false);
        let [_, y, _, h] = rect(&up, "plate").unwrap();
        assert!(
            (y + h - (SIZE.1 - PAD)).abs() < TOLERANCE,
            "starts at the bottom: {y} {h}"
        );
    }

    #[test]
    fn a_few_lines_grow_the_plate_without_cutting() {
        let few = format!("{LONG} {LONG}");
        for down in [true, false] {
            let rt = runtime(&few, "", false, down);
            let [_, _, _, plate_h] = rect(&rt, "plate").unwrap();
            let [_, window_y, _, _] = rect(&rt, "window").unwrap();
            let [_, words_y, _, words_h] = rect(&rt, "words").unwrap();
            assert!(words_h > LINE_H * 2.0, "wrapped: {words_h}");
            assert!(words_h < LINES as f32 * LINE_H, "not full: {words_h}");
            assert!(
                (plate_h - (words_h + 2.0 * PLATE_PY)).abs() < TOLERANCE,
                "the plate wraps its words: {plate_h} {words_h}"
            );
            assert!(words_y >= window_y - TOLERANCE, "nothing is cut");
        }
    }

    #[test]
    fn the_paragraph_joins_like_the_transcript() {
        let joined = |stable, tentative| paragraph(stable, tentative, true);
        assert_eq!(
            joined("So the plan", " is to"),
            ("So the plan is to".into(), 12)
        );
        assert_eq!(joined("今天", "天氣"), ("今天天氣".into(), 6));
        assert_eq!(joined("Hello.", "World"), ("Hello. World".into(), 7));
        assert_eq!(joined("so", ""), ("so".into(), 2));
        assert_eq!(joined("Hello", "world"), ("Hello world".into(), 6));
        assert_eq!(joined("Done.", "3 more"), ("Done. 3 more".into(), 6));
    }

    #[test]
    fn local_partials_keep_the_decoders_spacing() {
        let local = |stable, tentative| paragraph(stable, tentative, false);
        assert_eq!(
            local("So the plan", " is to"),
            ("So the plan is to".into(), 12)
        );
        assert_eq!(local("今天", "天氣"), ("今天天氣".into(), 6));
        assert_eq!(local("Hello", ", world"), ("Hello, world".into(), 5));
        assert_eq!(local("Hel", "lo there"), ("Hello there".into(), 3));
        assert_eq!(local("It is 3.", "5 now"), ("It is 3.5 now".into(), 8));
        assert_eq!(local("", " so the"), ("so the".into(), 0));
        assert_eq!(
            local("hello there ", "world"),
            ("hello there world".into(), 12)
        );
        assert_eq!(
            local("hello there ", " world"),
            ("hello there world".into(), 12)
        );
        assert_eq!(local("so ", ""), ("so".into(), 2));
        assert_eq!(local("so", ""), ("so".into(), 2));
    }

    #[test]
    fn a_failure_notice_stays_one_line_beside_the_hud() {
        let plate = Plate {
            stable: SHORT.into(),
            failure: Some("No microphone is available. Connect a microphone.".into()),
            wrap: true,
            ..Plate::default()
        };
        let rt = runtime_plate(plate, false, true);
        assert!(rect(&rt, "failure").is_some());
        assert!(rect(&rt, "words").is_none());
        let [_, y, _, h] = rect(&rt, "plate").unwrap();
        assert!((h - PLATE_H).abs() < TOLERANCE, "one line: {h}");
        assert!((y - PAD).abs() < TOLERANCE, "beside the HUD: {y}");
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn placement_starts_at_the_hud_and_grows_away_from_it() {
        let global = |below| Spot::Global {
            x: 700.0,
            y: 100.0,
            below,
        };
        assert_eq!(
            placement(global(true)),
            Some(OverlayPlacement::Rect {
                x: 420.0,
                y: 94.0,
                width: 560.0,
                height: 144.0,
            })
        );
        assert!(grows_down());
        assert_eq!(
            placement(global(false)),
            Some(OverlayPlacement::Rect {
                x: 420.0,
                y: 100.0 - 144.0 + PAD,
                width: 560.0,
                height: 144.0,
            })
        );
        assert!(!grows_down());
        assert_eq!(
            placement(Spot::Edge(ScreenEdge::Bottom, 50.0)),
            Some(OverlayPlacement::Edge {
                edge: ScreenEdge::Bottom,
                margin: 44.0,
                align: rune::Align::Center,
                inset: 0.0,
            })
        );
        assert!(!grows_down());
    }

    #[test]
    fn the_overlay_fits_six_lines_of_the_ui_font() {
        assert_eq!(Paint::new(false, 2.0).k.ty.ui.line_height, LINE_H);
        assert_eq!(SIZE, (560.0, 144.0));
    }

    /// Renders the wrapped plate to `HEX_LIVE_TEXT_SNAPS/fork-live-text-*.png`
    /// in both appearances, to compare with the design.
    #[test]
    #[ignore = "set HEX_LIVE_TEXT_SNAPS to a folder; needs a GPU"]
    fn snapshots() {
        let folder = std::path::PathBuf::from(std::env::var("HEX_LIVE_TEXT_SNAPS").unwrap());
        let gpu = rune::render::Gpu::try_new(rune::render::Gpu::instance(), None).unwrap();
        let three = format!("{LONG} {SHORT}");
        let overflow = [LONG; 4].join(" ");
        for (name, stable, tentative, down) in [
            ("short", SHORT, "", true),
            ("three", three.as_str(), "", true),
            (
                "overflow",
                overflow.as_str(),
                " together with the team",
                true,
            ),
            ("tentative", SHORT, " is to finish", true),
            ("up", three.as_str(), " and then", false),
        ] {
            for dark in [false, true] {
                let mut rt = runtime(stable, tentative, dark, down);
                let (w, h) = ((SIZE.0 * 2.0) as u32, (SIZE.1 * 2.0) as u32);
                let mut renderer = crate::rune_ui::offscreen::renderer(&gpu.device);
                let target = crate::rune_ui::offscreen::target(&gpu.device, w, h);
                renderer.upload_images(&gpu.device, &gpu.queue, &mut rt.images);
                renderer.prepare(
                    &gpu.device,
                    &gpu.queue,
                    &mut rt.text.atlas,
                    &rt.instances,
                    (w, h),
                );
                let mut encoder = gpu.device.create_command_encoder(&Default::default());
                let backdrop = if dark { 0.08 } else { 0.62 };
                renderer.draw(
                    &mut encoder,
                    &target.view,
                    [backdrop, backdrop, backdrop, 1.0],
                );
                target.copy(&mut encoder);
                gpu.queue.submit([encoder.finish()]);
                let theme = if dark { "dark" } else { "light" };
                let path = folder.join(format!("fork-live-text-{name}-{theme}.png"));
                rune::render::write_png(&path, w, h, &target.read(&gpu.device)).unwrap();
            }
        }
    }
}
