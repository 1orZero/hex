# Fork notes

`1orzero/hex` is Derek's fork of [anomalyco/hex](https://github.com/anomalyco/hex). The fork works on its
`stable` branch, which follows upstream's published releases (`vX.Y.Z` tags) rather than upstream's
`dev`. The iPhone app comes from the `ios-stable` branch instead, which follows upstream's App Store
tags (`ios-beta-appstore-X.Y.Z`); its own `FORK.md` lists its hooks. This branch's `ios/` is no longer
built. The fork's `dev` branch is kept as it was and is no longer used.

`stable` also holds one untagged upstream state, merged at Derek's request on 2026-12-25: `dev` at
`1d53d15758dcbf76f54c81961ca7fb41523a6c68`, 98 commits after v3.9.1 (the merge before it, on 2026-12-23,
took `51fda476cb64f82516d4adec20eeb233bec20dd2`, 78 commits after v3.9.1). Builds from it still report
the version of the latest release tag they contain, 3.9.1. The next release tag merges as usual.

## Upstream files the fork changes

Fork code lives in files upstream does not have; upstream files carry only the hooks below. When a
fork change has to touch an upstream file, add a row here with the file, the hook (the function or
line), and the purpose, so whoever resolves a release merge knows what to keep. The hooks belong to
the Dropline private API provider (see "Dropline private API"), Qwen (DashScope), which shares the
Dropline hooks (see "Qwen (DashScope)"), the iPhone vocabulary link (see
"Vocabulary"), screen text (see "Screen text"), Traditional Chinese in Annotate and meetings (see
"Traditional Chinese in Annotate and meetings"), meetings through Dropline (see "Meetings through
Dropline"), the Output pane's switches (see "Output switches"), continued dictations in History (see
"Continued dictations in History"), the Jev key (see "Jev key"), wrapped live text (see "Live text wraps (macOS)"), Kiita's vocabulary prompt (see "Kiita"), and the Mac bundle identity (see "Mac app"). Every hook in a file all three OSes build runs only on macOS (behind
`#[cfg(target_os = "macos")]`, or after `build.rs`'s macOS check), so Linux and Windows build upstream's
code unchanged. The exceptions are the live text hooks, which every OS compiles but which change behavior
only on macOS (`fork::enabled()` is false elsewhere), `Cargo.toml`'s transcribe.cpp source, which every OS
builds but which changes nothing without a Kiita GGUF (`nix/package.nix` pins the same commit for the Linux
Nix package), the visibility of `WordTiming` and `History.io`, which changes no behavior, and the Jev model ID, which every OS uses. The `keep_across` hook in `src/meeting/transcript.rs` is an upstream fix carried before a release has
it, not a feature.

| Upstream file | Hook | Purpose |
| --- | --- | --- |
| `src/main.rs` | `mod fork;` (macOS) after `mod feedback;` | Compiles the fork module. |
| `src/meeting/radar/jev.rs`, `src/meeting/radar_tests.rs` | `JEV_MODEL` is `"jev-1.16.0"` (upstream: `"jev-1.13"`), and the test's expected `model` with it (1 line each) | Meeting radar asks Jev 1.16, the first LTSafe Jev. |
| `crates/router/src/routing/jev.rs` | `MODEL` is `"jev-1.16.0"` (upstream: `"jev-1.13"`), with its doc comment, `PRICE_PER_M`'s comment, and the test reply's `model` (6 lines) | Annotate's Jev routing asks Jev 1.16. Upstream's routing eval preferred 1.13 over 1.14; 1.16 has not been through it. |
| `src/parakeet.rs` | `InferenceJob.dropline` field; `fork::dropline::job(&samples, submitted_at)` after `let copied = …;` in the submit path (v3.8.1 moved `diagnostics::persist` after inference starts); `fork::dropline::wait(job.dropline, job.transcript)` in `run_inference_worker` | The dictation-finish point: takes the clip for Dropline and picks Dropline's text or the local one. |
| `src/parakeet.rs` | `InferenceJob.transcript: crate::fork::dropline::Local` in place of `PendingTranscript` (and `PendingTranscript` dropped from the `transcription::engine` import); `crate::fork::dropline::local(&dropline, engine, stream, pause_chunks, samples, offline)` in place of `engine.finish_with_chunks(stream, pause_chunks, samples, offline)` in the submit path | While Dropline takes the clip, the local model transcribes it only after Dropline fails. Without Dropline, or with a live stream, the engine starts it at once as upstream does. |
| `src/dictation.rs` | `begin_stream`: `#[cfg(target_os = "macos")] if self.fork_dropline_live() { return; }` at the top (4 lines); `#[cfg(target_os = "macos")] #[path = "fork/dropline/live.rs"] mod fork_dropline_live;` at the end of the file (4 lines) | While Dropline is selected a hotkey capture opens no local stream and shows no live text. |
| `src/dictation/modes/output.rs` | `record_history`: `#[cfg(target_os = "macos")] model: crate::fork::dropline::history_model(input.total_started),` before upstream's `model: crate::history::dictation_model(),`, which gets `#[cfg(not(target_os = "macos"))]` (3 lines) | History names what made the text: Dropline, or the local model marked as Dropline's fallback. On macOS `input.total_started` is the job's `submitted_at` (`run_inference_worker` in `src/parakeet.rs`), the same instant `job` received. All three OSes build this file, so the other OSes keep upstream's line. |
| `src/recognition/capture_actions.rs` | `handle_hotkey_action`, `HotkeyAction::Start`: `crate::fork::dropline::prepare();` after `worker.prepare_paste();` (1 line) | Opens the Dropline session early (best effort). |
| `src/macos_rune.rs` | `fork::dropline::deselect()` in `StatusItemAction::SelectModel` | Choosing a local model in the menu bar stops using Dropline. |
| `src/rune_ui/picker.rs` | `#[path = "fork_dropline.rs"] pub(in crate::rune_ui) mod fork_dropline;` before `Picker`; `Picker.fork_dropline: fork_dropline::Form` after `details` (`Picker` derives `Default`) | Declares the fork's cloud services module and keeps the picker section's form state. `src/rune_ui.rs` sat exactly at the 1,500-line cap in v3.9.1, so the fork adds no lines there: the module and its state live in `picker.rs`, and its children (`fork_dropline/qwen3.rs`, `qwen3_settings.rs`) carry `#[path]`. Off macOS the module is a stub and the form a unit struct. |
| `src/rune_ui/picker.rs` | `fork_dropline::model_chosen()` at the top of `choose`; `content.children(fork_dropline::section(ui, p))` after the body in `modal` | Choosing a local model in the picker stops using Dropline; the picker's last section adds, uses, and deletes the provider. |
| `src/rune_ui/picker/compare.rs`, `src/rune_ui/picker/list.rs` | `#[cfg(target_os = "macos")] State::InUse if super::fork_dropline::local_is_fallback(ui) => { … fallback_badge(p) }` before `State::InUse => facts::in_use(p),` (4 lines each; v3.9.0 moved `compare.rs`'s into `model_action`, which takes `ui` first and, off macOS, carries `#[cfg_attr(not(target_os = "macos"), allow(unused_variables))]`) | While Dropline is in use, the local model's card and row read 失敗時改用 instead of In use. |
| `src/rune_ui/general.rs` | `super::picker::fork_dropline::model_name(ui, model.name.as_ref())` in the Speech model button; `let description = description.or_else(\|\| super::picker::fork_dropline::status(ui, p));` right before the `rows.push(icon_described_row(… "transcription" …))` that shows the row | General names Dropline while it is in use and shows the last fallback. |
| `src/rune_ui/general.rs` | `basics_rows`, before its final `rows` (v3.9.0 moved the vocabulary, microphone, and launch-at-login rows out of it): `#[cfg(target_os = "macos")] rows.extend(super::picker::fork_dropline::general_rows(ui, p));` right after the `rows.push(icon_described_row(… "transcription" …))` (2 lines) | General's switch for each configured cloud service (使用 Dropline 辨識, 使用 Qwen 辨識), under the Speech model row. |
| `src/rune_ui/general/page_v2.rs` | `GROUPS`, the `transcription` entry: `"fork-",` with its comment right after `"transcription",` (2 lines, every OS; only the Mac has rows with that key prefix) | Labs › New settings window places General's rows by key prefix, so without it the cloud service switches land in More instead of under the Speech model row. The default window needs no hook: it draws `basics_rows` in order, where the switches follow the Speech model row (`rune_ui::picker::fork_dropline::tests` checks both windows). |
| `src/dictation.rs` | `cancel`: `#[cfg(target_os = "macos")] self.fork_dropline_cancel();` before `self.recording = None;` (2 lines) | A cancelled recording ends its Qwen-Audio 3.1 串流 session, so queued audio is not uploaded and no later clip is handed to it. |
| `src/dictation.rs` | `take_partial`: `#[cfg(target_os = "macos")] if let Some(partial) = self.fork_dropline_partial() { return Some(partial); }` at the top (4 lines) | While Qwen-Audio 3.1 串流 is selected, `report_live_text` shows and returns its words (the HUD, Stop phrase), as it does a local stream's. |
| `src/rune_ui.rs` | `poll`: `changed \|= vocabulary::poll(ui) \| picker::fork_dropline::poll(ui, tx);` in place of `changed \|= vocabulary::poll(ui);` (the same line, so the fork adds no lines) | Adopts a finished background save of Dropline or Qwen: the form is drawn again with the result, and a saved service drops the typed key. It also runs `fork_output::poll`, which follows the Jev key's recorder. |
| `src/capture_host.rs` | `scrawl_engine`: `let transcriber = crate::fork::annotate::traditional(transcriber);` first (macOS, 2 lines) | Annotate's capture engine transcribes through the conversion, whichever of Hex's model or Apple Speech `ChosenTranscriber` picks. |
| `src/capture_host/replay.rs` | after `let transcriber = ChosenTranscriber;` in the replay's finish: `let transcriber = crate::fork::annotate::Traditional(std::sync::Arc::new(transcriber));` (macOS, 2 lines) | The 15 s replay transcribes with its own `ChosenTranscriber`, outside the engine. |
| `src/meeting/transcript.rs` | `TrackTranscript::accept_bounded`: `let transcript = crate::fork::traditional::transcript(transcript);` first (macOS, 2 lines) | Every meeting chunk before its words are joined with spaces: the in-call draft, the final pass, a track rebuilt from its WAV, and imports. |
| `src/meeting/transcript.rs` | `TrackTranscript::accept_bounded`, a segmented chunk after a hard cut: `crate::fork::meeting_seam::keep_across(&mut incoming, &self.entries, seam);` after truncating the kept entries and their word times, before `incoming.retain(…)` (macOS, 2 lines) | Upstream fix: the join keeps an incoming segment only if it starts after the middle of the 2 s overlap, so a segment that starts inside the overlap and runs past it was dropped with all of its new speech. A model that answers a chunk as one segment (Qwen3-ASR, also Whisper's longer segments) lost every chunk after a hard cut, which speech with no pause between 6 s and 10 s into a chunk causes. The hook moves that segment to the seam without the speech the kept entries end with; when the two chunks hear the overlap too differently to find that repeat, the segment is kept whole and up to 2 s can show twice (`fork::meeting_seam`, `meeting::fork_tests::a_hard_cut_keeps_the_new_speech_of_a_chunk_answered_as_one_segment`). v3.4.0 and upstream `dev` at df3f3e41b (2026-11-26) have the bug, with the same two `retain` lines; drop the row once a release keeps such segments. |
| `src/meeting/notes.rs` | `clean_title` and `clean_summary`: `let title = &crate::fork::traditional::text(title);` (and `summary`) first (macOS, 2 lines each) | Generated text from either notes writer (Apple Intelligence or OpenCode): the final title and summary, the provisional title, and chapter titles (`chapters::clean_topic` calls `clean_title`). |
| `src/meeting/chapters.rs` | `clean_summary`: `let summary = &crate::fork::traditional::text(summary);` first (macOS, 2 lines) | Live chapter summaries. |
| `src/meeting.rs` | `#[cfg(all(test, target_os = "macos"))] mod fork_tests;` at the end (3 lines) | The fork's tests that need the meeting module's private functions. |
| `src/meeting/entry.rs`, `src/meeting.rs` | `WordTiming` is `pub(crate)` instead of `pub(super)` (1 line); `#[cfg(target_os = "macos")] pub(crate) use entry::WordTiming;` before `pub use entry::{…}` (2 lines) | The Dropline overlay (`fork::dropline::meeting`, `…/meeting/align.rs`) takes each final-pass row with its word timings and keeps, re-times, or drops them. |
| `src/meeting.rs` | `record`: `let _dropline = crate::fork::dropline::meeting::start(&meeting_dir);` after `let given_title = …;` (macOS, 2 lines) | A meeting that starts while Dropline is selected sends its audio to Dropline; the guard lives until `record` returns, after the final pass. |
| `src/meeting/audio_writer.rs` | `write_tracks`: `crate::fork::dropline::meeting::offer(directory, packet.source, packet.position, packet.sample_rate, &packet.samples)` after the packet's samples are written (macOS, 8 lines; v3.7.0 moved the function out of `src/meeting.rs`) | Hands each packet, at its place in the WAV (gaps padded), to the meeting's cutter without waiting. |
| `src/meeting/sweep.rs` | `remove_orphaned_imports`: `crate::fork::dropline::meeting::clear_owed();` first (macOS, 2 lines); the sweep runs once per launch, and upstream `dev` calls it from `src/meeting/recovery.rs` | Once per launch: finds each meeting that sent audio and has no clear outcome, before retention expiry runs, and clears for it on its own thread, including meetings waiting for a final pass that may not run. |
| `src/meeting/transcript.rs`, `src/meeting/transcript/finalize.rs` | `join_timed_entries` becomes `join_timed_entries_with_overlay` with an `overlay` argument, and `join_timed_entries` (tests and other OSes) passes none; `finalize.rs`'s `transcribe_tracks_with` passes `fork::dropline::meeting::overlay` on macOS, and imports `join_timed_entries` only on the other OSes. The final pass and Labs › Transcribe meetings again both run through it. | After local echo detection, the overlay replaces text in covered rows. Unchanged rows keep word timings, rewritten rows use upstream proportional timing for speaker attribution, and deleted rows lose their timings. |
| `ios/HEXMobile/DictationController.swift` | `finishRecording()`: `activeTranscriber.transcribe(` becomes `activeTranscriber.transcribePreferringDropline(` with the same arguments | The iPhone dictation-finish point: Dropline first, the local engine on failure. |
| `ios/HEXMobile/DictationController.swift` | `startRecording(...)`: `ForkDroplineRecognition.prepare(hints: preferences.recognitionHints)` after `let sharesHeard = …` | Opens the Dropline session early (best effort). |
| `ios/HEXMobile/ContentView.swift` | `homeLinksColumn`: `ForkDroplineSettingsCard()` after the Settings pages card | Adds, selects, and deletes the provider. |
| `ios/HEXMobile/HEXMobileApp.swift` | `.forkVocabularyLinks()` on `ContentView`, before its `.onOpenURL` (1 line) | Adds a second URL handler for vocabulary links; upstream's handler ignores hosts other than `keyboard`. |
| `ios/HEXMobile/CustomVocabularyEditor.swift` | `.onReceive(… .forkVocabularyLinkAdded)` after upstream's `.onReceive(… .hexWordsListsDidChange)`, which follows the editor's `.onAppear` (3 lines) | Reloads the editor's cached list after a link adds a term; otherwise the editor's next add or remove writes its stale list back and drops the linked term. |
| `build.rs` | `compile_swift_bridge("fork/screen_text", …)` and the Vision link, after the calendar bridge (2 lines) | Builds screen text's Swift bridge, `src/fork/screen_text.swift`. |
| `build.rs` | `compile_swift_bridge("fork/dashscope_socket", "HEXForkDashScope", &[], None);` after the Vision link (1 line) | Builds the Qwen streaming model's WebSocket bridge, `src/fork/dashscope_socket.swift`. |
| `src/recognition/context_watch.rs` | `ContextWatch.screen_text` (the last field, after upstream's `mode`) and `ScreenTextRead::start()` in `start`; `self.screen_text.begin()`, `.intend()`, `.cancel()` at the end of `begin`, `intend`, and `cancel`; in `finish`, `let screen_text = self.screen_text.finish();` before `finish_snapshot` and `snapshot.fork_screen_text = screen_text;` before `Ok(snapshot)` (8 lines) | One read per capture, started when the capture becomes real or when a short tap finishes, dropped by a cancel, and handed to the snapshot `finish` returns. |
| `src/recognition/capture_actions.rs` | `handle_hotkey_action`, `HotkeyAction::Start`: `context.screen_text.raw(raw);` after `context.begin(picked_mode);` (1 line) | A raw dictation (the raw shortcut, `hex dictation start --raw`) runs no transformation, so it reads nothing. |
| `src/dictation/context.rs` | `ContextSnapshot.fork_screen_text` (macOS), the last field, after upstream's `mode`; `fork_screen_text: Default::default()` after `mode` in `snapshot_of` and in `capture_for_meeting`'s two `Self { … }` (6 lines) | The snapshot a capture finishes with carries its read. |
| `src/dictation/processor.rs`, `src/meeting/detection.rs` | `fork_screen_text: Default::default()` (macOS) in the tests' `context` helpers (2 lines each) | Struct literals that name every field need the new one. |
| `src/personal_commands.rs` | `InvocationContext.screen_lines` (macOS) after `window_title`; `screen_lines: context.fork_screen_text.lines()` in `invocation_context`; `mod fork_screen_text_tests` (`#[path]` to `src/fork/screen_text/transformation_tests.rs`) at the end of the file (9 lines) | Each transformation chain waits for its dictation's read and passes it as `screenLines`; the test module runs a real config against the worker. |
| `src/personal_commands/hex.d.ts` | `screenLines?: readonly string[]` at the end of `HandlerContext` (2 lines) | Types the field for configs. |
| `src/personal_commands.rs` | macOS `tests::personalization_eval` | Uses the existing QuickJS harness to replay synthetic raw text without permission grants or personal settings. |
| `src/transcription/gguf_session.rs` | macOS test-only `personalization_eval` | Runs whole-clip Whisper with and without in-memory vocabulary using the same sealed synthetic WAVs and model. |
| `.config/nextest.toml` | Exact filter for the ignored `personalization_eval::decode_batch` test | Gives each manual ASR arm a 20-minute budget without changing other tests. See the [offline evaluation](tests/fixtures/personalization-qa/README.md). |
| `src/rune_ui/output.rs` | `#[cfg(target_os = "macos")] #[path = "fork_output.rs"] pub(in crate::rune_ui) mod fork_output;` after `mod examples;` (3 lines) | Compiles the Output switches' section; `fork_output/jev_key.rs` carries `#[path]` too. |
| `src/rune_ui/output.rs` | `pane`: a `#[cfg(target_os = "macos")]` block with `content = content.child(fork_output::section(ui, p));` right after `content = content.child(every_dictation(…));` (4 lines) | Output's 轉換選項 section, below Every dictation, with 讀取螢幕文字 and 使用 Jev. |
| `src/rune_ui/find_popover/catalog.rs` | `output`: a `#[cfg(target_os = "macos")]` loop right after `let o = Pane::Output;` that adds an entry for `fork-screen-text`, `fork-jev`, and `fork-jev-key` under 轉換選項 (9 lines) | v3.9.0's settings search (⌘K) needs an entry for every row the window draws (`find_popover::tests::every_settings_row_can_be_found_by_its_title_and_section`), so the Output switches are searchable by their Chinese titles. |
| `nix/package.nix` | `fileset`: `../fork/transforms/zh-tw-numerals.ts` after `../app/update-requirement.txt` and its comment (3 lines) | `code_shape_tests::nix_fileset_includes_compile_time_embedded_files` lists every `include_str!`ed file; the macOS-only `personalization_eval` test module embeds this one. |
| `src/dictation/modes/output.rs` | `record_history`: `match history.record(draft)` becomes `match recorded`, with `#[cfg(target_os = "macos")] let recorded = crate::history::fork_continued::record(history, draft, &input.text);` and `#[cfg(not(target_os = "macos"))] let recorded = history.record(draft);` before it (5 lines) | A dictation whose paste joined the previous dictation's paste is added to that dictation's entry instead of becoming a new one. The other OSes keep upstream's call. |
| `src/paste/macos.rs` | `Paster::insert_text`: `crate::history::fork_continued::begin();`, `let fork_text = text;`, and `let fork_joined = self.continuation.join(revision, joinable, text).is_some();` after `let joinable = …;`, and `crate::history::fork_continued::paste(fork_text, fork_joined);` after `self.continuation.record(…)` (4 lines) | Tells History whether each paste that landed continued the one before it, with the same check the join right after it makes (`Continuation::join` changes nothing). A paste that fails reports nothing: upstream records its dictation in History since anomalyco/hex#4418, and it must become a new entry, not part of the entry before it. `begin` forgets a landed paste that no dictation recorded (Paste Last, an Annotate paste), so a failed paste with the same text cannot take it. |
| `src/history.rs` | `#[cfg(target_os = "macos")] #[path = "fork/history_continued.rs"] pub(crate) mod fork_continued;` at the end of the file (4 lines) | The module sits in `src/fork/` but is `history`'s child, so it changes the store's entries, recordings, and rollup the way `record` does. |
| `src/history/worker.rs` | `History.io` is `pub(super)` instead of private (1 line) | `fork_continued` continues an entry on History's I/O lane: it first writes what the history worker still has queued (the entry's audio, the rollup's count), and no worker save runs until it is done. |
| `src/suppression.rs` | `event_callback`: `if crate::fork::jev_key::take(input) { return ptr::null_mut(); }` right before `send_input` (3 lines); `physical_event_callback`: `if crate::fork::jev_key::claims(code, flags) { return event; }` right before the `is_chord_evidence` check (3 lines) | The session tap keeps the Jev key's press, repeats, and release from the app in front and from the shortcut machines; the HID tap sends no chord evidence for it. Either would discard a held Option dictation. |
| `src/recognition.rs` | `fork_jev_key::follow(&hotkeys, programmatic.is_some());` right after `input_monitor.set_tap_policy(…)`; `#[path = "fork/jev_key/listener.rs"] mod fork_jev_key;` at the end of the file (4 lines) | After each listener pass, tells `fork::jev_key` what records. The module sits in `src/fork/jev_key/` but is `recognition`'s child, so it reads the shortcut machines. |
| `src/recognition/capture_actions.rs` | `handle_hotkey_action`, `Discard`/`Cancel`/`CancelShortcut`: `crate::fork::jev_key::cancelled();` after `context.cancel();` (1 line) | A cancelled dictation keeps no Jev choice and no red wave. |
| `src/parakeet.rs`, `src/parakeet/process_text.rs` | `crate::fork::jev_key::submitted(submitted_at);` after `fork::dropline::job(…)` in the submit path of `parakeet.rs`; `process_job_text` (v3.9.0 moved it to `process_text.rs`): `let profiles = crate::fork::jev_key::profiles(profiles(), job.timings.total_started);` in place of `let profiles = profiles();` (2 lines) | The clip's submission keeps its dictation's choice under `submitted_at`, and processing applies it to that job's profiles. |
| `src/dictation/processor.rs` | `#[cfg(target_os = "macos")] #[path = "../fork/jev_key/profiles.rs"] mod fork_jev_key;` at the end of the file (4 lines) | `processor`'s child, so it puts `jev` into or takes it out of the profiles' steps. |
| `src/rune_hud.rs` | `DotUniforms`: upstream's `ears: [pose.done, pose.fail, pose.shift - pill_dx, 0.0],` gets `#[cfg(not(target_os = "macos"))]`, and a macOS `ears` passes `crate::fork::jev_key::hud_wave()` as `ears.w` (8 lines) | The HUD's wave strength; `ears.w` was unused. |
| `src/rune_hud/painter.rs` | `Painter::pipeline`: append `../fork/jev_hud.wgsl` to `../rune_hud.wgsl` (4 lines, every OS) | Appends the fork's `jev_wave` to the HUD shader. Every OS compiles it, because `rune_hud.wgsl` calls it; with `ears.w` 0 it returns the colour unchanged. |
| `src/rune_hud.wgsl` | `dot_scope_fragment`: the dots' colour and the glow behind them go through `jev_wave(…)` (2 lines, each wrapping an existing expression) | Draws the wave red while Jev is on (`src/fork/jev_hud.wgsl`). With `ears.w` 0 (every other OS, and the goldens) the colour is unchanged. |
| `src/rune_ui/live_text.rs` | Five hooks into `src/rune_ui/fork_live_text.rs` (19 lines added, 3 changed, every OS, inert off macOS because `fork::enabled()` is false there): `#[path = "fork_live_text.rs"] mod fork;` after the `use`s; `Plate.wrap: bool` as the last field; in `install`, `OverlaySpec::new("Hex live text", fork::overlay_size(SIZE), view)` (v3.9.0 builds the spec with `OverlaySpec::new` and builder calls, not a struct literal) and `Plate { wrap: fork::enabled(), ..Plate::default() }` in place of `Plate::default()`; in `Spot::apply`, `overlay.set_placement(Some(fork::placement(self).unwrap_or_else(\|\| self.placement())));`; in `view`, `if plate_state.wrap { return fork::view(plate_state, &p, fork::grows_down()); }` right after `let p = Paint::new(…);` | The live text plate wraps onto up to 6 lines and grows away from the HUD. When a release merge conflicts in `view`, `install`, or `Spot::apply`, keep upstream's version and add these five hooks back. |
| `scripts/file-size-exceptions.txt`, `scripts/folder-shape-exceptions.txt` | File ceilings for `src/capture_host.rs` and `src/dictation.rs` (the fork's lines on top of upstream's; `dictation.rs` passes 1,500 only with them); retained folder entry `src/rune_ui 62`. | Set the file ceiling to the count from `python3 scripts/code-shape.py --check`. `src/rune_ui.rs` has no ceiling: v3.9.1 is exactly 1,500 non-test lines (1,480 at `dev` 1d53d157), so every fork hook there must keep upstream's count (the `poll` hook edits an existing line; the `mod` lines live in `picker.rs` and `output.rs`). v3.6.0 no longer checks folder size. |
| `scripts/build-app.sh` | Cargo `env_args` and `SCRAWL_HELPER_PLIST` assignment | Forwards the fork build ID and accepts a helper plist override. Without them, upstream packaging is unchanged. |
| `src/control/cli/launch.rs` | `open_arguments` | A loose fork CLI opens the installed app by its fork ID. A bundled CLI still opens its own bundle, and a test CLI still falls back to the test ID. |
| `src/desktop/onboarding.rs` | `default_mac_bundle_id` | Uses the fork ID only as the Mac permission repair fallback when the running bundle has no ID. The legacy ID list stays unchanged. |
| `src/microphone_activity.rs` | `is_hex_bundle` | Excludes the fork app and its Scrawl helper from meeting audio sources. |
| `src/audio/hex_microphone.rs` | `driver_candidate_paths` | Looks for the fork's bundled driver at the new install path instead of falling back to the official app's copy. |
| `src/updater.rs` | `Updater::start` | A fork build reports updates unavailable even when launched directly, without LaunchServices environment variables. |
| `Cargo.toml` | `[patch.crates-io]`: the `git` and `rev` of `transcribe-cpp`, `transcribe-cpp-sys`, and `transcribe-cpp-types` | The fork's transcribe.cpp: upstream's pinned revision plus one commit that lets a Kiita GGUF read a context prompt (see "Kiita"). Every OS builds it; models without the GGUF key behave as before. When a release merge changes upstream's pin, rebase that commit onto the new revision, push it to a new branch `hex-fork/cohere-v2-context-vX.Y.Z` (earlier branches stay, so older `stable` commits still build), and point all three lines at the result. |
| `nix/package.nix` | `cargoGitDependencies."transcribe-cpp-sys-0.6.0"`: `rev` and `hash` (2 lines) | The Nix build's pin of the same commit; `scripts/check-nix-git-pins.py` fails while its `rev` differs from `Cargo.lock`'s. After each rebase above, set `rev` to the new commit and `hash` to the output of `python3 -I fork/nix_git_hash.py ~/.hex-fork/transcribe.cpp <commit>` (the Mac has no Nix). When upstream bumps its pin, these two lines conflict, in the same merge as `Cargo.toml`'s; keep the key upstream uses. The fork changes these two lines rather than adding its own Nix override: an override needs changes to `nix/package.nix` and `scripts/check-nix-git-pins.py` too, and it would still conflict whenever upstream bumps its pin, the only time the fork's commit changes. |
| `src/transcription/definitions.rs` | `vocabulary_use`: `#[cfg(target_os = "macos")] ModelRuntime::Gguf(artifact) if crate::fork::kiita::reads_context(artifact) => VocabularyUse::Prompt,` before the GGUF arm; `vocabulary_terms_read`: `#[cfg(target_os = "macos")] ModelRuntime::Gguf(_) if !self.uses_vocabulary() => 0,` first (6 lines) | A Kiita import reads the vocabulary as a prompt: Settings says so, screen terms are read for it, and "sounds like" spellings are corrected after its runs. The released Cohere Transcribe 2 models still read none. |
| `src/dictation/vocabulary.rs` | `prompt_chars`: `#[cfg(target_os = "macos")] "cohere_v2" => Some(crate::fork::kiita::PROMPT_CHARS),` (2 lines) | Kiita's prompt budget. `gguf_session` asks for it only when transcribe.cpp advertises a context prompt, which it does only for a Kiita GGUF. |

The window hooks draw nothing in scenes and tests (`Ui::live` is false), so the goldens are unchanged.

Merging v3.5.0 moved these hooks: `handle_hotkey_action` went from `src/recognition.rs` to
`src/recognition/capture_actions.rs`, `record_history` from `src/parakeet.rs` to
`src/dictation/modes/output.rs`, and the Output pane lost its Try card, so 轉換選項 now follows Every
dictation. Words on screen and Rewrite reads nearby text added `screen_terms`, `caret_text`, and
`bundle_name` where the fork adds `fork_screen_text`; the fork's field stays after them. v3.5.0 includes
anomalyco/hex#1734, so the fork no longer carries it in `crates/capture/build.rs`.

Merging v3.8.1 moved the meeting final pass from `src/meeting/transcript.rs` to
`src/meeting/transcript/finalize.rs`, so the Dropline overlay hook moved with it. Each shortcut picks a mode
added `mode` where the fork adds `fork_screen_text` and the screen text read; the fork's field and calls stay
after it.

Merging v3.9.0 moved `process_job_text` from `src/parakeet.rs` to `src/parakeet/process_text.rs`, built
`OverlaySpec` with `OverlaySpec::new` and builder calls, split `compare.rs`'s table into `model_action` and a
stacked layout, and moved General's vocabulary, microphone, and launch-at-login rows out of `basics_rows`; the
fork's hooks moved with them. `recorder_face` takes an `erasable` target (the Jev key passes none), and
`recognition::hotkeys::Shortcut` gained `Translate` (a raw capture, so the Jev key ignores it, as it does
`Raw`). `Transcribed` gained `language` and `ocr_prompt`; a Dropline or Qwen text sets neither. Rune's `Button`
dropped `on_press_tx` for `on_press`. v3.9.1 includes the `clean_summary` fix, so the fork no longer carries it.

Merging upstream `dev` at 51fda476 made the grouped settings window the only one, so General's switches
needed the `page_v2.rs` row above, and `src/dictation.rs` crossed 1,500 non-test lines with the fork's
hooks. transcribe.cpp's pin did not change.

Merging upstream `dev` at 1d53d157 put that grouped window back in Labs (Labs › New settings window,
anomalyco/hex#4422) and made the earlier window the default again. No hook moved: both windows build
General from `basics_rows` and Output from `output::pane`, and `controls::section` insets 轉換選項's heading
for each. Upstream now records a dictation in History when its paste fails (anomalyco/hex#4418), so the
`src/paste/macos.rs` hook reports a paste only after it lands. transcribe.cpp's pin and the vocabulary
limits did not change.

## Fork-only files

- `FORK.md`: this file.
- `fork/daily.sh`: the daily sync, build, and install pipeline. Its steps live in `fork/lib/sync.sh`,
  `fork/lib/mac.sh`, and `fork/lib/ios.sh`.
- `src/fork/mac_identity.rs`: the runtime hooks driven by the Mac fork build ID.
- `fork/test_mac_install.sh` and `fork/test_mac_bundle.sh`: isolated installation and Mac bundle checks.
- `src/fork.rs`, `src/fork/dropline.rs`, `src/fork/dropline/`, and `src/rune_ui/fork_dropline.rs`: the
  Dropline private API provider in the Mac app.
- `src/fork/qwen3.rs`, `src/fork/qwen3/` (`batch`, `stream`, `run`, `socket`, `live`, `request`, `store`,
  `settings`), `src/fork/dashscope_socket.swift`, `src/rune_ui/fork_dropline/qwen3.rs`,
  `src/rune_ui/fork_dropline/qwen3_settings.rs`,
  `docs/design/mac-qwen3-asr-flash.pen`, `docs/design/mac-qwen3-asr-flash/`,
  `docs/plans/mac-qwen3-asr-flash.md`, `docs/design/mac-qwen-audio-3-1.pen`,
  `docs/design/mac-qwen-audio-3-1/`, `docs/plans/mac-qwen-audio-3-1.md`,
  `docs/design/mac-qwen-settings.pen`, `docs/design/mac-qwen-settings/`, and
  `docs/plans/mac-qwen-settings.md`: the Qwen models and their settings in the Mac app, their designs, and
  their plans.
- `src/rune_ui/fork_live_text.rs`, `docs/design/mac-live-text-wrap.pen`, `docs/design/mac-live-text-wrap/`, and
  `docs/plans/mac-live-text-wrap.md`: the wrapped live text plate on the Mac, its design, and its plan.
- `ios/HEXShared/Fork/`, `ios/HEXMobile/Fork/`, and `ios/HEXMobileTests/ForkDropline*Tests.swift`: the same
  provider in the iPhone app.
- `ios/HEXMobile/Fork/VocabularyLink.swift` and `ios/HEXMobileTests/Fork/VocabularyLinkTests.swift`: the
  iPhone vocabulary link.
- `fork/vocabulary.py` and `fork/test_vocabulary.py`: nightly vocabulary upkeep and its tests (see "Vocabulary").
- `scripts/personalization-eval.py` and `scripts/test-personalization-eval.py`: the offline personalization
  runner and scorer tests.
- `src/personal_commands/tests/personalization_eval.rs` and
  `src/transcription/gguf_session/personalization_eval.rs`: the macOS QuickJS and Whisper evaluation tests.
- `tests/fixtures/personalization-qa/`: the sealed synthetic corpus, example rule, and evaluation instructions.
- [Optional macOS numerals transform](fork/transforms/README.md) and its
  [synthetic text evaluation](tests/fixtures/numerals-qa/README.md).
- `src/fork/screen_text.rs`, `src/fork/screen_text.swift`, `src/fork/screen_text/transformation_tests.rs`, and
  `tests/fixtures/fork/qa-screen-text.png`: screen text (see "Screen text").
- `src/rune_ui/fork_output.rs`: the Output switches (see "Output switches").
- `src/fork/jev.rs`: where `jev` goes in a mode's steps, shared by 使用 Jev and the Jev key.
- `src/fork/jev_key.rs`, `src/fork/jev_key/`, `src/fork/jev_hud.wgsl`, and `src/rune_ui/fork_output/jev_key.rs`: the Jev key
  and its red HUD wave (see "Jev key").
- `src/fork/history_continued.rs`: continued dictations in History (see "Continued dictations in History").
- `src/fork/traditional.rs`, `src/fork/annotate.rs`, and `src/meeting/fork_tests.rs`: Traditional Chinese in
  Annotate and meetings.
- `src/fork/dropline/meeting.rs` and `src/fork/dropline/meeting/`: meetings through Dropline.
- `src/fork/meeting_seam.rs`: meeting segments that run across a hard cut (see the
  `src/meeting/transcript.rs` `keep_across` row); its end-to-end test is in `src/meeting/fork_tests.rs`.
- `fork/docs/`: the glossary (`GLOSSARY.md`) and the decisions (`adr/`) behind the fork's meeting, Annotate,
  and screen text features, in Traditional Chinese as Derek accepted them.
- `src/fork/kiita.rs` and `fork/kiita_gguf.py`: Kiita's vocabulary prompt and the script that builds its GGUF
  (see "Kiita").
- `fork/nix_git_hash.py`: the Nix output hash of a Git commit, computed without Nix, for `nix/package.nix`'s
  transcribe.cpp pin (see its row above).

## Kiita

[Kiita](https://huggingface.co/cattworks/kiita-nano) (`cattworks/kiita-nano`, 450M, and `cattworks/kiita-2b`) is
Cohere Transcribe 2 with a decoder LoRA merged into its weights, trained to spell the terms placed after
`<|startofcontext|>` in the decoder prompt. Hex Fork feeds it the vocabulary there, the way Whisper reads its
prompt: the first terms that fit 400 characters, joined with ", ", in whole-clip runs only. Live streams and
the released Cohere Transcribe 2 models get no vocabulary.

```text
saved vocabulary + mode terms + screen terms
  └─ gguf_session: Prompt(400) "Kaffar, Dropline, Veraze, …"           (src/fork/kiita.rs)
      └─ transcribe.cpp cohere_v2, only when the GGUF sets stt.cohere_v2.prompt.context_token_id
          ▁ <|startofcontext|> [terms, ≤ 256 tokens] <|startoftranscript|> <|pnc|> <|style|> <|lang|>
```

Hex recognizes a Kiita import by its header: architecture `cohere_v2` and `stt.variant` starting with
`kiita`. transcribe.cpp puts the prompt in only when the file also sets `stt.cohere_v2.prompt.context_token_id`,
which `fork/kiita_gguf.py` writes. The transcribe.cpp commit is on branch `hex-fork/cohere-v2-context-v3.9.1` of
[1orZero/transcribe.cpp](https://github.com/1orZero/transcribe.cpp/tree/hex-fork/cohere-v2-context-v3.9.1), a fork of
`anomalyco/transcribe.cpp`, on top of the revision v3.9.1 pins; `hex-fork/cohere-v2-context-v3.8.1` and
`hex-fork/cohere-v2-context` keep the v3.8.1 and v3.7.0 ones.
`~/.hex-fork/transcribe.cpp` is its clone. `Cargo.toml`, `Cargo.lock`, and `nix/package.nix` all name the commit.

### Build and import the GGUF

transcribe.cpp's converter targets a pre-release Transformers API, so `fork/kiita_gguf.py` starts from the
official BF16 GGUF instead. It swaps in Kiita's 44 (Nano) or 88 (2B) decoder projections bit-exactly, checks
that every other decoder tensor matches, renames the model, and adds the context key.

```sh
uv venv --python 3.12 env && VIRTUAL_ENV=env uv pip install torch gguf safetensors numpy
huggingface-cli download cattworks/kiita-nano --local-dir kiita-nano
huggingface-cli download handy-computer/cohere-transcribe-2.0-nano-gguf cohere-transcribe-2.0-nano-BF16.gguf \
  --revision e964315c3683c5c767418452ccce0819f455ac11 --local-dir base
env/bin/python -I fork/kiita_gguf.py base/cohere-transcribe-2.0-nano-BF16.gguf kiita-nano kiita-nano-BF16.gguf \
  --variant kiita-nano --name "Kiita Nano" --repo cattworks/kiita-nano
cmake -S ~/.hex-fork/transcribe.cpp -B build -DCMAKE_BUILD_TYPE=Release -DTRANSCRIBE_BUILD_TOOLS=ON && cmake --build build -j
build/bin/transcribe-quantize kiita-nano-BF16.gguf kiita-nano-Q8_0.gguf --quant Q8_0
"/Applications/Hex Fork.app/Contents/MacOS/hex" model import kiita-nano-Q8_0.gguf
```

For the 2B, use `cattworks/kiita-2b`, `handy-computer/cohere-transcribe-2.0-gguf`'s
`cohere-transcribe-2.0-BF16.gguf` at `c5ee570b152bafdede71a08da15a10526d889209`, and
`--variant kiita-2b --name "Kiita 2B" --repo cattworks/kiita-2b`. Quantizing the official BF16 files the same way
reproduces the catalog's Q8_0 files byte for byte. Choose the import in the model picker; Hex runs only F32, F16,
and Q8_0 weights without Labs › Smaller model files.

## Dropline private API

A custom transcription provider, "Dropline 私人 API", in the Mac and iPhone apps. While it is selected, a
finished dictation's recording is sent to Dropline's private API and its text replaces the local model's;
the rest of the pipeline (corrections, modes, transformations, paste) is unchanged. When Dropline
fails (network error, timeout, a second 401 after one token refetch, a bad answer), the dictation uses the
local model's text of the same recording and says why. An empty `final_text` is a valid answer: Dropline
heard no speech, so the dictation inserts nothing and does not fall back.

- The access token comes from a token endpoint (default `https://voice.veraze.io/v1/dropline-private/token`)
  called with a bearer. The endpoint must be https. Saving the provider fetches one token first and stores
  nothing if that fails.
- Context: Hex's vocabulary terms go to Dropline as `context.text`.
- Audio: long pauses shortened and edges trimmed per 20 ms block (Derek Voice's `keptPackets`), then
  24 kbit/s Ogg Opus.

### Mac

- `src/fork/dropline/client.rs` calls `src/fork/dropline/text.rs` on a successful `final_text` before
  the dictation worker receives it. Apple's offline `Hans-Hant` transform changes Han characters,
  not regional terms: `软件` becomes `軟件`, not `軟體`. The client keeps common existing spellings
  such as `了解` and the Cantonese particle `吓`, and uses Taiwan forms such as `啟` for `启`.
  It skips backtick-quoted code, Han identifiers marked by an underscore, and runs with kana or Hangul.
  For mixed Chinese text, it uses a simplified copy to look up the whole phrase and keeps the input
  characters that were already distinctly traditional. This distinguishes `干擾` from `干燥` without
  treating either spelling as a rule for every name or phrase. Local and fallback transcripts bypass
  this parser.
- `answer` in `src/fork/dropline.rs` corrects every cloud answer (Dropline and the three Qwen models) as a
  local whole-clip run of a prompt model is corrected in `gguf_session`: each usable "Misheard as" spelling
  (at least two letters or digits, not the term itself) becomes its term wherever it is not part of a
  vocabulary term (`vocabulary::correct_sounds_like`), then, only while Labs › Sound-alike vocabulary is
  on, `vocabulary::correct_sound_alikes` runs in Qwen's 語言 setting (none for Dropline, which detects the
  language). Neither runs while
  the Vocabulary boost is Off. Both read the focused mode's terms (`vocabulary::for_dictation`), as the
  local run does. The answer is already Traditional Chinese, so a Traditional spelling matches it. A local
  fallback's text was corrected by its own run and is not corrected again. Live text and meetings
  through Dropline (`dropline::meeting`) are not corrected. `vocabulary.rs` is unchanged: the fork calls
  its existing functions on a `transcribe_cpp::Transcript` that holds only the text.
- No other speech model runs while Dropline is selected: a hotkey capture opens no local live stream, and
  the local model transcribes the finished clip only after Dropline fails. The local model stays loaded for
  that fallback. General and the model picker show the last fallback.
- Live text (`src/fork/dropline/live.rs`): while Dropline is selected, Hex shows no live text and sends
  no live transcription requests. Labs › Live text applies only to local models.
- History's Speech model names what made each dictation's text: `Dropline 私人 API` when Dropline
  answered, the local model followed by `（Dropline 失敗後改用）` when it fell back (for example
  `Qwen3-ASR 1.7B（Dropline 失敗後改用）`), and the local model alone when Dropline wasn't selected.
  History's search matches the same text (`hex history` doesn't print the model). Inference is how long
  the text took: Dropline's request when it answered, or Dropline's attempt plus the local transcript when
  it fell back. The fallback's model is read when the local transcript finishes, so a model chosen before History records the dictation doesn't
  rename it. Answers live in memory by submission instant until History records the dictation or 16
  newer answers push them out (a dictation History never records: cancelled, no speech, a failed paste,
  the local API's).
- While Dropline is in use, the picker's local model reads 失敗時改用 where it read In use; Dropline's row
  reads 使用中.
- General's 使用 Dropline 辨識 switch, under the Speech model row, shows once the provider is set up. It
  flips the provider's `selected`, the same state the picker changes, so there is nothing to keep in step:
  on is the picker's 使用 (Dropline, falling back to the local model), off goes straight to that local
  model (which the picker then shows as In use instead of 失敗時改用), and choosing a local model in the
  picker or the menu bar turns it off and makes that model the fallback. `hex settings` has no key for it,
  because the registry reads and writes only `settings.json` and the selection lives in
  `fork/dropline-private.json`.
- The bearer lives in the Keychain (service `anomaly.hex.fork.dropline-private`, account = the data
  folder); the endpoint and selection in `fork/dropline-private.json` in the data folder. Opus comes from
  macOS's encoder.
- Saving adds the provider; choosing it with 使用 selects it, and choosing a local model in the picker or
  the menu bar stops using it.
- `fork_dropline_live` also hands the recording to `fork::qwen3::live` while Qwen-Audio 3.1 串流 is selected.
- `job` and `wait` in `src/fork/dropline.rs` are also where Qwen takes the clip: live text and
  the local fallback follow whether any cloud service is selected (`dropline::cloud_selected()`), not
  only Dropline.

### iPhone

This describes this branch's `ios/`, which is no longer built; the installed iPhone app is
`ios-stable`'s, whose `FORK.md` describes the provider there, keyboard dictation included.

- Keyboard dictation is recorded and transcribed by the app's `DictationController` (the keyboard only
  sends start and stop through `KeyboardBridge`), so it takes the same path. The local engine
  transcribes the same file only after Dropline fails (any failure other than cancellation).
- Settings: endpoint, selection, and the last fallback in the App Group defaults; the bearer in the
  Keychain (service `anomaly.hex.fork.dropline-private`, account `bearer`, access group
  `KeyboardBridge.appGroup`, after first unlock). The daily pipeline's identity rewrite moves that group
  with the app.
- Saving the provider selects it.

## Qwen (DashScope)

A second cloud dictation service on the Mac, "Qwen（阿里雲百煉）", beside Dropline, with three models that
share one host and one key: Qwen-Audio 3.1 串流 (`qwen-audio-3.1-asr-flash-message`, WebSocket),
Qwen-Audio 3.1 非即時 (`qwen-audio-3.1-asr-flash`, one HTTPS request), and Qwen3-ASR-Flash
(`qwen3-asr-flash`, OpenAI-compatible). The service's row sits under Dropline's in the model picker's
custom services section: the service row (host, 刪除) and one indented row per model (使用 / 使用中).
Adding it asks for a DashScope host and an API key; saving first reads `GET /compatible-mode/v1/models`
with the key and stores nothing when that fails. Only `dashscope.aliyuncs.com` and
`<workspace>.cn-beijing.maas.aliyuncs.com` hosts are accepted. Saving does not select a model.

- One service per dictation. Selecting a Qwen model deselects Dropline and the reverse; choosing a local
  model in the picker or the menu bar deselects both. General has one switch per configured service
  (使用 Qwen 辨識 beside 使用 Dropline 辨識); the Qwen switch selects the model chosen last, Qwen3-ASR-Flash
  when none was. Meetings stay on the local model unless Dropline is selected.
- The routing hooks are Dropline's: `fork::dropline::job` and `wait` hand the clip to
  `fork::qwen3::transcribe(model, …)`, and `cloud()` names `Cloud::Qwen(model)`.
- Qwen3-ASR-Flash: a finished dictation's clip is sent once: long pauses shortened, 24 kbit/s Ogg Opus, one
  `POST https://<host>/compatible-mode/v1/chat/completions` with `stream: false` and
  `asr_options.enable_itn: true` (`asr_options.language` only when Qwen's language is 國語, 粵語, or 英文). Vocabulary terms go in a `system`
  message (`", "`-joined, whole words, at most 3,000 characters); a reply that echoes a qualifying run of at
  least two terms is no speech: nothing is inserted and the local model does not run.
- 非即時: the same clip, one `POST https://<host>/api/v1/services/aigc/multimodal-generation/generation`
  (`input.messages` with the Ogg as a Data URI, `parameters.format: opus`, `sample_rate: "16000"`,
  `keep_dialect: true`, `vocabulary`, and with the settings `language_hints` and `vocabulary_id`), read from
  `output.text`. No `X-DashScope-SSE` header is sent
  (`client::Request` has no custom headers; live-tested that DashScope answers JSON without it).
- 串流: while a hotkey recording is made, `fork_dropline_live` in `src/fork/dropline/live.rs` (the
  `#[path]` module `dictation.rs` includes) hands the recording's audio to `fork::qwen3::live::feed`, 16 kHz
  s16le over one WebSocket (`wss://<host>/api-ws/v1/inference`, run-task `streaming: duplex`, `format: pcm`,
  `intermediate_result_enabled`, `heartbeat`, `keep_dialect`, `disfluency_removal_enabled`, and with the
  settings `language_hints` and `vocabulary_id`). The
  WebSocket is `URLSessionWebSocketTask` in `src/fork/dashscope_socket.swift`, behind `qwen3::socket`. The
  recording always streams. Its words reach `report_live_text` through `take_partial` (the hook in the
  table above), so the HUD shows them only when Labs › Live text is on or the first run's practice field wants the plate
  (decided once, when the session opens), and Labs › Stop phrase reads them like a local stream's; the
  words are read only while one of these (or a `/dictations` client) asks for them, as for a local stream. Audio that the socket has not taken
  stays under about 2 MiB; a run that falls further behind fails (nothing blocks capture) and the recording
  is sent whole. When the capture ends with the clip the session heard (same first
  16,000 samples, at most 0.5 s past the clip), `fork::dropline::job` calls `live::finish`: the tail is
  sent, finish-task goes out, and the run is parked; `wait` takes its result (10 s at most, within the
  budget) — the "handoff" path. Any other clip, or a failure a resend can mend, is sent whole on a new
  connection as Ogg Opus in 3,200-byte frames (178 s at most) — the "resend" path. A cancelled recording's
  session ends at the cancel (the `cancel` hook above), or on its own after 15 s idle. Key refusals, 429, task failures, and
  too-long clips are not resent, also when they happen while recording: the failed session is parked and
  its failure is the answer. `hex dictation start` takes the hotkey's capture path, so it streams and hands off like a hotkey
  recording; only a local API (`POST /dictations`) recording never streams (`begin_stream` runs for hotkey
  captures only) and is sent whole.
  Known limitation: only `DictationCapture::cancel` ends a session. The Labs path that keeps a shortcut-cancelled
  recording's words (`CancelSpoken` in `src/dictation/audio.rs`) finishes the recording instead, so its
  session lingers until the next recording or 15 s idle; a local API clip that begins with the very same
  16,000 samples within 5 s would then be handed to it. Real microphone audio never repeats exactly.
- Both new models send the vocabulary as `parameters.vocabulary` (each word at weight 5, at most 2,000
  words of at most 64 characters); results are converted to Traditional Chinese and take the vocabulary's spellings like
  Dropline's (Dropline private API › Mac).
- Limits: batch and Qwen3 clips stop at 298 s after pause shortening (and Qwen3 at 10 MiB of Data URI);
  each wait is 10 s plus 1 ms per 30 Ogg bytes, within a 25 s budget per dictation. 502, 503, 504 and
  network errors are sent once more when 5 s of the budget is left; timeouts, 429, refused keys, and too
  long recordings are not. A Qwen3 reply that hits the output limit is a bad response.
- Any failure runs the local model on the same clip and records why (General and the picker show the last
  one, on the model that failed until that Qwen model next answers or the service is deleted; a local or Dropline
  dictation does not clear it). DashScope's own error messages are never logged, shown, or kept; only the
  task's `error_code`. History names the model, or the local model followed by `（<model> 失敗後改用）`.
- Settings: the service row's 設定 button (收起 while open) opens a panel under the three model rows
  (`src/rune_ui/fork_dropline/qwen3_settings.rs`, drawn only in the live window): 語言 (自動, 國語, 粵語,
  英文), 過濾語氣詞並潤色 (only while the model is 串流), 字典 (read-only count of the words DashScope gets),
  超級熱詞, 預編譯熱詞 ID, and 主機. All three models share one set (`fork::qwen3::Settings`,
  `src/fork/qwen3/settings.rs`); each change is saved at once and read when a session or request starts.
  The host is saved by Enter or 儲存 once the saved key reads the models list there (`qwen3::update_host`).

  | Setting | 串流 | 非即時 | Qwen3-ASR-Flash |
  |---|---|---|---|
  | 語言 | `parameters.language_hints` `["zh"]` or `["en"]`; none for 自動 and 粵語 | same | `asr_options.language` `zh`, `yue`, or `en`; none for 自動 |
  | 過濾語氣詞並潤色 | `parameters.disfluency_removal_enabled` | not sent | not sent |
  | 超級熱詞 (at most 50; `,` `，` `、` or a new line) | in `parameters.vocabulary` first, weight 50 (the dictionary's words weigh 5) | same | first in the `system` message |
  | 預編譯熱詞 ID | `parameters.vocabulary_id` (trimmed; not sent when blank) | same | not sent |

- Storage: `fork/dashscope-qwen3.json` (`{"host": …, "selected": …, "model": …, "language": …,
  "disfluency_removal": …, "super_words": …, "vocabulary_id": …}`; a file without `model` reads as
  Qwen3-ASR-Flash, one without the four settings reads with their defaults, an unknown `language` reads as
  自動; an older build ignores the new fields and drops them when it saves; deleting the service removes the
  file and so the settings) in the data folder; the key in the Keychain (service
  `anomaly.hex.fork.dashscope`, account = the data folder). Neither is in `settings.json`, so
  `hex settings` has no key for them. Once saved, the key is never shown again, and the form's copy of it is
  dropped as soon as the save succeeds (`fork_dropline::poll`).
- Differences from the iPhone's (`ForkDashScope*.swift`): the settings match; the language is a segmented
  control and the key cannot be changed in place (delete the service and add it again), live text shows by
  Labs › Live text and not 「Show what I say」, the handoff compares the samples of the same process, and no `X-DashScope-SSE` header. Sentences join like the other engines'
  pieces (`cjk_spacing::join_pieces`), so a Chinese sentence followed by a Latin one gets a space.
- The designs are `docs/design/mac-qwen3-asr-flash.pen`, `docs/design/mac-qwen-audio-3-1.pen`, and
  `docs/design/mac-qwen-settings.pen`; the plans are `docs/plans/mac-qwen3-asr-flash.md`,
  `docs/plans/mac-qwen-audio-3-1.md`, and `docs/plans/mac-qwen-settings.md`.

## Traditional Chinese in Annotate and meetings

Mac only. Annotate and meetings keep transcribing with the local model; their text goes through the same
conversion as Dropline's answers (`src/fork/dropline/text.rs`, re-exported as `crate::fork::traditional::text`),
so identifiers, the Cantonese particle `吓`, and Taiwan forms come out the same everywhere. Times never change.

- Timed words convert as one run without separators, then each word gets back as many characters as it had:
  the conversion reads context, and a phrase a model split across words (`头` + `发`) would otherwise become
  `頭發` instead of `頭髮`. A word's own leading and trailing spaces stay in place. A space joins the run
  only where a Chinese character meets a Chinese character and neither word holds an identifier's `_`, a
  backtick, kana, or Hangul; anywhere else it still separates the words, as in the transcript's text. When the run's conversion changes its length, each word converts on its own and only
  their count is logged. A transcript's text and each segment convert whole.
- Annotate: the capture engine's transcriber and the 15 s replay's convert `text`, `segments`, and `words`,
  so `summary.md`, `scrawl.json`, each keyframe's narration, the clipboard, and Paste read converted text.
  Not converted: the retranscription Scrawl runs after Apple's speech model downloads
  (`crates/capture/src/speech_model.rs`) and Apple's live-transcription experiment
  (`crates/capture/src/live_transcribe.rs`), which run outside these transcribers; neither runs with
  `capture.transcriber = parakeet`.
- Meetings: every chunk converts as the track accepts it, so the in-call draft, the final
  transcript, its Markdown, and `hex meetings` read converted text. Generated titles, summaries, and chapters
  convert in the shared cleaners, whichever writer produced them. A title the user typed, calendar names,
  hand-edited notes, links, and exported files are left alone.
- The summary prompt is English and names no output language, so a writer may still answer in English.

## Meetings through Dropline

Mac only. A meeting that starts while Dropline is selected sends its audio to Dropline in segments while it
records, and the final transcript takes Dropline's words where they line up with the local transcript. The
in-call draft stays local (ADR-0003; upstream removed Copy new and ⌥⌃V in v3.5.0). `src/fork/dropline/meeting.rs` runs it;
`fork/docs/adr/` has the decisions.

- Start: the selection, the token endpoint, the bearer, and the vocabulary are read once, when the meeting
  starts, and hold for the whole meeting. Without Dropline selected, nothing starts: no threads, no file,
  no network.
- Segments: each track's packets come from the WAV writer with their positions in the WAV, resampled to
  16 kHz. A segment ends in the middle of the first pause of 0.5 s or more (25 blocks of 20 ms) once it is
  70% of 178 s long, and at 178 s otherwise. A block counts as a pause below the 10th-percentile level of
  the segment's first 70% plus 6 dB, and never below 45 on the 20 ms level scale that dictation uses
  (`src/fork/dropline/audio.rs`). A gap in the positions ends a segment, and segment times are WAV
  positions, gaps included. A tail shorter than 500 ms isn't sent, and a segment with no block above the
  threshold is recorded as answered with no text and isn't sent. Packets the cutter can't take in time
  (4,096 behind) become a gap that keeps local text.
- Sending: each segment is encoded as Ogg Opus and queued; at most 20 wait, and later ones fail. The meeting
  sends one segment at a time on its own threads with its own token, and never touches dictation's
  prepared session or the status General shows. The vocabulary goes as context. The text is
  `transcript.text`, else `final_text`, through the same Traditional conversion.
- Retries (ADR-0005): each request gets 60 s. A 429 waits for `Retry-After` (5 s without it, at most 60 s,
  at most 10 times) and doesn't count as a send; a 502–504, a network error, or a timeout is sent at most
  twice; a 401 fetches a new token once; other statuses and bad answers aren't resent. An authorization
  failure (no provider, the token endpoint refusing, the Worker refusing the bearer, a second 401, or
  Dropline answering 403) stops the meeting's sends.
- Final pass: Stop cuts each track's tail and waits up to 3 minutes for the queue, and gives up at once when
  Hex is quitting; segments still unanswered fail. The local transcript is merged and echo-suppressed as
  before. Then each local entry takes part in the alignment of every answered segment it overlaps and takes
  the part of Dropline's text aligned with it (characters compared in Simplified form, without spaces or
  punctuation, lower case), its ends moved to nearby punctuation (not an ASCII mark or `’` between two
  ASCII letters or digits, as in `1.5` or `can't`) and never inside a word (letters and digits of a
  script written with spaces, with ASCII marks and `’`), so a word Dropline corrected or joined stays
  whole. An entry spanning segments joins its parts in order, with a space between two words of a script
  written with spaces; Thai, Lao, Tibetan, Burmese, Khmer, Chinese, Japanese, and full-width forms get
  none. Where a letter or digit meets another, the entry's local text decides, since a 178 s cut can fall
  inside a word: a space when it writes the two words apart, none when it writes them as one word, and the
  local text is kept when it writes them neither way. It keeps its local text when a stretch it overlaps
  has no answer (failed, unsent, or in no segment, such as a tail under 500 ms or a gap) or aligned too
  weakly, or when the segment holding its middle had no speech or Dropline heard none there; a segment
  without speech that it only crosses into adds nothing. Its words still don't go to a neighbour.
  Dropline's words for entries dropped as echo are dropped too.
  A segment whose alignment ratio is below 0.4 keeps local text (ADR-0008), as do failed, unsent, and
  uncovered stretches. The ratio is logged as a number; no text is logged.
- `fork-dropline.ndjson` (0600) in the meeting folder records the provider, each segment's track, number,
  `[start, end)` in samples of the track resampled to 16 kHz (not the WAV's own rate), whether it was sent,
  its state and text, and the memory clear's outcome. It holds no audio or credentials, skips a last line cut
  short (even inside a character), starts the next record on a line of its own after one, and goes to the
  Trash with the meeting.
- Memory clear (ADR-0004, ADR-0007): once per meeting, after its last possible send, when a segment was sent
  and no clear outcome is recorded, Hex posts to `…/dropline-private/memory/clear` beside the token
  endpoint with the saved bearer. A token endpoint that doesn't end in `/dropline-private/token` is skipped.
  `cleared: true` is recorded as `cleared`, `cleared: false` as `not_cleared`, and a 403, a 429, or
  any other failure as `failed` with its HTTP status or failure reason; the answer's other content isn't
  kept. When the final pass ends with a request still in flight, the clear waits for it (at most 65 s) on its
  own thread. When Hex is quitting, the clear runs at once (at most 10 s); if a request was still in flight,
  its outcome isn't recorded. At launch, Hex clears once for each meeting that sent audio and has no clear
  outcome, such as one Hex quit while its clear waited, or one waiting for a final pass that doesn't run
  while Meetings is off or the model is missing. These meetings are found before retention moves expired
  meetings to the Trash, so one that moves still gets its clear. The launch clear and a final pass check for
  a recorded clear under one lock, so they never both clear one meeting.
- Quit and the next launch: quitting while a meeting records stops its sends. The next launch finishes the
  meeting from its WAV files as before; the final pass reads the file, reuses the answered segments, sends
  no audio, and runs the memory clear if it never ran. A meeting dropped without its final pass stops
  sending and clears once its request in flight is over. Transcribing a Dropline meeting again reuses its
  answered segments the same way and sends no audio. Imported meetings and meetings recorded without
  Dropline have no file and stay local.

## Vocabulary

### Add a word on the iPhone

```text
hex-dictation://vocabulary/add?term=<term>
```

- Adds the term to the custom vocabulary list (`CustomVocabularySettings`, in the App Group
  `KeyboardBridge.appGroup` that the app and the keyboard share): the list under Experiments ›
  Custom vocabulary, which dictation spells while that experiment is on.
- Uses the list editor's checks: at most 64 characters, at least two letters or digits, no
  duplicate spelling (case, spaces, and punctuation ignored), at most 100 terms.
- Shows an alert over whatever is on screen: "Added to Vocabulary", "Already in the list",
  "Too long", "Needs at least two letters or digits", "Up to 100 terms", or "No word in the
  link". The iPhone list has no "sounds like" spellings, so `sounds_like` is ignored.
- Query values are percent-decoded; `+` stays a plus (`term=C++`), so encode spaces as `%20`.

Shortcuts app on the iPhone:

1. New shortcut: **Ask for Input** (Text, prompt "Word"), then **URL Encode** (input: Provided Input).
2. **Text**: `hex-dictation://vocabulary/add?term=` followed by **URL Encoded Text**.
3. **Open URLs** with that Text.
4. Run it from the Home Screen, the Action button, or Settings › Accessibility › Touch › Back Tap.

### Add a word on the Mac

The Mac needs no fork code: a Shortcuts quick action runs `hex vocabulary add`, which edits the
vocabulary through the running Hex as Settings does (64 characters per term, 500 terms).

1. In Shortcuts › Settings › Advanced, turn on **Allow Running Scripts**.
2. Create a shortcut named "Add to Hex Vocabulary". In its details (ⓘ), turn on **Use as Quick
   Action** with **Services Menu**, set it to receive **Text**, and set **If there's no input** to
   **Ask For Text**, so the key also works with nothing selected.
3. Add **Run Shell Script**: shell `zsh`, **Pass Input** as arguments, script:

   ```sh
   "/Applications/Hex Fork.app/Contents/MacOS/hex" vocabulary add "$1" 2>&1 || true
   ```

4. Add **Show Notification** with the **Shell Script Result**. It shows `Added “X”`,
   `“X” is already in the vocabulary`, or the reason the term was refused.
5. In the shortcut's details choose **Add Keyboard Shortcut** (or System Settings › Keyboard ›
   Keyboard Shortcuts… › Services › Text), then select a word anywhere and press it.

Hex must be running; otherwise the notification says so.

### Nightly vocabulary upkeep

Transcription reads only the front of the vocabulary: Whisper, Qwen3-ASR, and QwenCleo the first terms that
fit 500 characters (one shared budget since v3.9.0), a Kiita import 400 (`src/fork/kiita.rs`), Parakeet the first 128 terms unless `vocabulary_boost` is `off`
(`src/dictation/vocabulary.rs`). The rest still serves rewriting and search. The 22:00 automation
runs `fork/vocabulary.py` from `~/.hex-fork/repo` before `fork/daily.sh` to keep the most used terms in front
and to add new ones; `fork/daily.sh` then copies the result to the iPhone (see "The Mac's vocabulary on
the iPhone"):

```text
fork/vocabulary.py init --import-log LOG          once: record which terms were imported
fork/vocabulary.py dictations                     the dictations since the last apply, printed
fork/vocabulary.py plan [--add FILE] [--exclude-app APP ...]   tonight's changes, printed
fork/vocabulary.py apply [--add FILE] [--exclude-app APP ...]  back up, change, verify, record
```

The automation's agent reads the dictations, picks up to 5 names, products, technical terms, or
misheard spellings that recur, and passes them as `--add` (`{"add": [{"term", "sounds_like"}]}`).
`apply` then ranks the vocabulary:

1. Pinned terms (`~/.hex-fork/state/vocab/pinned.json`, empty until Derek adds some).
2. Uses in the last 30 days of History's final text (`hex history --since 30d`), most first, matched
   in any case, as whole words for Latin terms and as substrings otherwise. Equal counts go terms the
   script added in the last 30 days (up to 200 characters of the front), then Derek's own terms,
   then imported terms and older script terms, each group in its current order.

The front takes ranked terms while they fit (128 terms, or the characters left, passing over a term
too long for what is left), so the model reads exactly the planned terms. `hex vocabulary add`
appends, so `apply` moves the fewest terms to the end (`remove`, then `add` with the same
spellings) that leave the planned front first; terms inside the front keep their order. It writes
only when the front changes or a term is added or removed, copies `settings.json` to
`~/.hex-fork/backup/vocab/` first, and afterwards checks that every term and spelling is unchanged
and the front matches the plan; otherwise it stops and names the backup, keeps the terms it already
added as its own, and leaves the analyzed window for the next night. A model that reads no
vocabulary (or Parakeet with `vocabulary_boost` off) gets no reordering. Hex 3.5.0 retired Labs › Vocabulary
biasing (anomalyco/hex#1922), so the script reads `vocabulary_boost` and prints it as `vocabulary_boost`
beside `biasing`; a Hex without that setting prints `null` and is planned as Hex's default, `normal`.

Terms Derek added or imported are never removed and get no new spellings. A term the script added is
removed after 90 days without a use or a new spelling. `~/.hex-fork/state/vocab/` holds `own.json` (the script's terms with
their added and last-seen dates, and the end of the last analyzed window), `pinned.json`,
`imported.json`, and `last-plan.json`; no dictation text is stored.

`HEX_FORK_HOME`, `HEX_FORK_HEX` (the `hex` binary), and `HEX_APPLICATION_SUPPORT_DIR` override the defaults,
which is how the script is tried against Hex Test. The default CLI is
`/Applications/Hex Fork.app/Contents/MacOS/hex`. Nightly runs use
`--exclude-app Hex --exclude-app "Hex Fork"` with `plan` and `apply` to leave practice dictations from
either app out of the counts. The filter is a case-insensitive exact match on History's application
name. No app is excluded unless named. Reports list the full filter in `usage.excluded_apps`;
`usage.excluded_app` is the sole name when exactly one is supplied, and `null` otherwise.

## Screen text

While a dictation records, the Mac app reads the front window's text with Vision and passes the lines to
that dictation's transformations as `context.screenLines`, top to bottom and each row left to right. It
does what Derek's `hex-screen-ocr` LaunchAgent did from another process through
`~/.local/share/hex-lab/screen.json`, for his `jev` transformation
(`fork/docs/adr/0006-screen-ocr-fork-module.md`).

- Only while Output's 讀取螢幕文字 switch is on (see "Output switches") and some mode uses a script
  transformation, the condition under which Hex reads the window title. A capture reads once: when it becomes real (held past the hold threshold, a control start, or a
  released microphone opening), or, for a short tap, when it finishes. A discarded or cancelled press and
  a raw dictation read nothing.
- The window is the frontmost on-screen one at layer 0, wider and taller than 50 points, that no Hex
  build (`anomaly.hex`, `anomaly.hex.*`) owns, chosen as the read starts. Only that window is captured
  (ScreenCaptureKit, at most 2800 px on its longer side, without the cursor); if it has closed by then,
  nothing is read and no other window is captured. Vision reads it with `.accurate`, `en-US`, and no
  language correction. Lines whose centers are closer than half a line's height form one row.
- Before every read Hex checks Screen Recording with `CGPreflightScreenCaptureAccess`. It never asks:
  without the permission nothing is listed or captured, and dictation works as before. macOS keeps a
  process's first answer, so Hex starts reading only after it is reopened once Screen Recording is allowed.
- The read belongs to the snapshot its capture finished with, so two overlapping dictations each get
  their own. A transformation chain waits up to 500 ms for it, as `screen.ts` did. A late, failed, or
  unpermitted read leaves `screenLines` out, and a late one is stopped. At most 400 lines and 32 KiB pass.
- Every custom transformation in the chain sees the same `screenLines`, as with `windowTitle`. Hex keeps
  the lines in memory only and logs counts and durations (`fork screen text: …`), never text.
- When the listener starts with a script transformation set up and Screen Recording allowed, Vision loads
  on a background thread; the helper once saw 43 s for a first read after a restart. The model then stays
  in Hex's memory.
- Screen text never reaches speech recognition or Dropline. Dropline's prompt is Hex's vocabulary
  (`vocabulary::terms()`), which the read never touches. Upstream's Words on screen (Labs, from v3.5.0)
  keeps its terms in a per-capture slot that `vocabulary::for_capture` sets around the local model's run,
  so they stay out of `vocabulary::terms()` and out of Dropline's prompt too.

## Output switches

The Mac app's Output pane ends its Global steps with a 轉換選項 section (`src/rune_ui/fork_output.rs`), below
Every dictation, holding two switches:

- 讀取螢幕文字 turns screen text off and on. It is saved as `{"enabled": false}` in `fork/screen-text.json`
  in the data folder's owner-only `fork` folder (`HEX_APPLICATION_SUPPORT_DIR` moves it with the data
  folder), not in `settings.json`, so it stays out of the upstream settings and Derek's dotfiles. A missing
  or unreadable file reads as on, which is how screen text behaved before the switch. While it is off, no
  capture reads the screen, the listener doesn't load Vision, and `screenLines` is left out of every
  transformation. Turning it on loads Vision right away (when a script transformation is set up and Screen
  Recording is allowed); turning it off doesn't unload a model Vision already holds. The switch takes
  effect from the next dictation. It has no `hex settings` key: the registry only addresses
  `settings.json`, so a key would mean a new upstream `AppSettings` field.
- 使用 Jev is on while the Global mode's `transformations` contain `jev`. Turning it on puts `jev` right
  after `traditional-chinese`, else right before `cjk-spacing`, else last; turning it off removes `jev`
  and leaves every other step in its order. It saves `settings.json` the way the window saves any setting,
  and `hex settings set dictation_processing.default_mode '<json>'` changes the same list from the CLI.
  When `hex.config.ts` doesn't register `jev`, the switch shows the list's state, disabled, with
  `hex.config.ts 沒有註冊 jev`.

Both hooks are macOS-only, so Linux and Windows build the Output pane unchanged and the goldens (rendered
on Linux) don't change.

## Jev key

On the Mac, a key pressed while a dictation records turns Derek's `jev` transformation on or off for that
dictation only (`src/fork/jev_key.rs`), as Derek Voice Local's 整理模型 key does for its cleanup model.

- The key is J until Output's 轉換選項 records another in 錄音中切換 Jev, with General's recorder face. It
  is saved as `{"binding": …}` in `fork/jev-key.json` in the data folder's owner-only `fork` folder, not in
  `settings.json`, and a missing or unreadable file reads as J. Recording suspends Hex's shortcuts; Esc
  stops it, and so do 10 seconds without a key, leaving Output, hiding the window, or another recorder.
  The recorder refuses modifiers pressed and released without a key (請按一個按鍵), Escape with modifiers
  (Esc 用來取消聽寫), and a key any Hex shortcut uses, alone or with a dictation shortcut's modifiers held
  (Hex 的快捷鍵已使用這個鍵): with Option held to dictate and ⌥T bound to another dictation row, T is
  refused. Each dictation checks the saved key against the shortcuts again, so a key a shortcut took
  later stays off. A new key takes effect from the next dictation.
- Each dictation starts from Output's 使用 Jev: on while Global's steps contain `jev`. Every press flips it,
  as often as wanted; holding the key flips once. Only when the choice at the end differs from 使用 Jev
  does it change anything: that job's profiles get `jev` placed as 使用 Jev places it (after
  `traditional-chinese`, else before `cjk-spacing`, else last) in every mode, or taken out of every
  mode. Nothing is saved, and meetings, Annotate, and the local API never see the choice.
- The key belongs to Hex only while a shortcut dictation owns its press: a Hold press held past the hold
  threshold (when Hold takes Escape), or a hands-free capture (double-tap lock, Toggle after its release,
  Caps Lock, `hex dictation start`). Earlier, Option-J may still be the app's ∆ and is left alone, so it
  still discards the capture as a chord. Hex takes the press, its repeats, and its release before the app
  in front and the shortcut machines see them, because a held modifier-only shortcut plus any other key
  is a chord that throws the dictation away; the HID tap reports no chord for it either. In a Hold
  dictation the key matches with the shortcut's modifiers held (⌥J while holding Option) or alone.
  Dictate without processing and programmatic dictations don't take the key.
- `hex.config.ts` must register `jev` (`personal-commands.json`): otherwise the key does nothing and no
  red wave shows. Each dictation reads the key, the registration, and Global's steps on a thread of its
  own, so the listener never waits on a file.
- While the dictation runs Jev, the HUD draws its waveform red `#FF453A` (macOS's dark system red;
  `src/fork/jev_hud.wgsl`) instead of the pearl white (recording) or agent blue (processing), from the
  start of the recording through processing, until the next capture starts or this one is cancelled. The plate is dark in either
  appearance, so the red is the same in both. It covers the Dot scope's dots and the glow behind them,
  in the plate and in the notch island; a failed capture keeps its coral, and the plate, Live text, Labs'
  notch indicator (the ears), the classic indicator, and a field drawn in another surface keep their
  colours. Nothing moves, so reduced motion changes nothing.
- The choice reaches processing through the clip's `submitted_at`, the job's `timings.total_started`; at
  most 16 submitted choices wait for their jobs.

## Continued dictations in History

Upstream joins back-to-back dictations into one sentence when nothing happened between them: no typing,
clicking, or focus change (`src/continuation.rs`). The second paste gets a leading space and the
capitalization the first one's end calls for. Upstream's History still records each dictation on its own,
so a sentence spoken in two holds of the shortcut became two entries. On the Mac, History keeps it as one
(`src/fork/history_continued.rs`):

- The paster reports every paste that landed and whether it joined the paste before it. A dictation
  whose paste joined, and came right after the paste of the dictation that made the newest entry, is added
  to that entry. Any other paste in between (Paste Last, the recent-dictations picker), an Annotate paste, a
  dictation that only copied or printed, a dictation whose paste failed (upstream keeps it in History), or a
  History record that failed starts a new entry. The dictation after a failed paste is a new entry too,
  even when its paste joins in the app: the failed dictation's entry is the newest one by then.
- Only a Dictation or Raw entry of the same kind is continued, never a Send, a cancelled entry, or one
  transcribed again (it has versions).
- The entry keeps its id, time, application, model, and processing. Its raw and final texts are joined the
  way the paste joined them, and its audio, inference, and total times add up.
- With Labs › Keep recordings on, the new audio is appended to the entry's WAV (written next to it as
  `history-audio/18446744073709551615.wav`, merged, and removed), so Transcribe again hears the whole
  sentence. When the entry has no audio, or the new part has none, the entry keeps none.
- With Labs › Dictation stats on, the day's rollup gets the new words and audio without counting another
  dictation.
- History saves on its worker thread. A continued dictation waits for History's I/O lane, writes what the
  worker still has queued (the entry's audio and its rollup count), and then changes the WAV and the
  rollup, so it never reads a WAV the worker hasn't written and no worker save runs at the same time.
- Paste Last still pastes the newest dictation's own text, as upstream does.

## Live text wraps (macOS)

Upstream's live text plate (Labs › Live text) shows one line and cuts the start of a long dictation to
"…". On the Mac the plate wraps instead (`src/rune_ui/fork_live_text.rs`, hooked from `live_text.rs`):

- The words are one paragraph of up to 6 lines. The stable words use the text color and the tentative
  words, still being recognized, the faint one. Past 6 lines the oldest lines are cut off at the top, so
  the newest words stay at the bottom and "…" never shows. Qwen-Audio 3.1 streaming and the local models
  take the same path.
- The plate is 32 pt tall for one line, as upstream's, and grows by 20 pt a line up to 132 pt. The overlay
  is 560 × 144 pt. The plate starts at the HUD and grows away from it: down when the HUD is at the top of
  the screen (`Spot::Global { below: true }`, or `Spot::Edge` at the top), up when it is at the bottom.
- A local model's tentative words are appended as decoded (its spacing, punctuation and word pieces are kept).
  While Qwen-Audio 3.1 streaming is selected (`fork::dropline::cloud()`), the settled sentences and the
  current one, which has no leading space, are joined with the transcript's spacing.
- Failure notices and the cancel confirmation stay on one line beside the HUD.
- There is no setting: Labs › Live text on means wrapped. Windows and Linux keep upstream's one line.
- No golden scene draws the plate, so the goldens are unchanged.

## Daily pipeline

`fork/daily.sh` runs on Derek's Mac from its own clone, `~/.hex-fork/repo` (created on the first run).
A Capy automation runs `~/.hex-fork/repo/fork/daily.sh` every day at 22:00 Asia/Taipei.

1. Sync: fetch `origin/stable` and upstream's `v*` tags, then find the newest `vX.Y.Z` tag whose GitHub
   release is neither a draft nor a prerelease. When `stable` doesn't contain it, `git merge <tag>`.
2. iOS sync: fetch `origin/ios-stable` and upstream's `ios-beta-appstore-*` tags, then take the newest
   `ios-beta-appstore-X.Y.Z` by version. When `ios-stable` doesn't contain it, merge it in
   `~/.hex-fork/ios-src` against the App Store tag `ios-stable` last merged, or against git's merge base when the new tag descends
   from that tag, as it does since `ios-beta-appstore-1.0.6` (see "Merge conflicts").
3. Decide: the Mac app is up to date only when the signed bundle and `state/mac-identity` identify
   `io.veraze.hex.mac`, and both the bundle's commit and `state/mac-installed` match the candidate
   (the merge, or `origin/stable`). The iPhone still checks its candidate against `state/ios-installed`.
   These receipts are under `~/.hex-fork/`.
4. Build the Mac app from `stable` and the iPhone app from `ios-stable`. Each merge is pushed only after
   its own app builds. In the staging worktree, `fork/lib/ios.sh` also rewrites the app and keyboard
   bundle IDs that `scripts/audit-ios-privacy.py` checks in the Release build.
5. Push the merges: `stable`'s to `origin/stable` (if the branch refuses direct pushes, through a pull
   request merged with `gh pr merge --match-head-commit`), `ios-stable`'s directly to
   `origin/ios-stable`.
6. Install on the Mac and on the iPhone, and record each installed commit.
7. iPhone vocabulary: copy the Mac's vocabulary into the iPhone app's App Group when it changed (see
   "The Mac's vocabulary on the iPhone").

The two branches don't wait for each other: a conflict or a failed build on one side stops only that
side, and the run's exit code is the first failure in this order: `stable`'s sync, `ios-stable`'s sync,
the Mac, the iPhone, the vocabulary copy. An unrecognized Mac installation stops the run rather than
letting nightly continue with an unknown app, and a Mac identity or install error skips the vocabulary
copy. `state/last-run.json` has each side's status (`sync` and
`mac` for `stable`, `ios_sync` and `ios` for `ios-stable`) and `ios_vocabulary`.

Each run writes `~/.hex-fork/logs/<run>.log` (`latest.log` points to the newest) with `-mac-build`,
`-ios-build`, `-ios-install`, and `-ios-vocabulary` logs beside it, and summarizes itself in
`~/.hex-fork/state/last-run.json`.

```text
fork/daily.sh [--continue] [--continue-ios] [--allow-identity-change] [--no-push] [--force]
fork/daily.sh --install-mac-current --allow-identity-change

--continue               finish a merge whose conflicts were resolved and committed in the clone
--continue-ios           finish an ios-stable merge whose conflicts were resolved and added in ios-src
--install-mac-current    install the clean origin/stable checkout on the Mac only; no merge, push or iOS work
--allow-identity-change  replace a known fork app with a new identity, only with Derek present
--no-push                merge and build only; push and install nothing
--force                  build and install even when the installed commits match, and copy the vocabulary
```

| Exit | Meaning |
| --- | --- |
| 0 | Every step succeeded or had nothing to do |
| 2 | Setup problem: a missing tool, a failed fetch or release lookup, a dirty clone, another run in progress |
| 10 | The iPhone isn't reachable; its install or vocabulary copy is skipped and retried next run |
| 20 | Merge conflict on `stable`; the merge stays in progress in the clone |
| 21 | The `stable` merge doesn't build; it is not pushed, and the Mac isn't installed |
| 22 | Pushing the `stable` merge failed |
| 23 | Merge conflict on `ios-stable`; the merge stays in progress in `~/.hex-fork/ios-src` |
| 24 | The `ios-stable` merge doesn't build; it is not pushed, and the iPhone isn't installed |
| 25 | Pushing the `ios-stable` merge failed |
| 30, 31 | The Mac or iPhone build failed |
| 40 | Hex stayed busy (recording, transcribing, or a meeting); the Mac install waits for the next run |
| 41 | The old `Hex.app` still needs to be replaced or the new fork has a different signing requirement. Use the manual command only after Derek confirms the source and is present to grant permissions. |
| 42 | The Mac install failed or stopped at an unrecognized app, conflicting paths, or an unfinished install. Preserve the files and backups; do not delete them to retry. |
| 43 | The iPhone install failed |
| 44 | Reading the Mac's vocabulary or copying it to the iPhone failed |

### Merge conflicts

On exit 20 the merge stays in progress in `~/.hex-fork/repo`. Resolve each file by taking upstream's
version and re-applying only the fork hooks listed under "Upstream files the fork changes". Commit,
then run `fork/daily.sh --continue`, which builds both apps, pushes, and installs. When the right
resolution isn't clear, run `git -C ~/.hex-fork/repo merge --abort` and report the conflict; the next
run aborts any merge still in progress and tries again.

On exit 23 the `ios-stable` merge stays in `~/.hex-fork/ios-src`. App Store tags before 1.0.6 are release trees beside
upstream's `dev`, so unless the new tag descends from the App Store tag `ios-stable` last merged (1.0.6 and later
do, and `ios-stable` may hold dev beta tags past it), the script merges against that tag rather than
git's merge base: it applies the fork's changes (`ios-stable` against that tag) to the new tag, and only
those changes can conflict. `HEAD` there is the new tag; resolve each file by taking upstream's version
and re-applying only the hooks in `ios-stable`'s `FORK.md`, `git add` it (don't commit), then run
`fork/daily.sh --continue-ios`, which commits the merge with `ios-stable` and the tag as parents, builds,
pushes, and installs. When the right resolution isn't clear, run
`git -C ~/.hex-fork/ios-src cherry-pick --abort` and report the conflict; the next run drops any merge
still in progress and tries again.

## Mac app

The fork installs as `/Applications/Hex Fork.app` with bundle and signing ID `io.veraze.hex.mac`.
Use `"/Applications/Hex Fork.app/Contents/MacOS/hex"` for CLI commands. The executable is still
`hex`, the link scheme is still `hex://`, and existing `.hexannotation` documents keep their type.
Settings, History, models, and control discovery still use `~/Library/Application Support/hex`;
transforms still use `~/.config/hex`, and managed preferences still use the `anomaly.hex` domain.

`fork/lib/mac.sh` passes a rewritten copy of the helper plist and `HEX_FORK_MAC_BUNDLE_ID` to
upstream's `scripts/build-app.sh` with `HEX_RELEASE_UNSIGNED=1`, `HEX_BUILD_CHANNEL=stable`, and the
release tag's `HEX_VERSION`. It renames and rewrites only the built bundle. The main app and
`scrawl-helper` are signed under the fork's IDs with an Apple Development certificate from team
`67A6AV33K9`. The installer rejects ad-hoc signatures. The microphone driver keeps its original
ID and still requires Anomaly's signature to pass the system driver installation check. The
separate HEX Service and the official release artifacts are unchanged.

`HexForkCommit` identifies the built revision. Both the compiled identity and the bundle's
`LSEnvironment.HEX_DISABLE_UPDATES=1` turn updates off; `hex status --json` reports
`"update": "unavailable"`. The clone builds in its own `target/` with stable Rust from
`~/.hex-fork/rustup`. The screen text bridge in `src/fork/screen_text.swift` excludes its running
bundle's ID and its Scrawl helper in addition to its previous exclusions.

### First replacement

Before merging the identity change, pause nightly and wait for any run to finish. Once merged,
confirm the dedicated clone has no pending merge or changes, and bring it to the approved
`origin/stable` commit. Run this command only with Derek present and after he approves the change:

```sh
~/.hex-fork/repo/fork/daily.sh --install-mac-current --allow-identity-change
```

The command checks the clean checkout against `origin/stable`, uses the latest release tag it
contains, and builds and installs only the Mac app. It doesn't merge, push, or run any iPhone
steps. It cannot be combined with `--continue`, `--continue-ios`, `--no-push`, or `--force`.

The installer validates a staged copy before touching the old app. It checks the control service's
PID against the actual executable and waits for meetings, dictation, and pending jobs to finish
(`HEX_FORK_IDLE_WAIT`, 600 seconds by default). A disabled listener cannot confirm an empty
dictation queue, so the installer does not quit the app in that state. It records the old Login Items status, disables
the old registration if needed, then requests a normal quit. It moves the old bundle to
`~/.hex-fork/backup/mac-<run>/Hex.app.backup` on the same filesystem, then renames the staged app
into place. The new app handles its own login registration. If it needs approval, approve it in
**System Settings → General → Login Items**. If the old app was closed, the new one quits after
verification. Install receipts are written only after verification succeeds.

The installer never resets privacy permissions. Grant Hex Fork microphone, accessibility, input
monitoring, and screen recording access where needed. The old permissions stay in place for a
rollback. Dropline keeps its existing Keychain entry; if macOS won't authorize the new app to read
it, re-enter the bearer in Dropline settings. If the entry also refuses updates, inspect its
permissions in Keychain Access; the installer does not delete or modify it. Review and reapprove
any changed external transforms in Output.

### Nightly updates and recovery

Once the cutover and active external CLI paths are verified, update the nightly prompt and resume
the schedule. Do not add `--allow-identity-change` to nightly. An update with the same designated
requirement leaves login registration and privacy permissions alone and relaunches the app only
if it was running.

If an install fails, the installer tries to restore the old files and app state. The run's private
backup directory retains its phase log even after a successful restore. If the installer can't
safely restore, `state/mac-installing` points to the backup and staging directory and blocks the
next run. Preserve both install paths and the backup while inspecting the record. macOS may ask
for login approval again after a restore.

## iPhone app

- Built from `ios-stable` in a staging worktree, `~/.hex-fork/ios-src`, so the repo is never rewritten. The
  script reads the app's bundle ID from `ios/project.yml` (`anomaly.hex.mobile` since the App Store
  releases) and replaces it under `ios/` (Swift, entitlements, `project.yml`) with `io.veraze.hex.mobile`,
  which moves the keyboard and widget extensions, the App Group, and any keychain group with it.
  `ios/project.fork.yml` includes `project.yml` and sets team 67A6AV33K9 and the names "Hex Fork" and
  "Hex Fork Keyboard". As upstream's App Store build does, the version is the tag's (`1.0.4` for
  `ios-beta-appstore-1.0.4`).
- The build is checked before it installs: the app's ID and team, the `group.io.veraze.hex.mobile`
  entitlement on the app and the keyboard, and every extension's ID under `io.veraze.hex.mobile`.
- `xcodebuild -allowProvisioningUpdates` builds Release with the team's profiles for `io.veraze.hex.mobile`,
  and `xcrun devicectl device install app` installs it on Derek888 over Wi-Fi.
- The iPhone app has no in-app updater.

## The Mac's vocabulary on the iPhone

One way, Mac to iPhone, each run after the installs:

1. Read the Mac's vocabulary in its order (`hex vocabulary list --json`, from the running Hex) into
   `~/.hex-fork/state/ios-vocabulary/next/fork-mac-vocabulary.json` as `{"terms": [...]}`. When Hex
   isn't running, the step is skipped (`skipped-hex-not-running`) and the next run copies.
2. When the terms differ from the last copy (`~/.hex-fork/state/ios-vocabulary/fork-mac-vocabulary.json`),
   the iPhone app was installed in this run, or `--force` is given, copy the file to
   `Library/fork-mac-vocabulary.json` in the App Group `group.io.veraze.hex.mobile` with
   `xcrun devicectl device copy to --domain-type appGroupDataContainer`. devicectl can't write to the
   container's root (CoreDeviceError 7000), so the file goes under `Library/`.
   The iPhone app folds it into its list as `ios-stable`'s `FORK.md` describes, the next time the keyboard
   or Hex comes on screen, without Derek opening Hex.
3. `--no-push` reads and compares only (`changed` or `up-to-date`).

The file holds names and email addresses, so it is written owner-only under `~/.hex-fork/state/` and never
inside a repository or a build. Copying rather than building it into the app means a changed vocabulary
needs no rebuild or reinstall, which would close the keyboard and Hex on the iPhone each night. The nightly
vocabulary upkeep (`fork/vocabulary.py apply`) should run before `daily.sh`, so the iPhone gets the
same night's order.

Environment overrides: `HEX_FORK_HOME`, `HEX_FORK_BRANCH`, `HEX_FORK_IOS_BRANCH`, `HEX_FORK_REPO`, `HEX_FORK_UPSTREAM_REPO`, `HEX_FORK_TEAM_ID` (iPhone signing), `HEX_FORK_IPHONE`, `HEX_FORK_IOS_BUNDLE_PREFIX`, `HEX_FORK_IOS_APP_NAME`, `HEX_FORK_IDLE_WAIT`, `HEX_FORK_HEX` (the `hex` command the vocabulary is read with).
