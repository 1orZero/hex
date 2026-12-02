import Foundation

/// The `qwen3-asr-flash` wire format: one OpenAI-compatible chat completion holding the whole
/// recording, answered with its text. The dictionary can only be text here (no weights, no
/// precompiled vocabulary ID), so it goes in a system message.
nonisolated enum ForkDashScopeQwen3 {
    static let model = ForkDashScopeModel.qwen3.rawValue
    static let path = "/compatible-mode/v1/chat/completions"
    /// The longest Data URI the model takes.
    static let maxURIBytes = 10 * 1_048_576
    /// The system message holds at most this many characters of words.
    static let maxTermCharacters = 3_000
    /// A reply that fills the model's whole output budget is the model repeating itself.
    static let maxCompletionTokens = 4_095
    static let retryFloor: Duration = .seconds(5)

    /// The words as one text, `", "` between them, in order (super words come first), whole
    /// words only; nil when there are none.
    static func terms(_ words: ForkDashScopeWords) -> String? {
        var picked: [String] = []
        var length = 0
        for word in words.all {
            let added = word.count + (picked.isEmpty ? 0 : 2)
            guard length + added <= maxTermCharacters else { break }
            picked.append(word)
            length += added
        }
        return picked.isEmpty ? nil : picked.joined(separator: ", ")
    }

    /// Throws `tooLong` when the Data URI passes `maxURIBytes`.
    static func body(audio: Data, words: ForkDashScopeWords, settings: ForkDashScopeSettings) throws -> Data {
        let uri = "data:audio/ogg;base64,\(audio.base64EncodedString())"
        guard uri.utf8.count <= maxURIBytes else { throw ForkDashScopeFailure.tooLong }
        var messages: [[String: Any]] = []
        if let terms = terms(words) {
            messages.append(["role": "system", "content": [["type": "text", "text": terms]]])
        }
        messages.append(["role": "user", "content": [["type": "input_audio", "input_audio": ["data": uri]]]])
        var options: [String: Any] = ["enable_itn": true]
        if settings.language != .auto { options["language"] = settings.language.rawValue }
        let body: [String: Any] = [
            "model": model,
            "messages": messages,
            "stream": false,
            "asr_options": options,
        ]
        return (try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
    }

    static func request(
        host: String,
        key: String,
        audio: Data,
        words: ForkDashScopeWords,
        settings: ForkDashScopeSettings,
        timeout: Duration
    ) throws -> URLRequest {
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.path = path
        guard let url = components.url else { throw ForkDashScopeFailure.notConfigured }
        let (seconds, attoseconds) = timeout.components
        var request = URLRequest(url: url, timeoutInterval: Double(seconds) + Double(attoseconds) / 1e18)
        request.httpMethod = "POST"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try body(audio: audio, words: words, settings: settings)
        return request
    }

    /// 10 s plus 1 ms for every 30 bytes of Ogg, as the batch model waits.
    static func timeout(bytes: Int) -> Duration {
        .seconds(10) + .milliseconds(bytes / 30)
    }

    /// A reply that is only words of the dictionary, in their order: the model heard no speech
    /// and read the system message back. Two words count only from the start of the dictionary,
    /// since two words from the middle (iPhone, iPad) may be what was said.
    static func isEcho(_ text: String, of terms: String) -> Bool {
        let key = { (piece: String) in piece.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)).lowercased() }
        let known = terms.components(separatedBy: ", ").map(key)
        let pieces = text.components(separatedBy: CharacterSet(charactersIn: ",，、;；\n")).map(key).filter { !$0.isEmpty }
        guard pieces.count >= 2, pieces.count <= known.count else { return false }
        if pieces.count == 2 { return pieces == Array(known.prefix(2)) }
        return (0...(known.count - pieces.count)).contains { Array(known[$0..<$0 + pieces.count]) == pieces }
    }

    /// The answer of a response; DashScope's own message is never kept. A reply that hit the
    /// output limit is `invalidResponse`; an echo of `terms` is an empty answer (no speech).
    static func answer(data: Data, status: Int, terms: String? = nil) throws -> ForkDashScopeAnswer {
        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        switch status {
        case 200:
            guard let choice = (body?["choices"] as? [[String: Any]])?.first,
                  let text = (choice["message"] as? [String: Any])?["content"] as? String else {
                throw ForkDashScopeFailure.invalidResponse
            }
            let completionTokens = ((body?["usage"] as? [String: Any])?["completion_tokens"] as? NSNumber)?.intValue ?? 0
            if choice["finish_reason"] as? String == "length" || completionTokens >= maxCompletionTokens {
                throw ForkDashScopeFailure.invalidResponse
            }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let terms, isEcho(trimmed, of: terms) { return ForkDashScopeAnswer(text: "") }
            return ForkDashScopeAnswer(text: ForkDroplineClient.traditionalChinese(trimmed))
        case 400:
            let error = body?["error"] as? [String: Any]
            let code = error?["code"] as? String ?? body?["code"] as? String
            let message = (error?["message"] as? String ?? body?["message"] as? String)?.lowercased() ?? ""
            if ["InvalidFile.AudioLengthError", "AUDIO_DURATION_TOO_LONG"].contains(code) || message.contains("too long") {
                throw ForkDashScopeFailure.tooLong
            }
            throw ForkDashScopeFailure.http(status: status)
        case 401, 403:
            throw ForkDashScopeFailure.keyRefused(status: status)
        case 429:
            throw ForkDashScopeFailure.rateLimited
        default:
            throw ForkDashScopeFailure.http(status: status)
        }
    }

    /// One request; a 502, 503, 504 or a network error is sent once more when `retryFloor` is
    /// left. A timeout, 429, a refused key and a too long recording are not retried.
    static func recognize(
        audio: Data,
        words: ForkDashScopeWords,
        settings: ForkDashScopeSettings,
        host: String,
        key: String,
        http: any ForkDroplineHTTP,
        clock: any ForkDroplineClock,
        within limit: Duration
    ) async throws -> ForkDashScopeAnswer {
        let started = ContinuousClock.now
        let terms = terms(words)
        var remaining = limit
        for attempt in 1...2 {
            let wait = min(timeout(bytes: audio.count), remaining)
            guard wait > .zero else { throw ForkDashScopeFailure.timeout }
            let built = try request(host: host, key: key, audio: audio, words: words, settings: settings, timeout: wait)
            do {
                return try await forkDashScope(within: wait, clock: clock) {
                    let (data, response) = try await http.send(built)
                    return try answer(data: data, status: response.statusCode, terms: terms)
                }
            } catch {
                if error is CancellationError || Task.isCancelled { throw CancellationError() }
                var failure = error as? ForkDashScopeFailure ?? .network
                if (error as? URLError)?.code == .timedOut { failure = .timeout }
                remaining = limit - started.duration(to: .now)
                guard attempt == 1, failure.isRetryable, remaining >= retryFloor else { throw failure }
            }
        }
        throw ForkDashScopeFailure.network
    }
}
