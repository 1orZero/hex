//! The streaming model while a dictation records: the recording's audio goes
//! to DashScope as it arrives, and the text it hears can show in the HUD. When
//! the capture ends with the clip this session heard, the session finishes and
//! its text is the dictation's; otherwise the recording is sent whole on a new
//! connection.

use std::collections::VecDeque;
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{Duration, Instant};

use super::request::{self, Failure};
use super::run::{Open, Run};
use super::stream::{self, CHUNK_SAMPLES, RESEND_BYTES};
use super::{credentials, socket};
use crate::fork::dropline::audio;
use crate::transcription::engine::Partial;

/// The recording's first samples, kept to tell that the clip is the one a
/// session heard.
const HEAD_SAMPLES: usize = 16_000;
/// A session may have heard this much past the clip's end (0.5 s).
const OVERFEED: usize = 8_000;
/// A session that heard nothing for this long is not the clip's.
const HANDOFF_AGE: Duration = Duration::from_secs(5);
const HANDOFF_WAIT: Duration = Duration::from_secs(10);
const RESEND_KEPT_SECONDS: usize = 178;
/// Finished sessions kept for their dictation to collect.
const PARKED: usize = 4;

struct Session {
    id: u64,
    run: Run,
    fed: usize,
    head: Vec<f32>,
    last_fed: Instant,
}

static LIVE: Mutex<Option<Session>> = Mutex::new(None);
static PARKED_RUNS: Mutex<VecDeque<(Instant, Run)>> = Mutex::new(VecDeque::new());

fn live() -> MutexGuard<'static, Option<Session>> {
    LIVE.lock().unwrap_or_else(|error| error.into_inner())
}

fn parked() -> MutexGuard<'static, VecDeque<(Instant, Run)>> {
    PARKED_RUNS
        .lock()
        .unwrap_or_else(|error| error.into_inner())
}

/// A test's stand-in for [`open`].
#[cfg(test)]
type OpenFn = fn(&str) -> Open;

#[cfg(test)]
thread_local! {
    /// A host and key the live tests open sessions with, in place of the saved ones.
    static LIVE_CREDENTIALS_FOR_TEST: std::cell::RefCell<Option<(String, String)>> =
        const { std::cell::RefCell::new(None) };
    /// How the newest dictation of this test thread was answered.
    static PATH_FOR_TEST: std::cell::Cell<&'static str> = const { std::cell::Cell::new("") };
    pub(super) static OPEN_FOR_TEST: std::cell::Cell<Option<OpenFn>> =
        const { std::cell::Cell::new(None) };
}

/// The socket for a run of `format`; the words default to the dictionary.
fn open(format: &'static str, vocabulary: Option<Vec<String>>) -> Open {
    #[cfg(test)]
    if let Some(open) = OPEN_FOR_TEST.with(std::cell::Cell::get) {
        return open(format);
    }
    #[cfg(test)]
    let live_credentials = LIVE_CREDENTIALS_FOR_TEST.with(|cell| cell.borrow().clone());
    Box::new(move |task_id| {
        #[cfg(test)]
        let (host, key) = match live_credentials {
            Some(credentials) => credentials,
            None => credentials()?,
        };
        #[cfg(not(test))]
        let (host, key) = credentials()?;
        let vocabulary = vocabulary.unwrap_or_else(crate::dictation::vocabulary::terms);
        let settings = super::settings();
        let words = super::settings::words(&settings, &vocabulary);
        let hotwords = request::weighted_hotwords(&words, &settings.super_words());
        let frame = stream::run_task(task_id, format, hotwords.as_ref(), &settings);
        Ok((Arc::new(socket::connect(&host, &key)), frame))
    })
}

/// One capture chunk: `recorded` is the recording's 16 kHz audio so far, in
/// final-clip coordinates. True when the chunk opened the recording's session.
/// Never blocks on the network.
pub(crate) fn feed(id: u64, recorded: &[f32]) -> bool {
    let mut live = live();
    let opened = live.as_ref().is_none_or(|session| session.id != id);
    if opened {
        *live = Some(Session {
            id,
            run: Run::start(open("pcm", None)),
            fed: 0,
            head: Vec::new(),
            last_fed: Instant::now(),
        });
    }
    if let Some(session) = live.as_mut()
        && !session.run.failed()
        && recorded.len() >= session.fed + CHUNK_SAMPLES
    {
        let fresh = &recorded[session.fed..];
        session.run.send(stream::pcm16(fresh));
        let take = HEAD_SAMPLES
            .saturating_sub(session.head.len())
            .min(fresh.len());
        session.head.extend_from_slice(&fresh[..take]);
        session.fed = recorded.len();
        session.last_fed = Instant::now();
    }
    opened
}

/// The words recording `id`'s session has heard, when they changed since the
/// last read. A session another recording opened has none for this one.
pub(crate) fn partial(id: u64) -> Option<Partial> {
    live()
        .as_ref()
        .filter(|session| session.id == id)?
        .run
        .partial()
}

/// The capture ended with `clip`: the session that heard it finishes and waits
/// for `submitted`'s dictation; any other session is dropped.
pub(crate) fn finish(clip: &[f32], submitted: Instant) {
    let Some(session) = live().take() else {
        return;
    };
    let same = session.head.len() <= clip.len()
        && session.head == clip[..session.head.len()]
        && session.fed <= clip.len() + OVERFEED;
    if !same {
        return;
    }
    match session.run.failure() {
        // A refusal a resend can't mend is the dictation's answer: it is parked
        // as it is, and `final_text` returns it without sending the clip again.
        Some(failure) if failure.resend_cannot_help() => {}
        Some(_) => return,
        None if session.last_fed.elapsed() >= HANDOFF_AGE => return,
        None => {
            for tail in clip[session.fed.min(clip.len())..].chunks(CHUNK_SAMPLES) {
                session.run.send(stream::pcm16(tail));
            }
            session.run.finish();
        }
    }
    tracing::info!(
        sent_ms = session.fed / 16,
        clip_ms = clip.len() / 16,
        "Qwen stream session finishing"
    );
    let mut parked = parked();
    parked.push_front((submitted, session.run));
    parked.truncate(PARKED);
}

/// Ends recording `id`'s session when that recording is cancelled, so audio
/// still queued for it is never uploaded and no later clip can be handed to it.
pub(crate) fn cancel(id: u64) {
    let mut live = live();
    if live.as_ref().is_some_and(|session| session.id == id) {
        live.take();
    }
}

/// Drops any session and parked run: another service or model took the dictation.
pub(crate) fn clear() {
    live().take();
    parked().clear();
}

/// The dictation's text: the parked session's, or a new connection's when
/// there is none or it failed in a way a resend can mend.
pub(super) fn final_text(
    samples: &[f32],
    vocabulary: &[String],
    submitted: Instant,
    deadline: Instant,
) -> Result<String, Failure> {
    let run = {
        let mut parked = parked();
        parked
            .iter()
            .position(|(at, _)| *at == submitted)
            .and_then(|index| parked.remove(index))
            .map(|(_, run)| run)
    };
    if let Some(run) = run {
        let wait = (Instant::now() + HANDOFF_WAIT).min(deadline);
        match run.result(wait) {
            Ok(text) => {
                answered("handoff", None);
                return Ok(text);
            }
            Err(failure) if failure.resend_cannot_help() => return Err(failure),
            Err(failure) => {
                tracing::info!(reason = %failure, "Qwen handoff failed; resending the recording");
            }
        }
    }
    if Instant::now() >= deadline {
        return Err(Failure::Timeout);
    }
    resend(samples, vocabulary, deadline)
}

fn resend(samples: &[f32], vocabulary: &[String], deadline: Instant) -> Result<String, Failure> {
    let kept = audio::shorten_pauses(samples);
    if kept.len() > RESEND_KEPT_SECONDS * 16_000 {
        return Err(Failure::TooLong);
    }
    let ogg = audio::ogg_opus(&kept).map_err(Failure::Encoding)?;
    let run = Run::start(open("opus", Some(vocabulary.to_vec())));
    for frame in ogg.chunks(RESEND_BYTES) {
        run.send(frame.to_vec());
    }
    run.finish();
    let result = run.result(deadline);
    if result.is_ok() {
        answered("resend", Some(kept.len() / 16));
    }
    result
}

fn answered(path: &'static str, sent_ms: Option<usize>) {
    tracing::info!(
        model = "dashscope-stream",
        path,
        sent_ms,
        "Qwen stream answered"
    );
    #[cfg(test)]
    PATH_FOR_TEST.with(|cell| cell.set(path));
}

#[cfg(test)]
pub(crate) fn serial_for_test() -> MutexGuard<'static, ()> {
    static SERIAL: Mutex<()> = Mutex::new(());
    SERIAL.lock().unwrap_or_else(|error| error.into_inner())
}

/// A fake socket for other modules' tests: every session this test thread
/// opens answers \`frames\` at once and counts the audio it is sent.
#[cfg(test)]
pub(crate) mod scripted {
    use std::cell::RefCell;

    use super::super::run::{Open, Socket, fake::Fake};
    use super::*;

    thread_local! {
        static SCRIPT: RefCell<(Vec<String>, Vec<Arc<Fake>>)> =
            const { RefCell::new((Vec::new(), Vec::new())) };
    }

    fn open(format: &str) -> Open {
        let fake = Fake::new();
        SCRIPT.with(|script| {
            let mut script = script.borrow_mut();
            for frame in &script.0 {
                fake.push(frame);
            }
            script.1.push(fake.clone());
        });
        let format = format.to_owned();
        let socket: Arc<dyn Socket> = fake;
        Box::new(move |task_id| {
            Ok((
                socket,
                stream::run_task(task_id, &format, None, &Default::default()),
            ))
        })
    }

    pub(crate) fn answer_with(frames: &[&str]) {
        SCRIPT.with(|script| {
            *script.borrow_mut() = (frames.iter().map(|f| (*f).to_owned()).collect(), Vec::new())
        });
        OPEN_FOR_TEST.with(|cell| cell.set(Some(open)));
    }

    pub(crate) fn audio_bytes_sent() -> usize {
        SCRIPT.with(|script| {
            script
                .borrow()
                .1
                .iter()
                .map(|fake| {
                    fake.binaries
                        .lock()
                        .unwrap()
                        .iter()
                        .map(Vec::len)
                        .sum::<usize>()
                })
                .sum()
        })
    }

    pub(crate) fn stop() {
        OPEN_FOR_TEST.with(|cell| cell.set(None));
        clear();
    }
}

#[cfg(test)]
mod tests {
    use serde_json::{Value, json};

    use super::super::run::fake::Fake;
    use super::*;

    thread_local! {
        static OPENED: std::cell::RefCell<Vec<(String, Arc<Fake>)>> =
            const { std::cell::RefCell::new(Vec::new()) };
    }

    fn fake_open(format: &str) -> Open {
        let fake = Fake::new();
        if format == "opus" {
            fake.push(&started());
            fake.push(&sentence("qa-重送", true));
            fake.push(&json!({"header": {"event": "task-finished"}}).to_string());
        }
        OPENED.with(|opened| opened.borrow_mut().push((format.to_owned(), fake.clone())));
        let format = format.to_owned();
        let socket: Arc<dyn super::super::run::Socket> = fake;
        Box::new(move |task_id| {
            Ok((
                socket,
                stream::run_task(task_id, &format, None, &Default::default()),
            ))
        })
    }

    /// Starts a test: no leftover session, fakes in place.
    fn begin() -> MutexGuard<'static, ()> {
        let serial = serial_for_test();
        clear();
        OPENED.with(|opened| opened.borrow_mut().clear());
        OPEN_FOR_TEST.with(|cell| cell.set(Some(fake_open)));
        serial
    }

    fn opened(index: usize) -> Arc<Fake> {
        OPENED.with(|opened| opened.borrow()[index].1.clone())
    }

    fn opened_count() -> usize {
        OPENED.with(|opened| opened.borrow().len())
    }

    fn started() -> String {
        json!({"header": {"event": "task-started"}}).to_string()
    }

    fn sentence(text: &str, end: bool) -> String {
        json!({
            "header": {"event": "result-generated"},
            "payload": {"output": {"sentence": {"sentence_id": 1, "text": text, "sentence_end": end}}},
        })
        .to_string()
    }

    fn audio_of(samples: usize) -> Vec<f32> {
        (0..samples).map(|i| (i % 97) as f32 / 200.0).collect()
    }

    fn bytes_sent(fake: &Fake) -> usize {
        fake.binaries.lock().unwrap().iter().map(Vec::len).sum()
    }

    #[test]
    fn feeding_sends_whole_chunks_of_new_audio() {
        let _serial = begin();
        let audio = audio_of(4_000);
        feed(1, &audio[..1_000]);
        let fake = opened(0);
        fake.push(&started());
        std::thread::sleep(Duration::from_millis(50));
        assert_eq!(bytes_sent(&fake), 0);
        feed(1, &audio[..2_000]);
        assert!(fake.wait_until(|fake| bytes_sent(fake) == 4_000));
        feed(1, &audio);
        assert!(fake.wait_until(|fake| bytes_sent(fake) == 8_000));
        assert_eq!(opened_count(), 1);
        clear();
    }

    #[test]
    fn a_new_recording_drops_the_old_session() {
        let _serial = begin();
        let audio = audio_of(4_000);
        feed(1, &audio);
        feed(2, &audio[..2_000]);
        assert_eq!(opened_count(), 2);
        let (old, new) = (opened(0), opened(1));
        new.push(&started());
        assert!(new.wait_until(|fake| bytes_sent(fake) == 4_000));
        old.push(&started());
        std::thread::sleep(Duration::from_millis(100));
        assert_eq!(
            bytes_sent(&old),
            0,
            "the cancelled session sends nothing more"
        );
        clear();
    }

    #[test]
    fn a_cancelled_recording_ends_its_session() {
        let _serial = begin();
        let heard = audio_of(4_000);
        feed(1, &heard);
        cancel(2);
        assert!(
            !feed(1, &heard),
            "another recording's cancel changes nothing"
        );
        cancel(1);
        opened(0).push(&started());
        std::thread::sleep(Duration::from_millis(100));
        assert_eq!(
            bytes_sent(&opened(0)),
            0,
            "the cancelled session sends nothing"
        );
        let submitted = Instant::now();
        finish(&heard, submitted);
        let text = final_text(
            &heard,
            &[],
            submitted,
            Instant::now() + Duration::from_secs(5),
        );
        assert_eq!(
            text,
            Ok("qa-重送".into()),
            "an identical clip is sent whole"
        );
        assert_eq!(opened_count(), 2);
    }

    #[test]
    fn the_words_heard_come_out_once_per_change() {
        let _serial = begin();
        let audio = audio_of(4_000);
        assert!(
            feed(1, &audio[..2_000]),
            "the first chunk opens the session"
        );
        assert!(!feed(1, &audio), "the next one does not");
        let fake = opened(0);
        fake.push(&started());
        fake.push(&sentence("qa-你好", false));
        let until = Instant::now() + Duration::from_secs(2);
        let mut heard = None;
        while heard.is_none() && Instant::now() < until {
            heard = partial(1);
            std::thread::sleep(Duration::from_millis(5));
        }
        assert_eq!(heard.unwrap().tentative, "qa-你好");
        assert_eq!(partial(1), None);
        assert_eq!(partial(2), None, "another recording reads none of them");
        clear();
        assert_eq!(partial(1), None, "no session, no words");
    }

    #[test]
    fn the_matching_clip_is_handed_off_with_its_tail() {
        let _serial = begin();
        let clip = audio_of(4_000);
        feed(1, &clip[..3_200]);
        let fake = opened(0);
        fake.push(&started());
        assert!(fake.wait_until(|fake| bytes_sent(fake) == 6_400));
        let submitted = Instant::now();
        finish(&clip, submitted);
        assert!(fake.wait_until(|fake| fake.texts.lock().unwrap().len() == 2));
        assert_eq!(bytes_sent(&fake), 8_000);
        let last: Value = serde_json::from_str(&fake.texts.lock().unwrap()[1]).unwrap();
        assert_eq!(last["header"]["action"], "finish-task");
        fake.push(&sentence("qa-最終", true));
        fake.push(&json!({"header": {"event": "task-finished"}}).to_string());
        let text = final_text(
            &clip,
            &[],
            submitted,
            Instant::now() + Duration::from_secs(5),
        );
        assert_eq!(text, Ok("qa-最終".into()));
        assert_eq!(opened_count(), 1, "no new run opened");
    }

    #[test]
    fn another_clip_is_resent() {
        let _serial = begin();
        let heard = audio_of(4_000);
        feed(1, &heard);
        let clip: Vec<f32> = heard.iter().map(|sample| sample + 0.1).collect();
        let submitted = Instant::now();
        finish(&clip, submitted);
        let text = final_text(
            &clip,
            &[],
            submitted,
            Instant::now() + Duration::from_secs(5),
        );
        assert_eq!(text, Ok("qa-重送".into()));
        assert_eq!(opened_count(), 2);
        let format = OPENED.with(|opened| opened.borrow()[1].0.clone());
        assert_eq!(format, "opus");
    }

    #[test]
    fn a_handoff_that_fails_retryably_is_resent() {
        let _serial = begin();
        let clip = audio_of(4_000);
        feed(1, &clip);
        let submitted = Instant::now();
        finish(&clip, submitted);
        opened(0).push_failure(Failure::Network("qa".into()));
        let text = final_text(
            &clip,
            &[],
            submitted,
            Instant::now() + Duration::from_secs(5),
        );
        assert_eq!(text, Ok("qa-重送".into()));
        assert_eq!(opened_count(), 2);
    }

    #[test]
    fn a_refused_handoff_is_not_resent() {
        let _serial = begin();
        let clip = audio_of(4_000);
        feed(1, &clip);
        let submitted = Instant::now();
        finish(&clip, submitted);
        opened(0).push_failure(Failure::KeyRefused(401));
        let result = final_text(
            &clip,
            &[],
            submitted,
            Instant::now() + Duration::from_secs(5),
        );
        assert_eq!(result, Err(Failure::KeyRefused(401)));
        assert_eq!(opened_count(), 1, "a refusal opens no new run");
    }

    #[test]
    fn a_refusal_while_recording_is_the_answer_and_a_network_failure_is_resent() {
        for (failure, resent) in [
            (Failure::KeyRefused(401), false),
            (Failure::RateLimited, false),
            (Failure::TaskFailed("qa-code".into()), false),
            (Failure::Network("qa".into()), true),
        ] {
            let _serial = begin();
            let clip = audio_of(4_000);
            feed(1, &clip[..2_000]);
            let fake = opened(0);
            fake.push(&started());
            assert!(fake.wait_until(|fake| bytes_sent(fake) == 4_000));
            fake.push_failure(failure.clone());
            let until = Instant::now() + Duration::from_secs(2);
            while live().as_ref().is_some_and(|session| !session.run.failed())
                && Instant::now() < until
            {
                std::thread::sleep(Duration::from_millis(5));
            }
            let submitted = Instant::now();
            finish(&clip, submitted);
            let result = final_text(
                &clip,
                &[],
                submitted,
                Instant::now() + Duration::from_secs(5),
            );
            if resent {
                assert_eq!(result, Ok("qa-重送".into()), "{failure:?}");
                assert_eq!(opened_count(), 2);
            } else {
                assert_eq!(result, Err(failure.clone()), "{failure:?}");
                assert_eq!(opened_count(), 1, "{failure:?} opens no new run");
            }
        }
    }

    #[test]
    fn a_clip_past_the_resend_limit_is_too_long() {
        let _serial = begin();
        let clip = audio_of(179 * 16_000);
        let result = final_text(
            &clip,
            &[],
            Instant::now(),
            Instant::now() + Duration::from_secs(5),
        );
        assert_eq!(result, Err(Failure::TooLong));
        assert_eq!(opened_count(), 0);
    }

    fn live_samples() -> Option<(Vec<f32>, String)> {
        let (host, key) = super::super::live_env::credentials()?;
        LIVE_CREDENTIALS_FOR_TEST.with(|cell| *cell.borrow_mut() = Some((host, key)));
        Some((
            super::super::live_env::samples(),
            super::super::live_env::expected(),
        ))
    }

    fn live_done() {
        LIVE_CREDENTIALS_FOR_TEST.with(|cell| *cell.borrow_mut() = None);
        clear();
    }

    #[test]
    #[ignore = "needs DASHSCOPE_API_KEY and QWEN_LIVE_WAV"]
    fn live_qwen_audio_stream_hands_off_while_recording() {
        let _serial = serial_for_test();
        let Some((samples, expect)) = live_samples() else {
            return;
        };
        clear();
        let started = Instant::now();
        let mut partials = 0;
        for end in (CHUNK_SAMPLES..=samples.len()).step_by(CHUNK_SAMPLES) {
            feed(1, &samples[..end]);
            if partial(1).is_some() {
                partials += 1;
            }
            std::thread::sleep(Duration::from_millis(100));
        }
        let submitted = Instant::now();
        finish(&samples, submitted);
        let text = final_text(
            &samples,
            &[],
            submitted,
            Instant::now() + Duration::from_secs(25),
        );
        println!(
            "partials: {partials}; path: {}; {} ms; text length: {}",
            PATH_FOR_TEST.with(std::cell::Cell::get),
            started.elapsed().as_millis(),
            text.as_ref().map_or(0, |text| text.chars().count())
        );
        live_done();
        let text = text.unwrap();
        assert!(partials >= 1, "no partial text arrived while recording");
        assert_eq!(PATH_FOR_TEST.with(std::cell::Cell::get), "handoff");
        assert!(text.contains(&expect), "the text lacks the expected words");
    }

    #[test]
    #[ignore = "needs DASHSCOPE_API_KEY and QWEN_LIVE_WAV"]
    fn live_qwen_audio_stream_resends_a_whole_recording() {
        let _serial = serial_for_test();
        let Some((samples, expect)) = live_samples() else {
            return;
        };
        clear();
        let started = Instant::now();
        let text = final_text(
            &samples,
            &[],
            Instant::now(),
            Instant::now() + Duration::from_secs(25),
        );
        println!(
            "path: {}; {} ms; text length: {}",
            PATH_FOR_TEST.with(std::cell::Cell::get),
            started.elapsed().as_millis(),
            text.as_ref().map_or(0, |text| text.chars().count())
        );
        live_done();
        let text = text.unwrap();
        assert_eq!(PATH_FOR_TEST.with(std::cell::Cell::get), "resend");
        assert!(text.contains(&expect), "the text lacks the expected words");
    }

    #[test]
    #[ignore = "needs QWEN_LIVE_WAV"]
    fn live_qwen_audio_refuses_a_fake_key() {
        let _serial = serial_for_test();
        if std::env::var_os("QWEN_LIVE_WAV").is_none() {
            println!("skipped: QWEN_LIVE_WAV is not set");
            return;
        }
        let host =
            std::env::var("DASHSCOPE_HOST").unwrap_or_else(|_| super::super::DEFAULT_HOST.into());
        LIVE_CREDENTIALS_FOR_TEST.with(|cell| {
            *cell.borrow_mut() = Some((host.clone(), "sk-qa-invalid".to_owned()));
        });
        let samples = super::super::live_env::samples();
        let result = final_text(
            &samples,
            &[],
            Instant::now(),
            Instant::now() + Duration::from_secs(25),
        );
        println!("stream with a fake key: {result:?}");
        live_done();
        assert!(matches!(
            result,
            Err(Failure::KeyRefused(_) | Failure::TaskFailed(_))
        ));
        let batch = super::super::batch::send_clip_for_live_test(&host, "sk-qa-invalid", &samples);
        println!("batch with a fake key: {batch:?}");
        assert!(matches!(batch, Err(Failure::KeyRefused(_))));
    }

    #[test]
    #[ignore = "needs DASHSCOPE_API_KEY and QWEN_LIVE_WAV"]
    fn live_stream_accepts_the_settings() {
        use super::super::settings::{Language, Settings};
        let Some((host, key)) = super::super::live_env::credentials() else {
            return;
        };
        let samples = super::super::live_env::samples();
        let settings = Settings {
            language: Language::Zh,
            disfluency_removal: true,
            super_words: "qa-珺珺".into(),
            ..Settings::default()
        };
        let words = super::super::settings::words(&settings, &[]);
        let hotwords = request::weighted_hotwords(&words, &settings.super_words());
        let open: Open = Box::new(move |task_id| {
            let frame = stream::run_task(task_id, "opus", hotwords.as_ref(), &settings);
            Ok((Arc::new(socket::connect(&host, &key)), frame))
        });
        let kept = audio::shorten_pauses(&samples);
        let ogg = audio::ogg_opus(&kept).unwrap();
        let run = Run::start(open);
        for frame in ogg.chunks(RESEND_BYTES) {
            run.send(frame.to_vec());
        }
        run.finish();
        let result = run.result(Instant::now() + Duration::from_secs(25));
        println!(
            "text length: {}",
            result.as_ref().map_or(0, |text| text.chars().count())
        );
        assert!(result.is_ok(), "DashScope refused the settings: {result:?}");
    }
}
