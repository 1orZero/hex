//! With a cloud service selected, macOS hotkey dictation opens no local
//! stream and sends no live transcription requests; the service transcribes
//! the recording after capture ends. With Qwen-Audio 3.1 streaming selected,
//! the recording's audio goes to `qwen3::live` as it is made, and its words
//! reach `report_live_text` like a local stream's: the HUD shows them when
//! Labs › Live text is on, and Stop phrase reads them.

use rubato::{Fft, Resampler};

use super::{DictationCapture, Recording};
use crate::fork::dropline::Cloud;
use crate::fork::qwen3::Model;

impl DictationCapture {
    pub(super) fn fork_dropline_live(&mut self) -> bool {
        let Some(cloud) = crate::fork::dropline::cloud() else {
            return false;
        };
        if cloud == Cloud::Qwen(Model::Stream)
            && let Some(recording) = &mut self.recording
        {
            stream(recording);
        }
        true
    }
}

/// Hands the streaming model the recording's audio it has not heard, the way
/// `Recording::feed_stream` hands a local stream its audio. Whether its words
/// show is decided once, when the session opens, as for a local stream.
fn stream(recording: &mut Recording) {
    let delay = recording.resampler.as_ref().map_or(0, Fft::output_delay);
    let recorded = &recording.samples[delay.min(recording.samples.len())..];
    let available = recording
        .feed_limit
        .map_or(recorded.len(), |limit| limit.min(recorded.len()));
    if crate::fork::qwen3::live::feed(recording.started_at.as_nanos(), &recorded[..available]) {
        recording.show_live_text =
            crate::labs::live_text() || crate::dictation::live_text::board_demanded();
    }
}

impl DictationCapture {
    /// The recording is cancelled: its streaming session ends with it.
    pub(super) fn fork_dropline_cancel(&mut self) {
        if let Some(recording) = &self.recording {
            crate::fork::qwen3::live::cancel(recording.started_at.as_nanos());
        }
    }

    /// The streaming model's newest words, which `report_live_text` shows and
    /// hands to Stop phrase the way it does a local stream's.
    pub(super) fn fork_dropline_partial(
        &mut self,
    ) -> Option<crate::transcription::engine::Partial> {
        let wanted = crate::labs::live_text()
            || crate::labs::stop_phrase()
            || crate::dictation::live_text::demanded();
        if !wanted || crate::fork::dropline::cloud() != Some(Cloud::Qwen(Model::Stream)) {
            return None;
        }
        let id = self.recording.as_ref()?.started_at.as_nanos();
        crate::fork::qwen3::live::partial(id)
    }
}

#[cfg(test)]
mod tests {
    use std::time::Duration;

    use super::DictationCapture;
    use crate::audio::CaptureInstant;
    use crate::dictation::Finish;
    use crate::transcription::engine::{Command, TranscriptionEngine};

    const SECOND: usize = 16_000;

    /// A hotkey capture past its hold threshold, holding `seconds` of audio.
    fn recording(seconds: usize) -> (DictationCapture, CaptureInstant) {
        let mut capture = DictationCapture::new(16_000);
        let start = CaptureInstant::from_nanos(1_000_000_000_000);
        capture.start(start);
        assert!(capture.become_intentional(start + super::super::MINIMUM_HOLD_DURATION));
        let mut through = start;
        more(&mut capture, &mut through, seconds);
        (capture, through)
    }

    fn more(capture: &mut DictationCapture, through: &mut CaptureInstant, seconds: usize) {
        for _ in 0..seconds * 10 {
            *through = *through + Duration::from_millis(100);
            capture.ingest(&[0.25; SECOND / 10], *through);
        }
    }

    /// Begin, feed, or finish commands the engine received.
    fn engine_work(commands: &std::sync::mpsc::Receiver<Command>) -> usize {
        commands
            .try_iter()
            .filter(|command| {
                matches!(
                    command,
                    Command::Begin { .. } | Command::Feed { .. } | Command::Finish { .. }
                )
            })
            .count()
    }

    #[test]
    fn while_the_stream_model_is_selected_the_capture_feeds_it_and_shows_its_words() {
        use crate::fork::qwen3::{self, Model, live::scripted};
        use crate::transcription::engine::Partial;

        let _serial = qwen3::live::serial_for_test();
        let started = r#"{"header":{"event":"task-started"}}"#;
        let heard = r#"{"header":{"event":"result-generated"},"payload":{"output":{"sentence":{"sentence_id":1,"text":"qa-软件","sentence_end":false}}}}"#;
        scripted::answer_with(&[started, heard]);
        qwen3::select_for_test(true);
        qwen3::use_model_for_test(Model::Stream);
        let _demand = crate::dictation::live_text::demand();
        let (engine, commands) = TranscriptionEngine::for_test();
        let (mut capture, mut through) = recording(1);
        let until = std::time::Instant::now() + Duration::from_secs(3);
        let mut reported = None;
        while reported.is_none() && std::time::Instant::now() < until {
            capture.begin_stream(&engine);
            more(&mut capture, &mut through, 1);
            reported = capture.report_live_text();
            std::thread::sleep(Duration::from_millis(20));
        }
        assert_eq!(
            reported,
            Some(Partial {
                stable: String::new(),
                tentative: "qa-軟件".into(),
            }),
            "report_live_text hands the words on, as Stop phrase reads them"
        );
        assert_eq!(
            crate::dictation::live_text::current(),
            Some(Partial {
                stable: String::new(),
                tentative: "qa-軟件".into(),
            })
        );
        assert_eq!(
            engine_work(&commands),
            0,
            "no local model ran while it recorded"
        );
        assert!(scripted::audio_bytes_sent() > 0);
        let Finish::Transcribe(clip) = capture.finish(through) else {
            panic!("expected a clip");
        };
        drop(clip);
        drop(capture);
        assert_eq!(crate::dictation::live_text::current(), None);
        qwen3::select_for_test(false);
        qwen3::use_model_for_test(Model::Qwen3);
        scripted::stop();
    }

    #[test]
    fn a_cancelled_recording_ends_its_streaming_session() {
        use crate::fork::qwen3::{self, Model, live::scripted};

        let _serial = qwen3::live::serial_for_test();
        let started = r#"{"header":{"event":"task-started"}}"#;
        let heard = r#"{"header":{"event":"result-generated"},"payload":{"output":{"sentence":{"sentence_id":1,"text":"qa-你好","sentence_end":false}}}}"#;
        scripted::answer_with(&[started, heard]);
        qwen3::select_for_test(true);
        qwen3::use_model_for_test(Model::Stream);
        let (engine, _commands) = TranscriptionEngine::for_test();
        let (mut capture, mut through) = recording(1);
        capture.begin_stream(&engine);
        more(&mut capture, &mut through, 1);
        let until = std::time::Instant::now() + Duration::from_secs(3);
        while scripted::audio_bytes_sent() == 0 && std::time::Instant::now() < until {
            std::thread::sleep(Duration::from_millis(20));
        }
        assert!(scripted::audio_bytes_sent() > 0);
        let id = capture.started_at().unwrap().as_nanos();
        assert!(
            !qwen3::live::feed(id, &[0.25; 160]),
            "the recording's session is open"
        );
        capture.cancel();
        assert!(
            qwen3::live::feed(id, &[0.25; 160]),
            "the cancel ended it: feeding opens a new one"
        );
        qwen3::select_for_test(false);
        qwen3::use_model_for_test(Model::Qwen3);
        scripted::stop();
    }

    #[test]
    fn the_stream_models_words_are_read_only_when_something_wants_them() {
        use crate::fork::qwen3::{self, Model, live::scripted};

        let _serial = qwen3::live::serial_for_test();
        let started = r#"{"header":{"event":"task-started"}}"#;
        let heard = r#"{"header":{"event":"result-generated"},"payload":{"output":{"sentence":{"sentence_id":1,"text":"qa-你好","sentence_end":false}}}}"#;
        scripted::answer_with(&[started, heard]);
        qwen3::select_for_test(true);
        qwen3::use_model_for_test(Model::Stream);
        let (engine, _commands) = TranscriptionEngine::for_test();
        let (mut capture, mut through) = recording(1);
        capture.begin_stream(&engine);
        let until = std::time::Instant::now() + Duration::from_millis(600);
        while std::time::Instant::now() < until {
            more(&mut capture, &mut through, 1);
            assert_eq!(capture.report_live_text(), None, "nothing asked for words");
            std::thread::sleep(Duration::from_millis(20));
        }
        let _demand = crate::dictation::live_text::demand();
        assert!(
            capture.report_live_text().is_some(),
            "the words wait to be read"
        );
        qwen3::select_for_test(false);
        qwen3::use_model_for_test(Model::Qwen3);
        scripted::stop();
    }

    #[test]
    fn while_dropline_is_selected_the_capture_opens_no_local_stream() {
        opens_no_local_stream_while_selected(crate::fork::dropline::select_for_test);
    }

    #[test]
    fn while_qwen3_is_selected_the_capture_opens_no_local_stream() {
        opens_no_local_stream_while_selected(crate::fork::qwen3::select_for_test);
    }

    fn opens_no_local_stream_while_selected(select_for_test: fn(bool)) {
        select_for_test(true);
        let (engine, commands) = TranscriptionEngine::for_test();
        let (mut capture, mut through) = recording(1);
        for _ in 0..5 {
            capture.begin_stream(&engine);
            more(&mut capture, &mut through, 1);
        }
        assert!(!capture.is_streaming());
        let Finish::Transcribe(mut clip) = capture.finish(through) else {
            panic!("expected a clip");
        };
        assert!(clip.take_stream().is_none());
        assert_eq!(
            engine_work(&commands),
            0,
            "no local model ran while it recorded"
        );
        select_for_test(false);
        let (mut capture, mut through) = recording(1);
        capture.begin_stream(&engine);
        more(&mut capture, &mut through, 1);
        assert!(
            capture.is_streaming(),
            "without a cloud service the capture streams as before"
        );
        assert!(engine_work(&commands) > 0);
    }
}
