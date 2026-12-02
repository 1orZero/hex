import XCTest
@testable import HEX

final class ForkDashScopeBatchTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!
    private var settings: ForkDashScopeSettings!
    private var http: FakeDroplineHTTP!
    private var clock: FakeDroplineClock!
    private var secrets: FakeDashScopeSecrets!
    private var connector: FakeDashScopeConnector!
    private let url = URL(fileURLWithPath: "/qa.wav")

    override func setUp() {
        super.setUp()
        suiteName = "qa-fork-dashscope-batch-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        settings = ForkDashScopeSettings(defaults: defaults)
        http = FakeDroplineHTTP()
        clock = FakeDroplineClock(now: Date(timeIntervalSince1970: 1_800_000_000))
        secrets = FakeDashScopeSecrets()
        connector = FakeDashScopeConnector()
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func makeRecognition(handoff: ForkDashScopeHandoff = ForkDashScopeHandoff()) -> ForkDashScopeRecognition {
        settings.isEnabled = true
        settings.model = .batch
        secrets.stored = "sk-qa-key"
        var recognition = ForkDashScopeRecognition(
            settings: settings,
            secrets: secrets,
            http: http,
            connector: connector,
            clock: clock,
            handoff: handoff
        )
        recognition.encodeBatch = { _ in Data(repeating: 7, count: 7_000) }
        recognition.seconds = { _ in 5 }
        return recognition
    }

    private func answer(_ text: String) -> FakeDroplineHTTP.Handler {
        FakeDroplineHTTP.json(200, ["output": ["text": text], "usage": ["input_tokens": 1]])
    }

    private func recognize(_ recognition: ForkDashScopeRecognition, budget: Duration = .seconds(20)) async throws -> ForkDashScopeResult<String> {
        try await recognition.recognize(url, hints: [], budget: budget) { "qa-local" }
    }

    private func parse(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: - Settings

    func testModelDefaultsToTheStreamAndReadsUnknownValuesAsTheStream() {
        XCTAssertEqual(settings.model, .stream)
        XCTAssertNil(defaults.object(forKey: "fork.dashscope.model"))
        defaults.set("qa-unknown", forKey: "fork.dashscope.model")
        XCTAssertEqual(settings.model, .stream)
        settings.model = .batch
        XCTAssertEqual(settings.model, .batch)
        XCTAssertEqual(defaults.string(forKey: "fork.dashscope.model"), "qwen-audio-3.1-asr-flash")
    }

    func testClearRemovesTheModel() {
        settings.model = .batch
        settings.clear()
        XCTAssertNil(defaults.object(forKey: "fork.dashscope.model"))
    }

    // MARK: - Live words

    @MainActor
    func testTheBatchModelGetsAQuietSourceThatNeverConnects() throws {
        let recognition = makeRecognition()
        let source = try XCTUnwrap(ForkDashScopeLiveWords.source(sampleRate: 16_000, recognition: recognition, hints: []))
        XCTAssertTrue(source is ForkDashScopeQuietSource)
        var updates = 0
        var failures = 0
        source.onUpdate = { _ in updates += 1 }
        source.onFailure = { _ in failures += 1 }
        for _ in 0..<10 {
            source.append(Data(repeating: 1, count: 3_200))
        }
        source.stop()
        XCTAssertEqual(connector.connects, 0)
        XCTAssertEqual(updates, 0)
        XCTAssertEqual(failures, 0)
        XCTAssertTrue(http.requests.isEmpty)
        XCTAssertNil(recognition.handoff.take(matching: nil))
    }

    @MainActor
    func testWithoutAKeyTheBatchModelGivesNoSource() {
        let recognition = makeRecognition()
        secrets.stored = nil
        XCTAssertNil(ForkDashScopeLiveWords.source(sampleRate: 16_000, recognition: recognition, hints: []))
    }

    // MARK: - Request

    func testBodyCarriesTheAudioTheWordsAndTheLanguage() throws {
        settings.language = .en
        settings.vocabularyID = "vocab-qa-0000"
        let audio = Data((0..<255).map(UInt8.init))
        let words = ForkDashScopeWords(all: ["qa-super", "qa-hint"], superWords: ["qa-super"])
        let body = try parse(ForkDashScopeBatch.body(audio: audio, words: words, settings: settings))
        XCTAssertEqual(body["model"] as? String, "qwen-audio-3.1-asr-flash")
        let messages = try XCTUnwrap((body["input"] as? [String: Any])?["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.count, 1)
        XCTAssertEqual(messages[0]["role"] as? String, "user")
        let content = try XCTUnwrap(messages[0]["content"] as? [[String: Any]])
        XCTAssertEqual(content[0]["type"] as? String, "input_audio")
        let data = try XCTUnwrap((content[0]["input_audio"] as? [String: Any])?["data"] as? String)
        let prefix = "data:audio/ogg;base64,"
        XCTAssertTrue(data.hasPrefix(prefix))
        XCTAssertEqual(Data(base64Encoded: String(data.dropFirst(prefix.count))), audio)
        let parameters = try XCTUnwrap(body["parameters"] as? [String: Any])
        XCTAssertEqual(parameters["format"] as? String, "opus")
        XCTAssertEqual(parameters["sample_rate"] as? String, "16000")
        XCTAssertEqual(parameters["keep_dialect"] as? Bool, true)
        let vocabulary = try XCTUnwrap(parameters["vocabulary"] as? [String: Int])
        XCTAssertEqual(vocabulary, ["qa-super": 50, "qa-hint": 5])
        XCTAssertEqual(parameters["vocabulary_id"] as? String, "vocab-qa-0000")
        XCTAssertEqual(parameters["language_hints"] as? [String], ["en"])
    }

    func testBodyLeavesOutWhatIsNotSet() throws {
        settings.disfluencyRemoval = true
        for language in [ForkDashScopeLanguage.auto, .yue] {
            settings.language = language
            let body = try parse(ForkDashScopeBatch.body(audio: Data([1]), words: ForkDashScopeWords(all: [], superWords: []), settings: settings))
            let parameters = try XCTUnwrap(body["parameters"] as? [String: Any])
            XCTAssertNil(parameters["vocabulary"])
            XCTAssertNil(parameters["vocabulary_id"])
            XCTAssertNil(parameters["language_hints"])
            XCTAssertNil(parameters["disfluency_removal_enabled"])
            XCTAssertNil(parameters["speaker_diarization_enabled"])
        }
    }

    func testRequestGoesToTheSavedBeijingHost() throws {
        let request = try ForkDashScopeBatch.request(
            host: "ws-qa1.cn-beijing.maas.aliyuncs.com",
            key: "sk-qa-key",
            audio: Data([1]),
            words: ForkDashScopeWords(all: [], superWords: []),
            settings: settings,
            timeout: .seconds(12)
        )
        XCTAssertEqual(request.url?.absoluteString, "https://ws-qa1.cn-beijing.maas.aliyuncs.com/api/v1/services/aigc/multimodal-generation/generation")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sk-qa-key")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-DashScope-SSE"), "disable")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(request.timeoutInterval, 12)
        XCTAssertEqual(request.cachePolicy, .reloadIgnoringLocalCacheData)
    }

    func testTimeoutGrowsWithTheAudio() {
        XCTAssertEqual(ForkDashScopeBatch.timeout(bytes: 0), .seconds(10))
        XCTAssertEqual(ForkDashScopeBatch.timeout(bytes: 30_000), .seconds(11))
        XCTAssertEqual(ForkDashScopeBatch.timeout(bytes: 900_000), .seconds(40))
    }

    // MARK: - Response

    private func json(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
    }

    func testAnswerIsReadFromOutputTextInTraditionalChinese() throws {
        let answer = try ForkDashScopeBatch.answer(data: json(["output": ["text": " 软件 Dropline\n"]]), status: 200)
        XCTAssertEqual(answer.text, "軟件 Dropline")
    }

    func testStatusesMapToFailures() {
        func failure(_ status: Int, _ body: [String: Any] = [:]) -> ForkDashScopeFailure? {
            do {
                _ = try ForkDashScopeBatch.answer(data: json(body), status: status)
                return nil
            } catch {
                return error as? ForkDashScopeFailure
            }
        }
        XCTAssertEqual(failure(200, ["output": [:]]), .invalidResponse)
        XCTAssertEqual(failure(200, ["output": ["text": 5]]), .invalidResponse)
        XCTAssertEqual(failure(200), .invalidResponse)
        XCTAssertEqual(failure(400, ["code": "InvalidFile.AudioLengthError", "message": "qa"]), .tooLong)
        XCTAssertEqual(failure(400, ["code": "AUDIO_DURATION_TOO_LONG", "message": "qa"]), .tooLong)
        XCTAssertEqual(failure(400, ["code": "qa", "message": "The audio is too long"]), .tooLong)
        XCTAssertEqual(failure(400, ["code": "InvalidParameter", "message": "qa"]), .http(status: 400))
        XCTAssertEqual(failure(401), .keyRefused(status: 401))
        XCTAssertEqual(failure(403), .keyRefused(status: 403))
        XCTAssertEqual(failure(429), .rateLimited)
        XCTAssertEqual(failure(500), .http(status: 500))
    }

    // MARK: - Dictation

    func testABatchDictationSendsOneRequestAndNoSocket() async throws {
        http.enqueue(answer("qa-软件"))
        let result = try await recognize(makeRecognition())
        guard case .dashScope(let heard) = result else { return XCTFail("expected Qwen") }
        XCTAssertEqual(heard.text, "qa-軟件")
        XCTAssertEqual(http.requests.count, 1)
        XCTAssertEqual(connector.connects, 0)
        XCTAssertNil(settings.lastFallback)
        let body = try parse(try XCTUnwrap(http.requests[0].httpBody))
        XCTAssertEqual(body["model"] as? String, "qwen-audio-3.1-asr-flash")
    }

    func testAParkedStreamIsDroppedNotUsed() async throws {
        let handoff = ForkDashScopeHandoff()
        let parked = Task<ForkDashScopeAnswer, Error> {
            try await Task.sleep(for: .seconds(3_600))
            return ForkDashScopeAnswer(text: "qa-stream")
        }
        handoff.park(.init(answer: parked, fedSeconds: 5, recording: .init(frames: 80_000, head: Data()), at: .now))
        http.enqueue(answer("qa-batch"))
        let result = try await recognize(makeRecognition(handoff: handoff))
        guard case .dashScope(let heard) = result else { return XCTFail("expected Qwen") }
        XCTAssertEqual(heard.text, "qa-batch")
        await FakeDashScopeSocket.eventually("the parked task is cancelled") { parked.isCancelled }
        XCTAssertNil(handoff.take(matching: nil))
    }

    func testA502IsRetriedOnceThenAnswers() async throws {
        http.enqueue(FakeDroplineHTTP.json(502, [:]))
        http.enqueue(answer("qa-second"))
        let result = try await recognize(makeRecognition())
        guard case .dashScope(let heard) = result else { return XCTFail("expected Qwen") }
        XCTAssertEqual(heard.text, "qa-second")
        XCTAssertEqual(http.requests.count, 2)
        XCTAssertNil(settings.lastFallback)
    }

    func testANetworkFailureIsRetriedOnce() async throws {
        http.enqueue { _ in throw URLError(.notConnectedToInternet) }
        http.enqueue(answer("qa-second"))
        let result = try await recognize(makeRecognition())
        guard case .dashScope(let heard) = result else { return XCTFail("expected Qwen") }
        XCTAssertEqual(heard.text, "qa-second")
        XCTAssertEqual(http.requests.count, 2)
    }

    func testARetryThatFailsAgainFallsBack() async throws {
        http.enqueue(FakeDroplineHTTP.json(503, [:]))
        http.enqueue(FakeDroplineHTTP.json(504, [:]))
        let result = try await recognize(makeRecognition())
        guard case .local(_, let fallback) = result else { return XCTFail("expected local") }
        XCTAssertEqual(fallback, .http(status: 504))
        XCTAssertEqual(http.requests.count, 2)
    }

    func testA429IsNotRetriedAndFallsBack() async throws {
        http.enqueue(FakeDroplineHTTP.json(429, [:]))
        http.enqueue(answer("qa-unused"))
        let result = try await recognize(makeRecognition())
        guard case .local(let text, let fallback) = result else { return XCTFail("expected local") }
        XCTAssertEqual(text, "qa-local")
        XCTAssertEqual(fallback, .rateLimited)
        XCTAssertEqual(http.requests.count, 1)
        XCTAssertEqual(settings.lastFallback?.reason, "請求太頻繁（HTTP 429）")
    }

    func testARefusedKeyAndAServerErrorFallBackWithoutRetry() async throws {
        http.enqueue(FakeDroplineHTTP.json(401, [:]))
        let refused = try await recognize(makeRecognition())
        guard case .local(_, let keyFailure) = refused else { return XCTFail("expected local") }
        XCTAssertEqual(keyFailure, .keyRefused(status: 401))
        http.enqueue(FakeDroplineHTTP.json(500, [:]))
        let broken = try await recognize(makeRecognition())
        guard case .local(_, let serverFailure) = broken else { return XCTFail("expected local") }
        XCTAssertEqual(serverFailure, .http(status: 500))
        XCTAssertEqual(http.requests.count, 2)
    }

    func testNoRetryWithLessThanFiveSecondsLeft() async throws {
        http.enqueue(FakeDroplineHTTP.json(502, [:]))
        http.enqueue(answer("qa-unused"))
        let result = try await recognize(makeRecognition(), budget: .seconds(4))
        guard case .local(_, let fallback) = result else { return XCTFail("expected local") }
        XCTAssertEqual(fallback, .http(status: 502))
        XCTAssertEqual(http.requests.count, 1)
    }

    func testATimeoutFallsBack() async throws {
        http.enqueue(FakeDroplineHTTP.hang)
        clock.timesOut = true
        let result = try await recognize(makeRecognition())
        guard case .local(_, let fallback) = result else { return XCTFail("expected local") }
        XCTAssertEqual(fallback, .timeout)
        XCTAssertEqual(settings.lastFallback?.reason, "逾時")
        XCTAssertEqual(http.requests.count, 1)
    }

    func testAURLSessionTimeoutFallsBackWithoutRetry() async throws {
        http.enqueue { _ in throw URLError(.timedOut) }
        http.enqueue(answer("qa-unused"))
        let result = try await recognize(makeRecognition())
        guard case .local(_, let fallback) = result else { return XCTFail("expected local") }
        XCTAssertEqual(fallback, .timeout)
        XCTAssertEqual(http.requests.count, 1)
    }

    func testAnExpiredBudgetSendsNothing() async throws {
        http.enqueue(answer("qa-unused"))
        let result = try await recognize(makeRecognition(), budget: .zero)
        guard case .local(_, let fallback) = result else { return XCTFail("expected local") }
        XCTAssertEqual(fallback, .timeout)
        XCTAssertTrue(http.requests.isEmpty)
    }

    func testTooLongToEncodeSendsNothing() async throws {
        var recognition = makeRecognition()
        recognition.encodeBatch = { _ in throw ForkDroplineFailure.tooLong }
        let result = try await recognize(recognition)
        guard case .local(_, let fallback) = result else { return XCTFail("expected local") }
        XCTAssertEqual(fallback, .tooLong)
        XCTAssertEqual(settings.lastFallback?.reason, "錄音超過上限")
        XCTAssertTrue(http.requests.isEmpty)
        recognition.encodeBatch = { _ in throw URLError(.cannotDecodeRawData) }
        let other = try await recognize(recognition)
        guard case .local(_, let encoding) = other else { return XCTFail("expected local") }
        XCTAssertEqual(encoding, .encoding)
        XCTAssertTrue(http.requests.isEmpty)
    }

    func testAnEmptyAnswerMeansNoSpeech() async throws {
        http.enqueue(answer(""))
        let local = BatchRoutingTranscriber()
        let unconfiguredDropline = ForkDroplineRecognition(settings: ForkDroplineSettings(defaults: defaults), secrets: FakeDroplineSecrets())
        do {
            _ = try await local.transcribePreferringDropline(url, vocabulary: [], dashScope: makeRecognition(), dropline: unconfiguredDropline)
            XCTFail("expected no speech")
        } catch {
            XCTAssertTrue((error as? NoSpeechError)?.meansNoSpeech ?? false)
        }
        let calls = await local.calls
        XCTAssertEqual(calls, 0)
        XCTAssertNil(settings.lastFallback)
    }

    func testCancellationThrowsAndRecordsNoFallback() async {
        http.enqueue(FakeDroplineHTTP.hang)
        let recognition = makeRecognition()
        let url = url
        let task = Task { try await recognition.recognize(url, hints: [], budget: .seconds(20)) { "qa-local" } }
        await FakeDashScopeSocket.eventually("request sent") { self.http.requests.count == 1 }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertNil(settings.lastFallback)
    }
}

private actor BatchRoutingTranscriber: LocalTranscribing {
    nonisolated let engine: DictationEngine = .appleSpeech
    let languageName = "English"
    private(set) var calls = 0

    func prepare(progressHandler: @escaping @Sendable (ModelPreparationProgress) -> Void) async throws {}

    func transcribe(_ audioURL: URL) async throws -> String {
        calls += 1
        return "qa-local"
    }
}
