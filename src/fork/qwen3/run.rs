//! One run-task on one socket: the audio it is sent, the words it hears, and
//! the text it finishes with. Two threads serve a run so no caller waits on
//! the network: one sends what the caller queued, one reads DashScope's
//! frames. The socket is opened on the run's own thread.

use std::collections::VecDeque;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::mpsc::{self, RecvTimeoutError};
use std::sync::{Arc, Condvar, Mutex, MutexGuard};
use std::time::{Duration, Instant};

use super::request::Failure;
use super::stream::{self, Event, Sentences};
use crate::transcription::engine::Partial;

pub(super) trait Socket: Send + Sync {
    fn send_text(&self, text: &str) -> Result<(), Failure>;
    fn send_binary(&self, bytes: &[u8]) -> Result<(), Failure>;
    /// `Ok(None)` when nothing arrived within `timeout`.
    fn receive(&self, timeout: Duration) -> Result<Option<String>, Failure>;
}

/// Opens the socket and makes the run-task frame; runs on the run's own thread.
pub(super) type Open = Box<dyn FnOnce(&str) -> Result<(Arc<dyn Socket>, String), Failure> + Send>;

enum Command {
    Audio(Vec<u8>),
    Finish,
    Started,
    Cancel,
}

/// The most audio a run holds that its socket has not taken yet: about a
/// minute of 16 kHz PCM. A run that falls further behind fails (and the
/// recording is resent whole) instead of growing without bound.
const MAX_PENDING_BYTES: usize = 2 * 1024 * 1024;

#[derive(Default)]
struct Shared {
    /// Bytes of audio sent to the run and not yet handed to the socket.
    pending: AtomicUsize,
    result: Mutex<Option<Result<String, Failure>>>,
    settled: Condvar,
    partial: Mutex<(Partial, bool)>,
}

impl Shared {
    fn result(&self) -> MutexGuard<'_, Option<Result<String, Failure>>> {
        self.result
            .lock()
            .unwrap_or_else(|error| error.into_inner())
    }

    /// Sets the result once; the first one stays.
    fn settle(&self, result: Result<String, Failure>) {
        let mut slot = self.result();
        if slot.is_none() {
            *slot = Some(result);
            self.settled.notify_all();
        }
    }

    fn done(&self) -> bool {
        self.result().is_some()
    }
}

pub(super) struct Run {
    shared: Arc<Shared>,
    commands: mpsc::Sender<Command>,
}

impl Run {
    pub(super) const START_TIMEOUT: Duration = Duration::from_secs(10);
    pub(super) const IDLE: Duration = Duration::from_secs(15);

    pub(super) fn start(open: Open) -> Run {
        Self::start_with(open, Self::START_TIMEOUT, Self::IDLE)
    }

    pub(super) fn start_with(open: Open, start_timeout: Duration, idle: Duration) -> Run {
        let shared = Arc::new(Shared::default());
        let (commands, inbox) = mpsc::channel();
        let run = Run {
            shared: shared.clone(),
            commands: commands.clone(),
        };
        let spawned = std::thread::Builder::new()
            .name("hex-qwen-stream".into())
            .spawn({
                let shared = shared.clone();
                move || send_loop(open, &shared, inbox, commands, start_timeout, idle)
            });
        if spawned.is_err() {
            shared.settle(Err(Failure::Network("無法開始串流".into())));
        }
        run
    }

    /// Queues `bytes` for the socket; never blocks. The run fails when more
    /// than [`MAX_PENDING_BYTES`] wait for the socket.
    pub(super) fn send(&self, bytes: Vec<u8>) {
        if self.shared.done() {
            return;
        }
        let pending = self.shared.pending.fetch_add(bytes.len(), Ordering::AcqRel) + bytes.len();
        if pending > MAX_PENDING_BYTES {
            self.shared.settle(Err(Failure::Network("傳送落後".into())));
            let _ = self.commands.send(Command::Cancel);
            return;
        }
        let _ = self.commands.send(Command::Audio(bytes));
    }

    /// Queues the finish-task after the audio sent so far; never blocks.
    pub(super) fn finish(&self) {
        let _ = self.commands.send(Command::Finish);
    }

    /// The words heard, when they changed since the last read.
    pub(super) fn partial(&self) -> Option<Partial> {
        let mut partial = self
            .shared
            .partial
            .lock()
            .unwrap_or_else(|error| error.into_inner());
        std::mem::take(&mut partial.1).then(|| partial.0.clone())
    }

    /// The final text, or why there is none, waiting no longer than `deadline`.
    pub(super) fn result(&self, deadline: Instant) -> Result<String, Failure> {
        let mut slot = self.shared.result();
        loop {
            if let Some(result) = slot.as_ref() {
                return result.clone();
            }
            let left = deadline.saturating_duration_since(Instant::now());
            if left.is_zero() {
                return Err(Failure::Timeout);
            }
            slot = self
                .shared
                .settled
                .wait_timeout(slot, left)
                .unwrap_or_else(|error| error.into_inner())
                .0;
        }
    }

    pub(super) fn failed(&self) -> bool {
        self.failure().is_some()
    }

    /// Why the run ended without text, if it has.
    pub(super) fn failure(&self) -> Option<Failure> {
        self.shared.result().as_ref()?.as_ref().err().cloned()
    }

    pub(super) fn cancel(&self) {
        self.shared.settle(Err(Failure::Timeout));
        let _ = self.commands.send(Command::Cancel);
    }
}

impl Drop for Run {
    fn drop(&mut self) {
        self.cancel();
    }
}

/// Opens the socket, sends the run-task, starts the reader, then sends what
/// the caller queues once DashScope has started the task.
fn send_loop(
    open: Open,
    shared: &Arc<Shared>,
    inbox: mpsc::Receiver<Command>,
    commands: mpsc::Sender<Command>,
    start_timeout: Duration,
    idle: Duration,
) {
    let begun = Instant::now();
    let task_id = crate::fork::dropline::new_session();
    let (socket, frame) = match open(&task_id) {
        Ok(opened) => opened,
        Err(failure) => return shared.settle(Err(failure)),
    };
    if let Err(failure) = socket.send_text(&frame) {
        return shared.settle(Err(failure));
    }
    let reader = std::thread::Builder::new()
        .name("hex-qwen-stream-read".into())
        .spawn({
            let (shared, socket) = (shared.clone(), socket.clone());
            move || {
                read_loop(&shared, socket.as_ref(), &commands);
                let _ = commands.send(Command::Cancel);
            }
        });
    if reader.is_err() {
        return shared.settle(Err(Failure::Network("無法開始串流".into())));
    }
    let mut started = false;
    let mut queued = VecDeque::new();
    loop {
        let wait = if started {
            idle
        } else {
            start_timeout.saturating_sub(begun.elapsed())
        };
        let command = match inbox.recv_timeout(wait) {
            Ok(command) => command,
            Err(RecvTimeoutError::Timeout) => return shared.settle(Err(Failure::Timeout)),
            Err(RecvTimeoutError::Disconnected) => return,
        };
        match command {
            Command::Cancel => return,
            Command::Started => started = true,
            command => queued.push_back(command),
        }
        if shared.done() {
            return;
        }
        while started && let Some(command) = queued.pop_front() {
            if shared.done() {
                return;
            }
            let sent = match command {
                Command::Audio(bytes) => {
                    let sent = socket.send_binary(&bytes);
                    shared.pending.fetch_sub(bytes.len(), Ordering::AcqRel);
                    sent
                }
                Command::Finish => {
                    if let Err(failure) = socket.send_text(&stream::finish_task(&task_id)) {
                        shared.settle(Err(failure));
                    }
                    return;
                }
                _ => Ok(()),
            };
            if let Err(failure) = sent {
                return shared.settle(Err(failure));
            }
        }
    }
}

fn read_loop(shared: &Shared, socket: &dyn Socket, commands: &mpsc::Sender<Command>) {
    let mut sentences = Sentences::default();
    while !shared.done() {
        let frame = match socket.receive(Duration::from_secs(1)) {
            Ok(Some(frame)) => frame,
            Ok(None) => continue,
            Err(failure) => return shared.settle(Err(failure)),
        };
        match stream::event(&frame) {
            Event::Started => {
                let _ = commands.send(Command::Started);
            }
            Event::Sentence {
                id,
                text,
                end,
                heartbeat,
            } => {
                if sentences.apply(id, &text, end, heartbeat) {
                    let mut partial = shared
                        .partial
                        .lock()
                        .unwrap_or_else(|error| error.into_inner());
                    *partial = (
                        Partial {
                            stable: crate::fork::dropline::traditional(&sentences.settled()),
                            tentative: crate::fork::dropline::traditional(&sentences.tentative()),
                        },
                        true,
                    );
                }
            }
            Event::Finished => {
                return shared.settle(Ok(crate::fork::dropline::traditional(&sentences.settled())));
            }
            Event::Failed(code) => return shared.settle(Err(Failure::TaskFailed(code))),
            Event::Other => {}
        }
    }
}

#[cfg(test)]
pub(super) mod fake {
    use std::collections::VecDeque;
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::sync::{Arc, Condvar, Mutex};
    use std::time::{Duration, Instant};

    use super::{Failure, Socket};

    /// A socket that answers with the frames a test pushes and keeps what it
    /// was sent.
    #[derive(Default)]
    pub(in crate::fork::qwen3) struct Fake {
        pub texts: Mutex<Vec<String>>,
        pub binaries: Mutex<Vec<Vec<u8>>>,
        /// How many binary frames were offered to the socket, sent or held.
        pub attempts: AtomicUsize,
        /// While true, a binary send waits, as one on a stalled connection does.
        hold: Mutex<bool>,
        released: Condvar,
        inbox: Mutex<VecDeque<Result<String, Failure>>>,
        arrived: Condvar,
    }

    impl Fake {
        pub fn new() -> Arc<Self> {
            Arc::default()
        }

        pub fn push(&self, frame: &str) {
            self.inbox.lock().unwrap().push_back(Ok(frame.to_owned()));
            self.arrived.notify_all();
        }

        pub fn push_failure(&self, failure: Failure) {
            self.inbox.lock().unwrap().push_back(Err(failure));
            self.arrived.notify_all();
        }

        pub fn hold_sends(&self, hold: bool) {
            *self.hold.lock().unwrap() = hold;
            self.released.notify_all();
        }

        /// Waits up to two seconds for `ready`.
        pub fn wait_until(&self, ready: impl Fn(&Fake) -> bool) -> bool {
            let until = Instant::now() + Duration::from_secs(2);
            while Instant::now() < until {
                if ready(self) {
                    return true;
                }
                std::thread::sleep(Duration::from_millis(5));
            }
            ready(self)
        }
    }

    impl Socket for Fake {
        fn send_text(&self, text: &str) -> Result<(), Failure> {
            self.texts.lock().unwrap().push(text.to_owned());
            Ok(())
        }

        fn send_binary(&self, bytes: &[u8]) -> Result<(), Failure> {
            self.attempts.fetch_add(1, Ordering::SeqCst);
            let mut hold = self.hold.lock().unwrap();
            while *hold {
                hold = self.released.wait(hold).unwrap();
            }
            self.binaries.lock().unwrap().push(bytes.to_vec());
            Ok(())
        }

        fn receive(&self, timeout: Duration) -> Result<Option<String>, Failure> {
            let mut inbox = self.inbox.lock().unwrap();
            if inbox.is_empty() {
                inbox = self.arrived.wait_timeout(inbox, timeout).unwrap().0;
            }
            inbox.pop_front().transpose()
        }
    }
}

#[cfg(test)]
mod tests {
    use std::sync::atomic::Ordering;

    use serde_json::{Value, json};

    use super::fake::Fake;
    use super::*;

    fn opening(fake: &Arc<Fake>) -> Open {
        let socket: Arc<dyn Socket> = fake.clone();
        Box::new(move |task_id| {
            Ok((
                socket,
                stream::run_task(task_id, "pcm", None, &Default::default()),
            ))
        })
    }

    fn started() -> String {
        json!({"header": {"event": "task-started"}}).to_string()
    }

    fn finished() -> String {
        json!({"header": {"event": "task-finished"}}).to_string()
    }

    fn sentence(id: u64, text: &str, end: bool) -> String {
        json!({
            "header": {"event": "result-generated"},
            "payload": {"output": {"sentence": {"sentence_id": id, "text": text, "sentence_end": end}}},
        })
        .to_string()
    }

    fn soon() -> Instant {
        Instant::now() + Duration::from_secs(2)
    }

    #[test]
    fn audio_before_the_task_starts_waits_in_order() {
        let fake = Fake::new();
        let run = Run::start(opening(&fake));
        run.send(vec![1, 2]);
        run.send(vec![3]);
        assert!(fake.wait_until(|fake| fake.texts.lock().unwrap().len() == 1));
        assert!(fake.binaries.lock().unwrap().is_empty());
        fake.push(&started());
        assert!(fake.wait_until(|fake| fake.binaries.lock().unwrap().len() == 2));
        assert_eq!(*fake.binaries.lock().unwrap(), vec![vec![1, 2], vec![3]]);
        let first: Value = serde_json::from_str(&fake.texts.lock().unwrap()[0]).unwrap();
        assert_eq!(first["header"]["action"], "run-task");
    }

    #[test]
    fn partials_come_out_traditional_once_per_change() {
        let fake = Fake::new();
        let run = Run::start(opening(&fake));
        fake.push(&started());
        fake.push(&sentence(1, "软件", false));
        let until = Instant::now() + Duration::from_secs(2);
        let mut partial = None;
        while partial.is_none() && Instant::now() < until {
            partial = run.partial();
            std::thread::sleep(Duration::from_millis(5));
        }
        assert_eq!(
            partial,
            Some(Partial {
                stable: String::new(),
                tentative: "軟件".into(),
            })
        );
        assert_eq!(run.partial(), None);
    }

    #[test]
    fn finish_answers_with_the_settled_text() {
        let fake = Fake::new();
        let run = Run::start(opening(&fake));
        fake.push(&started());
        fake.push(&sentence(1, "你好", true));
        fake.push(&sentence(2, "world", true));
        run.finish();
        assert!(fake.wait_until(|fake| fake.texts.lock().unwrap().len() == 2));
        let last: Value = serde_json::from_str(&fake.texts.lock().unwrap()[1]).unwrap();
        assert_eq!(last["header"]["action"], "finish-task");
        fake.push(&finished());
        assert_eq!(run.result(soon()), Ok("你好 world".into()));
        assert!(!run.failed());
    }

    #[test]
    fn a_task_failure_is_the_result() {
        let fake = Fake::new();
        let run = Run::start(opening(&fake));
        fake.push(
            &json!({"header": {"event": "task-failed", "error_code": "qa-code"}}).to_string(),
        );
        assert_eq!(
            run.result(soon()),
            Err(Failure::TaskFailed("qa-code".into()))
        );
        assert!(run.failed());
    }

    #[test]
    fn no_start_within_ten_seconds_times_out() {
        let fake = Fake::new();
        let run = Run::start_with(
            opening(&fake),
            Duration::from_millis(50),
            Duration::from_secs(15),
        );
        assert_eq!(run.result(soon()), Err(Failure::Timeout));
    }

    #[test]
    fn an_idle_run_ends() {
        let fake = Fake::new();
        let run = Run::start_with(
            opening(&fake),
            Duration::from_secs(10),
            Duration::from_millis(50),
        );
        fake.push(&started());
        assert_eq!(run.result(soon()), Err(Failure::Timeout));
    }

    #[test]
    fn audio_that_the_socket_cannot_take_fails_the_run_without_blocking() {
        let fake = Fake::new();
        let run = Run::start(opening(&fake));
        let chunk = vec![0_u8; 100_000];
        let started = Instant::now();
        for _ in 0..30 {
            run.send(chunk.clone());
        }
        assert!(started.elapsed() < Duration::from_secs(1));
        assert_eq!(run.result(soon()), Err(Failure::Network("傳送落後".into())));
        assert!(run.failed());
    }

    #[test]
    fn a_failed_run_sends_no_more_of_its_queued_audio() {
        let fake = Fake::new();
        fake.hold_sends(true);
        let run = Run::start(opening(&fake));
        run.send(vec![1]);
        run.send(vec![2]);
        run.send(vec![3]);
        std::thread::sleep(Duration::from_millis(50));
        fake.push(&started());
        assert!(fake.wait_until(|fake| fake.attempts.load(Ordering::SeqCst) == 1));
        fake.push_failure(Failure::KeyRefused(401));
        assert_eq!(run.result(soon()), Err(Failure::KeyRefused(401)));
        fake.hold_sends(false);
        let until = Instant::now() + Duration::from_secs(2);
        while Arc::strong_count(&fake) > 1 && Instant::now() < until {
            std::thread::sleep(Duration::from_millis(5));
        }
        assert_eq!(
            fake.attempts.load(Ordering::SeqCst),
            1,
            "the queued frames stay unsent"
        );
        assert_eq!(Arc::strong_count(&fake), 1);
    }

    #[test]
    fn a_failed_run_releases_its_socket_at_once() {
        let fake = Fake::new();
        let run = Run::start(opening(&fake));
        fake.push(&started());
        fake.push_failure(Failure::KeyRefused(401));
        assert_eq!(run.result(soon()), Err(Failure::KeyRefused(401)));
        let until = Instant::now() + Duration::from_secs(2);
        while Arc::strong_count(&fake) > 1 && Instant::now() < until {
            std::thread::sleep(Duration::from_millis(5));
        }
        assert_eq!(
            Arc::strong_count(&fake),
            1,
            "both threads let go of the socket"
        );
        drop(run);
    }

    #[test]
    fn a_socket_failure_is_the_result() {
        let fake = Fake::new();
        let run = Run::start(opening(&fake));
        fake.push_failure(Failure::KeyRefused(401));
        assert_eq!(run.result(soon()), Err(Failure::KeyRefused(401)));
    }
}
