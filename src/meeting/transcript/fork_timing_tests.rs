use super::*;

fn finalize(
    answer: &str,
    words: &[(i64, i64, &str)],
) -> (Vec<TranscriptEntry>, Vec<Vec<WordTiming>>) {
    use crate::fork::dropline::meeting::tests::scratch;
    use serde_json::json;

    let directory = scratch("timed");
    let mut manifest = super::super::fork_tests::manifest("qa-dropline-timed");
    let origin_ms = 10_000;
    manifest.system.first_arrival_us = Some(origin_ms * 1_000);
    let sidecar = [
        json!({ "event": "start", "provider": "dropline-private" }),
        json!({
            "event": "segment",
            "track": "system",
            "seq": 1,
            "start": 0,
            "end": 2 * RATE,
            "state": "done",
            "sent": true,
            "text": answer,
        }),
        json!({ "event": "clear", "result": "cleared" }),
    ];
    let mut file = File::create(directory.join("fork-dropline.ndjson")).unwrap();
    for line in sidecar {
        writeln!(file, "{line}").unwrap();
    }
    drop(file);

    let mut system = TrackTranscript::new(MeetingSource::System, origin_ms);
    system.accept(
        &Chunk {
            start: 0,
            overlap: 0,
            tail: 0,
            samples: vec![0.0; 2 * RATE],
        },
        Transcript {
            words: words
                .iter()
                .map(|&(start_ms, end_ms, text)| TranscriptSegment {
                    start_ms,
                    end_ms,
                    text: text.into(),
                })
                .collect(),
            ..Transcript::default()
        },
    );
    let microphone = TrackTranscript::new(MeetingSource::Microphone, origin_ms);
    let selection = TranscriptionSelection::default();
    let rolling = RollingOutcome {
        tracks: [Some(system), Some(microphone)],
        envelope: EchoEnvelope::default(),
        model: ChunkModel::new(selection.clone()),
    };
    let transcript = transcribe_timed(&directory, &manifest, &selection, Some(rolling)).unwrap();
    assert_eq!(transcript.echo_suppressed, 0);
    fs::remove_dir_all(directory).unwrap();
    (transcript.entries, transcript.words)
}

fn word(start_ms: u64, end_ms: u64, text: &str) -> WordTiming {
    WordTiming {
        start_ms,
        end_ms,
        text: text.into(),
    }
}

#[test]
fn dropline_unchanged_row_keeps_every_native_word_timing() {
    let (entries, timings) = finalize(
        "qa exact timing.",
        &[(100, 160, "qa"), (195, 270, "exact"), (490, 660, "timing.")],
    );
    assert_eq!(
        entries,
        [TranscriptEntry::new(
            MeetingSource::System,
            100,
            660,
            "qa exact timing."
        )]
    );
    assert_eq!(
        timings,
        [vec![
            word(100, 160, "qa"),
            word(195, 270, "exact"),
            word(490, 660, "timing.")
        ]]
    );
}

#[test]
fn dropline_rewritten_row_clears_native_word_timings() {
    let (entries, timings) = finalize(
        "qa corrected timing.",
        &[
            (100, 160, "qa"),
            (195, 270, "borrowed"),
            (490, 660, "timing."),
        ],
    );
    assert_eq!(
        entries,
        [TranscriptEntry::new(
            MeetingSource::System,
            100,
            660,
            "qa corrected timing."
        )]
    );
    assert_eq!(timings.len(), 1);
    assert!(timings[0].is_empty());
}

#[test]
fn dropline_deleted_row_removes_its_word_timings_without_shifting_neighbours() {
    let (entries, timings) = finalize(
        "qa we keep this. We still keep that.",
        &[
            (100, 160, "qa"),
            (195, 270, "we"),
            (285, 470, "keep"),
            (480, 660, "this."),
            (1_150, 1_900, "xyz."),
            (1_150, 1_250, "We"),
            (1_270, 1_430, "still"),
            (1_460, 1_580, "keep"),
            (1_600, 1_900, "that."),
        ],
    );
    assert_eq!(
        entries,
        [
            TranscriptEntry::new(MeetingSource::System, 100, 660, "qa we keep this."),
            TranscriptEntry::new(MeetingSource::System, 1_150, 1_900, "We still keep that."),
        ]
    );
    assert_eq!(
        timings,
        [
            vec![
                word(100, 160, "qa"),
                word(195, 270, "we"),
                word(285, 470, "keep"),
                word(480, 660, "this.")
            ],
            vec![
                word(1_150, 1_250, "We"),
                word(1_270, 1_430, "still"),
                word(1_460, 1_580, "keep"),
                word(1_600, 1_900, "that.")
            ],
        ]
    );
}
