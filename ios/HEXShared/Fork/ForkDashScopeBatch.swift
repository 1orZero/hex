import Foundation

/// The batch model's wire format: one HTTPS request holding the whole recording, answered with
/// its text. `words` and the language hint are the streaming model's.
nonisolated enum ForkDashScopeBatch {
    static let model = ForkDashScopeModel.batch.rawValue
    static let path = "/api/v1/services/aigc/multimodal-generation/generation"
    /// The model takes 5 minutes; Derek Voice stops at 298 s.
    static let maxKeptSeconds = 298
    static let retryFloor: Duration = .seconds(5)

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
        request.setValue("disable", forHTTPHeaderField: "X-DashScope-SSE")
        request.httpBody = body(audio: audio, words: words, settings: settings)
        return request
    }

    /// `keep_dialect` is always on, as for the stream. No `disfluency_removal_enabled` (the
    /// model doesn't list it) and no text before the cursor.
    static func body(audio: Data, words: ForkDashScopeWords, settings: ForkDashScopeSettings) -> Data {
        var parameters: [String: Any] = [
            "format": "opus",
            "sample_rate": "16000",
            "keep_dialect": true,
        ]
        let hotwords = words.hotwords
        if !hotwords.isEmpty { parameters["vocabulary"] = hotwords }
        if !settings.vocabularyID.isEmpty { parameters["vocabulary_id"] = settings.vocabularyID }
        if let hint = settings.language.streamHint { parameters["language_hints"] = [hint] }
        let message: [String: Any] = [
            "role": "user",
            "content": [["type": "input_audio", "input_audio": ["data": "data:audio/ogg;base64,\(audio.base64EncodedString())"]]],
        ]
        let body: [String: Any] = [
            "model": model,
            "input": ["messages": [message]],
            "parameters": parameters,
        ]
        return (try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
    }

    /// 10 s plus 1 ms for every 30 bytes of Ogg, as Derek Voice waits for its Flash requests.
    static func timeout(bytes: Int) -> Duration {
        .seconds(10) + .milliseconds(bytes / 30)
    }

    /// The answer of a response; DashScope's own message is never kept.
    static func answer(data: Data, status: Int) throws -> ForkDashScopeAnswer {
        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        switch status {
        case 200:
            guard let text = (body?["output"] as? [String: Any])?["text"] as? String else {
                throw ForkDashScopeFailure.invalidResponse
            }
            return ForkDashScopeAnswer(text: ForkDroplineClient.traditionalChinese(text.trimmingCharacters(in: .whitespacesAndNewlines)))
        case 400:
            let code = body?["code"] as? String
            let message = (body?["message"] as? String)?.lowercased() ?? ""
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
        var remaining = limit
        for attempt in 1...2 {
            let wait = min(timeout(bytes: audio.count), remaining)
            let built = try request(host: host, key: key, audio: audio, words: words, settings: settings, timeout: wait)
            do {
                return try await forkDashScope(within: wait, clock: clock) {
                    let (data, response) = try await http.send(built)
                    return try answer(data: data, status: response.statusCode)
                }
            } catch {
                if error is CancellationError { throw error }
                var failure = error as? ForkDashScopeFailure ?? .network
                if let urlError = error as? URLError {
                    if urlError.code == .cancelled { throw CancellationError() }
                    if urlError.code == .timedOut { failure = .timeout }
                }
                remaining = limit - started.duration(to: .now)
                guard attempt == 1, failure.isRetryable, remaining >= retryFloor else { throw failure }
            }
        }
        throw ForkDashScopeFailure.network
    }
}

extension ForkDashScopeFailure {
    fileprivate var isRetryable: Bool {
        switch self {
        case .http(let status): [502, 503, 504].contains(status)
        case .network: true
        default: false
        }
    }
}
