//! The `qwen3-asr-flash` wire format: one OpenAI-compatible chat completion
//! holding the whole recording, answered with its text, plus the key check
//! that saving the service runs. The dictionary can only be text here, so it
//! goes in a system message. DashScope's own error messages are read to tell a
//! recording that is too long and are never kept.

use std::fmt;
use std::sync::LazyLock;
use std::time::{Duration, Instant};

use regex::Regex;
use serde_json::{Value, json};

use crate::fork::dropline::client::{self, Request, Transport};

const PATH: &str = "/compatible-mode/v1/chat/completions";
const MODELS_PATH: &str = "/compatible-mode/v1/models";
const PUBLIC_HOST: &str = "dashscope.aliyuncs.com";
const WORKSPACE_SUFFIX: &str = ".cn-beijing.maas.aliyuncs.com";
/// The longest Data URI the model takes.
const MAX_URI_BYTES: usize = 10 * 1_048_576;
/// The system message holds at most this many characters of words.
const MAX_TERM_CHARS: usize = 3_000;
/// A reply that fills the model's whole output budget is the model repeating
/// itself.
const MAX_COMPLETION_TOKENS: u64 = 4_095;
/// A second attempt runs only when this much of the wait is left.
const RETRY_FLOOR: Duration = Duration::from_secs(5);
const CHECK_TIMEOUT: Duration = Duration::from_secs(10);
const MAX_HOTWORDS: usize = 2_000;
const MAX_HOTWORD_CHARS: usize = 64;
const HOTWORD_WEIGHT: u32 = 5;

/// Why DashScope gave no text, as General and the picker show it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) enum Failure {
    NotConfigured,
    Keychain(String),
    KeyRefused(u16),
    RateLimited,
    Http(u16),
    Timeout,
    Network(String),
    InvalidResponse,
    TooLong,
    Encoding(String),
    TaskFailed(String),
}

impl Failure {
    /// A gateway error or a network failure may pass on a second try; a
    /// timeout, a refusal, and a rate limit would only repeat.
    fn retryable(&self) -> bool {
        matches!(self, Self::Http(502..=504) | Self::Network(_))
    }

    /// A whole-recording resend can't fix these: the key, the limit, the task, or the length.
    pub(super) fn resend_cannot_help(&self) -> bool {
        matches!(
            self,
            Self::NotConfigured
                | Self::Keychain(_)
                | Self::KeyRefused(_)
                | Self::RateLimited
                | Self::TaskFailed(_)
                | Self::TooLong
                | Self::Encoding(_)
        )
    }
}

impl fmt::Display for Failure {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::NotConfigured => write!(f, "找不到 API 金鑰"),
            Self::Keychain(detail) => write!(f, "讀不到鑰匙圈的金鑰：{detail}"),
            Self::KeyRefused(status) => write!(f, "金鑰被拒（HTTP {status}）"),
            Self::RateLimited => write!(f, "請求太頻繁（HTTP 429）"),
            Self::Http(status) => write!(f, "HTTP {status}"),
            Self::Timeout => write!(f, "逾時"),
            Self::Network(detail) => write!(f, "網路錯誤：{detail}"),
            Self::InvalidResponse => write!(f, "回應格式錯誤"),
            Self::TooLong => write!(f, "錄音超過上限"),
            Self::Encoding(detail) => write!(f, "編碼失敗：{detail}"),
            Self::TaskFailed(code) => write!(f, "DashScope 錯誤（{code}）"),
        }
    }
}

/// `text` as a bare host: trimmed, lowercased, without a scheme or a path.
pub(super) fn normalized_host(text: &str) -> String {
    let lower = text.trim().to_lowercase();
    let host = ["https://", "http://", "wss://", "ws://"]
        .iter()
        .find_map(|scheme| lower.strip_prefix(scheme))
        .unwrap_or(&lower);
    host.split('/').next().unwrap_or_default().to_owned()
}

/// The public host, or a Beijing workspace's (`<workspace>.cn-beijing.maas…`).
pub(super) fn is_beijing(host: &str) -> bool {
    if host == PUBLIC_HOST {
        return true;
    }
    host.strip_suffix(WORKSPACE_SUFFIX)
        .is_some_and(|workspace| {
            !workspace.is_empty()
                && workspace
                    .chars()
                    .all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '-')
        })
}

/// The words as one text, `", "` between them, in order, whole words only;
/// `None` when there are none.
pub(super) fn terms(vocabulary: &[String]) -> Option<String> {
    let mut text = String::new();
    let mut length = 0;
    for term in vocabulary.iter().map(|term| term.trim()) {
        if term.is_empty() {
            continue;
        }
        let added = term.chars().count() + if text.is_empty() { 0 } else { 2 };
        if length + added > MAX_TERM_CHARS {
            break;
        }
        if !text.is_empty() {
            text.push_str(", ");
        }
        text.push_str(term);
        length += added;
    }
    (!text.is_empty()).then_some(text)
}

/// The request body; `TooLong` when the Data URI passes the model's limit. `language` is
/// Qwen3-ASR-Flash's `asr_options.language`.
pub(super) fn body(
    ogg: &[u8],
    terms: Option<&str>,
    language: Option<&str>,
) -> Result<Vec<u8>, Failure> {
    let uri = format!("data:audio/ogg;base64,{}", base64(ogg));
    if uri.len() > MAX_URI_BYTES {
        return Err(Failure::TooLong);
    }
    let mut messages = Vec::new();
    if let Some(terms) = terms {
        messages.push(json!({"role": "system", "content": [{"type": "text", "text": terms}]}));
    }
    messages.push(json!({
        "role": "user",
        "content": [{"type": "input_audio", "input_audio": {"data": uri}}],
    }));
    let mut asr_options = json!({"enable_itn": true});
    if let Some(language) = language {
        asr_options["language"] = json!(language);
    }
    let body = json!({
        "model": super::Model::Qwen3.id(),
        "messages": messages,
        "stream": false,
        "asr_options": asr_options,
    });
    serde_json::to_vec(&body).map_err(|_| Failure::InvalidResponse)
}

/// 10 s plus 1 ms for every 30 bytes of Ogg, as the batch model waits.
pub(super) fn timeout(bytes: usize) -> Duration {
    Duration::from_secs(10) + Duration::from_millis(bytes as u64 / 30)
}

/// A reply that is only words of the dictionary, in their order: the model
/// heard no speech and read the system message back. Two words count only
/// from the start of the dictionary, since two words from the middle
/// (iPhone, iPad) may be what was said.
pub(super) fn is_echo(text: &str, terms: &str) -> bool {
    static EDGES: LazyLock<Regex> =
        LazyLock::new(|| Regex::new(r"^[\s\p{P}]+|[\s\p{P}]+$").expect("a valid pattern"));
    let key = |piece: &str| EDGES.replace_all(piece, "").to_lowercase();
    let known: Vec<String> = terms.split(", ").map(key).collect();
    let pieces: Vec<String> = text
        .split([',', '，', '、', ';', '；', '\n'])
        .map(key)
        .filter(|piece| !piece.is_empty())
        .collect();
    if pieces.len() < 2 || pieces.len() > known.len() {
        return false;
    }
    if pieces.len() == 2 {
        return pieces[..] == known[..2];
    }
    known.windows(pieces.len()).any(|window| window == pieces)
}

/// The text of a response. A reply that hit the output limit is
/// `InvalidResponse`; an echo of `terms` is an empty answer (no speech).
pub(super) fn answer(status: u16, body: &[u8], terms: Option<&str>) -> Result<String, Failure> {
    let json: Option<Value> = serde_json::from_slice(body).ok();
    match status {
        200 => {
            let json = json.ok_or(Failure::InvalidResponse)?;
            let choice = &json["choices"][0];
            let content = choice["message"]["content"]
                .as_str()
                .ok_or(Failure::InvalidResponse)?;
            let used = json["usage"]["completion_tokens"].as_u64().unwrap_or(0);
            if choice["finish_reason"] == "length" || used >= MAX_COMPLETION_TOKENS {
                return Err(Failure::InvalidResponse);
            }
            let trimmed = content.trim();
            if terms.is_some_and(|terms| is_echo(trimmed, terms)) {
                return Ok(String::new());
            }
            Ok(crate::fork::dropline::traditional(trimmed))
        }
        400 => {
            let json = json.unwrap_or(Value::Null);
            let error = &json["error"];
            let code = error["code"].as_str().or(json["code"].as_str());
            let message = error["message"]
                .as_str()
                .or(json["message"].as_str())
                .unwrap_or_default()
                .to_lowercase();
            if matches!(
                code,
                Some("InvalidFile.AudioLengthError" | "AUDIO_DURATION_TOO_LONG")
            ) || message.contains("too long")
            {
                return Err(Failure::TooLong);
            }
            Err(Failure::Http(400))
        }
        401 | 403 => Err(Failure::KeyRefused(status)),
        429 => Err(Failure::RateLimited),
        status => Err(Failure::Http(status)),
    }
}

pub(super) fn transport_failure(failure: client::Failure) -> Failure {
    match failure {
        client::Failure::Timeout => Failure::Timeout,
        client::Failure::Network(detail) => Failure::Network(detail),
        other => Failure::Network(other.to_string()),
    }
}

/// Sends `body` for `host`, once more after a gateway error or a network
/// failure when [`RETRY_FLOOR`] of `deadline` is left. Each wait is the
/// recording's own, cut to what is left of `deadline`.
pub(super) fn recognize(
    transport: &dyn Transport,
    host: &str,
    key: &str,
    body: Vec<u8>,
    ogg_bytes: usize,
    terms: Option<&str>,
    deadline: Instant,
) -> Result<String, Failure> {
    let url = format!("https://{host}{PATH}");
    send_with_retry(
        transport,
        &url,
        key,
        body,
        ogg_bytes,
        deadline,
        &|status, body| answer(status, body, terms),
    )
}

/// Reads a response's status and body.
pub(super) type Answer<'a> = dyn Fn(u16, &[u8]) -> Result<String, Failure> + 'a;

/// One JSON POST of `body` to `url`, sent once more after a gateway error or
/// a network failure when [`RETRY_FLOOR`] of `deadline` is left.
pub(super) fn send_with_retry(
    transport: &dyn Transport,
    url: &str,
    key: &str,
    body: Vec<u8>,
    ogg_bytes: usize,
    deadline: Instant,
    answer: &Answer<'_>,
) -> Result<String, Failure> {
    for attempt in 1..=2 {
        let wait = timeout(ogg_bytes).min(deadline.saturating_duration_since(Instant::now()));
        if wait.is_zero() {
            return Err(Failure::Timeout);
        }
        let result = transport
            .send(Request {
                method: "POST",
                url,
                bearer: key,
                content_type: Some("application/json"),
                body: body.clone(),
                timeout: wait,
            })
            .map_err(transport_failure)
            .and_then(|response| answer(response.status, &response.body));
        let again = attempt == 1
            && deadline.saturating_duration_since(Instant::now()) >= RETRY_FLOOR
            && result.as_ref().err().is_some_and(Failure::retryable);
        if !again {
            return result;
        }
    }
    Err(Failure::Timeout)
}

/// One read of the models list: a key DashScope accepts answers 200. The
/// error is what the form shows.
pub(super) fn check_key(transport: &dyn Transport, host: &str, key: &str) -> Result<(), String> {
    let url = format!("https://{host}{MODELS_PATH}");
    let unreachable = || "無法連線到 DashScope，請稍後再試".to_owned();
    let response = transport
        .send(Request {
            method: "GET",
            url: &url,
            bearer: key,
            content_type: None,
            body: Vec::new(),
            timeout: CHECK_TIMEOUT,
        })
        .map_err(|_| unreachable())?;
    match response.status {
        200 => Ok(()),
        401 | 403 => Err("金鑰無效".to_owned()),
        _ => Err(unreachable()),
    }
}

/// The streaming and batch models' `parameters.vocabulary`: each word at weight 5, trimmed,
/// without duplicates (compared in lower case), at most 2,000 in order, each at most 64 characters.
#[cfg(test)]
pub(super) fn hotwords(vocabulary: &[String]) -> Option<serde_json::Map<String, Value>> {
    weighted_hotwords(vocabulary, &[])
}

/// [`hotwords`] with the words in `super_words` (compared in lower case) at the super weight.
pub(super) fn weighted_hotwords(
    vocabulary: &[String],
    super_words: &[String],
) -> Option<serde_json::Map<String, Value>> {
    let supers: std::collections::HashSet<String> = super_words
        .iter()
        .map(|word| word.trim().to_lowercase())
        .collect();
    let mut seen = std::collections::HashSet::new();
    let mut words = serde_json::Map::new();
    for term in vocabulary.iter().map(|term| term.trim()) {
        if term.is_empty() || term.chars().count() > MAX_HOTWORD_CHARS {
            continue;
        }
        if words.len() == MAX_HOTWORDS {
            break;
        }
        if seen.insert(term.to_lowercase()) {
            let weight = if supers.contains(&term.to_lowercase()) {
                super::settings::SUPER_WEIGHT
            } else {
                u64::from(HOTWORD_WEIGHT)
            };
            words.insert(term.to_owned(), json!(weight));
        }
    }
    (!words.is_empty()).then_some(words)
}

pub(super) fn base64(bytes: &[u8]) -> String {
    const ALPHABET: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut text = String::with_capacity(bytes.len().div_ceil(3) * 4);
    for chunk in bytes.chunks(3) {
        let group = chunk
            .iter()
            .enumerate()
            .fold(0_u32, |group, (index, byte)| {
                group | u32::from(*byte) << (16 - 8 * index)
            });
        for index in 0..4 {
            if index <= chunk.len() {
                text.push(ALPHABET[(group >> (18 - 6 * index) & 63) as usize] as char);
            } else {
                text.push('=');
            }
        }
    }
    text
}

#[cfg(test)]
mod tests {
    use std::cell::RefCell;
    use std::collections::VecDeque;

    use serde_json::Map;

    use super::*;
    use crate::fork::dropline::client::Response;

    const HOST: &str = "ws-qa1.cn-beijing.maas.aliyuncs.com";

    #[test]
    fn hosts_are_normalized_and_only_beijing_is_accepted() {
        assert_eq!(
            normalized_host(" HTTPS://WS-QA1.cn-beijing.maas.aliyuncs.com/x "),
            HOST
        );
        for host in ["dashscope.aliyuncs.com", HOST] {
            assert!(is_beijing(host), "{host}");
        }
        for host in [
            "dashscope-intl.aliyuncs.com",
            "ws-qa1.cn-hangzhou.maas.aliyuncs.com",
            ".cn-beijing.maas.aliyuncs.com",
            "qa.example.com",
            "ws_qa.cn-beijing.maas.aliyuncs.com",
        ] {
            assert!(!is_beijing(host), "{host}");
        }
    }

    #[test]
    fn terms_join_whole_words_up_to_three_thousand_characters() {
        let words = ["qa-甲", " ", "Dropline"].map(String::from);
        assert_eq!(terms(&words).as_deref(), Some("qa-甲, Dropline"));
        assert_eq!(terms(&[]), None);
        let long: Vec<String> = (0..2_000).map(|_| "qa-字詞".to_owned()).collect();
        let text = terms(&long).unwrap();
        assert!(text.chars().count() <= MAX_TERM_CHARS);
        assert!(text.chars().count() > MAX_TERM_CHARS - 10);
        assert!(text.split(", ").all(|word| word == "qa-字詞"));
    }

    fn unbase64(text: &str) -> Vec<u8> {
        let value = |c: u8| match c {
            b'A'..=b'Z' => c - b'A',
            b'a'..=b'z' => c - b'a' + 26,
            b'0'..=b'9' => c - b'0' + 52,
            b'+' => 62,
            _ => 63,
        };
        let mut bytes = Vec::new();
        for chunk in text.trim_end_matches('=').as_bytes().chunks(4) {
            let group = chunk.iter().enumerate().fold(0_u32, |group, (index, c)| {
                group | u32::from(value(*c)) << (18 - 6 * index)
            });
            for index in 0..chunk.len() - 1 {
                bytes.push((group >> (16 - 8 * index)) as u8);
            }
        }
        bytes
    }

    #[test]
    fn the_body_carries_the_words_and_the_audio() {
        let ogg: Vec<u8> = (0..=255).collect();
        let body = body(&ogg, Some("qa-甲, Dropline"), None).unwrap();
        let json: Value = serde_json::from_slice(&body).unwrap();
        assert_eq!(json["model"], "qwen3-asr-flash");
        assert_eq!(json["stream"], false);
        assert_eq!(json["asr_options"], json!({"enable_itn": true}));
        assert_eq!(json["messages"][0]["role"], "system");
        assert_eq!(
            json["messages"][0]["content"],
            json!([{"type": "text", "text": "qa-甲, Dropline"}])
        );
        assert_eq!(json["messages"][1]["role"], "user");
        let data = json["messages"][1]["content"][0]["input_audio"]["data"]
            .as_str()
            .unwrap();
        let encoded = data.strip_prefix("data:audio/ogg;base64,").unwrap();
        assert_eq!(unbase64(encoded), ogg);
    }

    #[test]
    fn the_body_leaves_out_the_system_message_without_words() {
        let body = body(b"qa", None, None).unwrap();
        let json: Value = serde_json::from_slice(&body).unwrap();
        assert_eq!(json["messages"].as_array().unwrap().len(), 1);
        assert_eq!(json["messages"][0]["role"], "user");
        assert!(json["asr_options"].get("language").is_none());
    }

    #[test]
    fn super_words_weigh_fifty_and_the_rest_five() {
        let words = ["qa-甲", "Dropline", "qa-乙", "DROPLINE"].map(String::from);
        let supers = [" DROPLINE ".to_owned()];
        assert_eq!(
            weighted_hotwords(&words, &supers),
            Some(Map::from_iter([
                ("qa-甲".to_owned(), json!(5)),
                ("Dropline".to_owned(), json!(50)),
                ("qa-乙".to_owned(), json!(5)),
            ]))
        );
        assert_eq!(weighted_hotwords(&[], &supers), None);
    }

    #[test]
    fn qwen3_sends_the_language_only_when_it_is_not_auto() {
        let options = |language: Option<&str>| -> Value {
            let body = body(b"qa", None, language).unwrap();
            serde_json::from_slice::<Value>(&body).unwrap()["asr_options"].clone()
        };
        assert_eq!(
            options(Some("yue")),
            json!({"enable_itn": true, "language": "yue"})
        );
        assert_eq!(options(None), json!({"enable_itn": true}));
    }

    #[test]
    fn a_data_uri_over_ten_mebibytes_is_too_long() {
        assert_eq!(
            body(&vec![0; 7_900_000], None, None).err(),
            Some(Failure::TooLong)
        );
        assert!(body(&vec![0; 10_000], None, None).is_ok());
    }

    #[test]
    fn hotwords_weigh_every_word_five_without_duplicates() {
        let words = [" qa-甲 ", "QA-甲", "", "Dropline"].map(String::from);
        assert_eq!(
            hotwords(&words),
            Some(Map::from_iter([
                ("qa-甲".to_owned(), json!(5)),
                ("Dropline".to_owned(), json!(5)),
            ]))
        );
        assert_eq!(hotwords(&[]), None);
        let many: Vec<String> = (0..2_005).map(|i| format!("qa-詞{i}")).collect();
        let kept = hotwords(&many).unwrap();
        assert_eq!(kept.len(), 2_000);
        assert!(kept.contains_key("qa-詞1999") && !kept.contains_key("qa-詞2000"));
        let long = ["字".repeat(65), "字".repeat(64)];
        assert_eq!(hotwords(&long).unwrap().len(), 1);
    }

    #[test]
    fn failures_that_a_resend_cannot_fix() {
        for failure in [
            Failure::KeyRefused(401),
            Failure::RateLimited,
            Failure::TaskFailed("qa".into()),
            Failure::TooLong,
            Failure::Encoding("qa".into()),
            Failure::NotConfigured,
            Failure::Keychain("qa".into()),
        ] {
            assert!(failure.resend_cannot_help(), "{failure:?}");
        }
        for failure in [
            Failure::Timeout,
            Failure::Network("qa".into()),
            Failure::Http(500),
            Failure::InvalidResponse,
        ] {
            assert!(!failure.resend_cannot_help(), "{failure:?}");
        }
    }

    #[test]
    fn a_task_failure_reads_with_its_code() {
        assert_eq!(
            Failure::TaskFailed("qa-code".into()).to_string(),
            "DashScope 錯誤（qa-code）"
        );
    }

    #[test]
    fn base64_matches_known_vectors() {
        for (bytes, text) in [
            ("", ""),
            ("f", "Zg=="),
            ("fo", "Zm8="),
            ("foo", "Zm9v"),
            ("foobar", "Zm9vYmFy"),
        ] {
            assert_eq!(base64(bytes.as_bytes()), text);
        }
    }

    #[test]
    fn the_timeout_grows_with_the_audio() {
        assert_eq!(timeout(0), Duration::from_secs(10));
        assert_eq!(timeout(30_000), Duration::from_secs(11));
        assert_eq!(timeout(900_000), Duration::from_secs(40));
    }

    fn reply(content: &str, finish_reason: &str, tokens: u64) -> Vec<u8> {
        json!({
            "choices": [{"message": {"content": content}, "finish_reason": finish_reason}],
            "usage": {"completion_tokens": tokens},
        })
        .to_string()
        .into_bytes()
    }

    #[test]
    fn answers_are_trimmed_and_traditional() {
        let body = reply("  软件 Dropline \n", "stop", 5);
        assert_eq!(answer(200, &body, None).unwrap(), "軟件 Dropline");
    }

    #[test]
    fn a_reply_that_used_up_the_output_is_invalid() {
        for body in [
            reply("qa", "length", 5),
            reply("qa", "stop", 4_095),
            br#"{"choices":[{"message":{},"finish_reason":"stop"}]}"#.to_vec(),
            b"not json".to_vec(),
        ] {
            assert_eq!(answer(200, &body, None), Err(Failure::InvalidResponse));
        }
    }

    #[test]
    fn statuses_map_to_failures() {
        for body in [
            r#"{"code":"AUDIO_DURATION_TOO_LONG"}"#,
            r#"{"error":{"code":"InvalidFile.AudioLengthError"}}"#,
            r#"{"message":"The audio is too long"}"#,
        ] {
            assert_eq!(answer(400, body.as_bytes(), None), Err(Failure::TooLong));
        }
        for (status, failure) in [
            (400, Failure::Http(400)),
            (401, Failure::KeyRefused(401)),
            (403, Failure::KeyRefused(403)),
            (429, Failure::RateLimited),
            (500, Failure::Http(500)),
        ] {
            assert_eq!(answer(status, b"{}", None), Err(failure));
        }
    }

    #[test]
    fn an_echo_of_the_words_is_no_speech() {
        let terms = "qa-甲, qa-乙, qa-丙, iPhone, iPad";
        let text = |said: &str| answer(200, &reply(said, "stop", 5), Some(terms));
        assert_eq!(text("qa-甲，qa-乙"), Ok(String::new()));
        assert_eq!(text("iPhone, iPad"), Ok("iPhone, iPad".into()));
        assert_eq!(text("qa-乙、qa-丙、iPhone"), Ok(String::new()));
        assert_eq!(text("qa-甲"), Ok("qa-甲".into()));
        assert_eq!(
            answer(200, &reply("qa-甲，qa-乙", "stop", 5), None),
            Ok("qa-甲，qa-乙".into())
        );
    }

    type Sent = (String, String, String, Option<String>, Duration);

    /// Answers each request with the next scripted result and keeps what was
    /// sent: method, url, bearer, content type, and timeout.
    #[derive(Default)]
    struct Script {
        answers: RefCell<VecDeque<Result<Response, client::Failure>>>,
        sent: RefCell<Vec<Sent>>,
    }

    impl Script {
        fn answer(self, status: u16, body: Vec<u8>) -> Self {
            self.answers.borrow_mut().push_back(Ok(Response {
                status,
                body,
                retry_after: None,
            }));
            self
        }

        fn fail(self, failure: client::Failure) -> Self {
            self.answers.borrow_mut().push_back(Err(failure));
            self
        }
    }

    impl Transport for Script {
        fn send(&self, request: Request<'_>) -> Result<Response, client::Failure> {
            self.sent.borrow_mut().push((
                request.method.to_owned(),
                request.url.to_owned(),
                request.bearer.to_owned(),
                request.content_type.map(str::to_owned),
                request.timeout,
            ));
            self.answers
                .borrow_mut()
                .pop_front()
                .expect("an unscripted request")
        }
    }

    fn ok() -> Vec<u8> {
        reply("qa-文字", "stop", 3)
    }

    fn dictate(script: &Script, deadline: Instant) -> Result<String, Failure> {
        recognize(
            script,
            HOST,
            "sk-qa-key",
            b"{}".to_vec(),
            30_000,
            None,
            deadline,
        )
    }

    fn later() -> Instant {
        Instant::now() + Duration::from_secs(25)
    }

    #[test]
    fn a_dictation_posts_once_to_the_saved_host() {
        let script = Script::default().answer(200, ok());
        assert_eq!(dictate(&script, later()).unwrap(), "qa-文字");
        let sent = script.sent.borrow();
        assert_eq!(sent.len(), 1);
        assert_eq!(
            sent[0],
            (
                "POST".into(),
                format!("https://{HOST}/compatible-mode/v1/chat/completions"),
                "sk-qa-key".into(),
                Some("application/json".into()),
                timeout(30_000),
            )
        );
    }

    #[test]
    fn a_gateway_error_or_network_failure_is_sent_once_more() {
        let script = Script::default()
            .answer(502, b"{}".to_vec())
            .answer(200, ok());
        assert_eq!(dictate(&script, later()).unwrap(), "qa-文字");
        assert_eq!(script.sent.borrow().len(), 2);
        let script = Script::default()
            .fail(client::Failure::Network("qa".into()))
            .answer(200, ok());
        assert_eq!(dictate(&script, later()).unwrap(), "qa-文字");
        assert_eq!(script.sent.borrow().len(), 2);
    }

    #[test]
    fn refusals_timeouts_and_rate_limits_are_not_resent() {
        let script = Script::default().answer(401, b"{}".to_vec());
        assert_eq!(dictate(&script, later()), Err(Failure::KeyRefused(401)));
        assert_eq!(script.sent.borrow().len(), 1);
        let script = Script::default().answer(429, b"{}".to_vec());
        assert_eq!(dictate(&script, later()), Err(Failure::RateLimited));
        assert_eq!(script.sent.borrow().len(), 1);
        let script = Script::default().fail(client::Failure::Timeout);
        assert_eq!(dictate(&script, later()), Err(Failure::Timeout));
        assert_eq!(script.sent.borrow().len(), 1);
    }

    #[test]
    fn no_retry_with_less_than_five_seconds_left() {
        let script = Script::default().answer(502, b"{}".to_vec());
        let deadline = Instant::now() + Duration::from_secs(4);
        assert_eq!(dictate(&script, deadline), Err(Failure::Http(502)));
        assert_eq!(script.sent.borrow().len(), 1);
    }

    #[test]
    fn a_past_deadline_sends_nothing() {
        let script = Script::default();
        let deadline = Instant::now() - Duration::from_secs(1);
        assert_eq!(dictate(&script, deadline), Err(Failure::Timeout));
        assert!(script.sent.borrow().is_empty());
    }

    #[test]
    fn the_key_check_reads_the_models_list() {
        let script = Script::default().answer(200, b"{}".to_vec());
        assert_eq!(check_key(&script, HOST, "sk-qa-key"), Ok(()));
        let sent = script.sent.borrow();
        assert_eq!(sent[0].0, "GET");
        assert_eq!(
            sent[0].1,
            format!("https://{HOST}/compatible-mode/v1/models")
        );
        drop(sent);
        for status in [401, 403] {
            let script = Script::default().answer(status, b"{}".to_vec());
            assert_eq!(
                check_key(&script, HOST, "sk-qa-key"),
                Err("金鑰無效".into())
            );
        }
        let unreachable = Err("無法連線到 DashScope，請稍後再試".to_owned());
        let script = Script::default().answer(500, b"{}".to_vec());
        assert_eq!(check_key(&script, HOST, "sk-qa-key"), unreachable);
        let script = Script::default().fail(client::Failure::Network("qa".into()));
        assert_eq!(check_key(&script, HOST, "sk-qa-key"), unreachable);
    }

    #[test]
    fn failure_reasons_read_as_settings_shows_them() {
        for (failure, text) in [
            (Failure::NotConfigured, "找不到 API 金鑰"),
            (Failure::Keychain("qa".into()), "讀不到鑰匙圈的金鑰：qa"),
            (Failure::KeyRefused(401), "金鑰被拒（HTTP 401）"),
            (Failure::RateLimited, "請求太頻繁（HTTP 429）"),
            (Failure::Http(500), "HTTP 500"),
            (Failure::Timeout, "逾時"),
            (Failure::Network("qa".into()), "網路錯誤：qa"),
            (Failure::InvalidResponse, "回應格式錯誤"),
            (Failure::TooLong, "錄音超過上限"),
            (Failure::Encoding("qa".into()), "編碼失敗：qa"),
        ] {
            assert_eq!(failure.to_string(), text);
        }
    }

    /// The host and key a live test uses; only their presence is ever shown.
    fn live_key() -> Option<(String, String)> {
        let Ok(key) = std::env::var("DASHSCOPE_API_KEY") else {
            println!("skipped: DASHSCOPE_API_KEY is not set");
            return None;
        };
        let host = std::env::var("DASHSCOPE_HOST").unwrap_or_else(|_| PUBLIC_HOST.into());
        Some((normalized_host(&host), key.trim().to_owned()))
    }

    /// The clip `QWEN3_LIVE_WAV` names (16 kHz mono 16-bit), as it is sent.
    fn live_clip() -> Vec<u8> {
        let path = std::env::var("QWEN3_LIVE_WAV").expect("QWEN3_LIVE_WAV names a WAV");
        let mut reader = hound::WavReader::open(path).unwrap();
        let samples: Vec<f32> = reader
            .samples::<i16>()
            .map(|sample| f32::from(sample.unwrap()) / 32_768.0)
            .collect();
        let kept = crate::fork::dropline::audio::shorten_pauses(&samples);
        crate::fork::dropline::audio::ogg_opus(&kept).unwrap()
    }

    fn live_dictate(
        host: &str,
        key: &str,
        terms: Option<&str>,
        language: Option<&str>,
    ) -> Result<String, Failure> {
        let ogg = live_clip();
        let body = body(&ogg, terms, language).unwrap();
        let started = Instant::now();
        let result = recognize(&client::Http, host, key, body, ogg.len(), terms, later());
        println!(
            "result: {} in {} ms ({} Ogg bytes)",
            result
                .as_ref()
                .map_or_else(|failure| failure.to_string(), |_| "ok".into()),
            started.elapsed().as_millis(),
            ogg.len()
        );
        result
    }

    #[test]
    #[ignore = "needs DASHSCOPE_API_KEY and QWEN3_LIVE_WAV"]
    fn live_qwen3_transcribes_a_recording() {
        let Some((host, key)) = live_key() else {
            return;
        };
        let text = live_dictate(&host, &key, None, None).unwrap();
        println!("text length: {}", text.chars().count());
        let expect = std::env::var("QWEN3_LIVE_EXPECT").unwrap_or_else(|_| "測試".into());
        assert!(!text.is_empty());
        assert!(text.contains(&expect), "the text lacks the expected words");
    }

    #[test]
    #[ignore = "needs DASHSCOPE_API_KEY"]
    fn live_qwen3_accepts_the_key_and_refuses_a_fake_one() {
        let Some((host, key)) = live_key() else {
            return;
        };
        assert_eq!(check_key(&client::Http, &host, &key), Ok(()));
        assert_eq!(
            check_key(&client::Http, &host, "sk-qa-invalid"),
            Err("金鑰無效".into())
        );
    }

    #[test]
    #[ignore = "needs DASHSCOPE_API_KEY and QWEN3_LIVE_WAV"]
    fn live_qwen3_reads_the_words_from_the_system_message() {
        let Some((host, key)) = live_key() else {
            return;
        };
        let words = ["qa-珺珺", "Dropline"].map(String::from);
        let terms = terms(&words);
        let result = live_dictate(&host, &key, terms.as_deref(), None);
        assert!(result.is_ok(), "the server refused the system message");
    }

    #[test]
    #[ignore = "needs DASHSCOPE_API_KEY and QWEN3_LIVE_WAV"]
    fn live_qwen3_accepts_the_language() {
        let Some((host, key)) = live_key() else {
            return;
        };
        let result = live_dictate(&host, &key, None, Some("zh"));
        assert!(
            result.is_ok(),
            "the server refused asr_options.language: {result:?}"
        );
    }
}
