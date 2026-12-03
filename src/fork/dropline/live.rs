//! With a cloud service (Dropline or Qwen3-ASR-Flash) selected, macOS hotkey
//! dictation opens no local stream, shows no live text, and sends no live
//! transcription requests. The service transcribes the full recording after
//! capture ends.

use super::DictationCapture;

impl DictationCapture {
    pub(super) fn fork_dropline_live(&mut self) -> bool {
        crate::fork::dropline::cloud_selected()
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
