import AVFAudio
import XCTest
@testable import HEX

final class ForkDashScopeQwen3Tests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!
    private var settings: ForkDashScopeSettings!
    private var http: FakeDroplineHTTP!
    private var clock: FakeDroplineClock!
    private var secrets: FakeDashScopeSecrets!
    private var connector: FakeDashScopeConnector!
    private let url = URL(fileURLWithPath: "/qa.wav")
    private let noWords = ForkDashScopeWords(all: [], superWords: [])

    override func setUp() {
        super.setUp()
        suiteName = "qa-fork-dashscope-qwen3-\(UUID().uuidString)"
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
        settings.model = .qwen3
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

    private func answer(_ text: String, completionTokens: Int = 12, finishReason: String = "stop") -> FakeDroplineHTTP.Handler {
        FakeDroplineHTTP.json(200, response(text, completionTokens: completionTokens, finishReason: finishReason))
    }

    private func response(_ text: String, completionTokens: Int = 12, finishReason: String = "stop") -> [String: Any] {
        [
            "choices": [["message": ["role": "assistant", "content": text], "finish_reason": finishReason]],
            "usage": ["completion_tokens": completionTokens, "prompt_tokens": 90],
        ]
    }

    private func recognize(_ recognition: ForkDashScopeRecognition, budget: Duration = .seconds(20)) async throws -> ForkDashScopeResult<String> {
        try await recognition.recognize(url, hints: [], budget: budget) { "qa-local" }
    }

    private func parse(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func json(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
    }

    private func systemText(_ body: [String: Any]) throws -> String? {
        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        guard messages.first?["role"] as? String == "system" else { return nil }
        let content = try XCTUnwrap(messages[0]["content"] as? [[String: Any]])
        XCTAssertEqual(content.count, 1)
        XCTAssertEqual(content[0]["type"] as? String, "text")
        return content[0]["text"] as? String
    }

    // MARK: - Settings

    func testTheModelMenuHasThreeEntriesAndTheStreamStaysTheDefault() {
        XCTAssertEqual(ForkDashScopeModel.allCases, [.stream, .batch, .qwen3])
        XCTAssertEqual(ForkDashScopeModel.allCases.map(\.title), ["Qwen-Audio 3.1 串流", "Qwen-Audio 3.1 非即時", "Qwen3-ASR-Flash"])
        XCTAssertEqual(ForkDashScopeModel.qwen3.engine, "Qwen3-ASR-Flash (keyboard)")
        XCTAssertEqual(settings.model, .stream)
        XCTAssertNil(defaults.object(forKey: "fork.dashscope.model"))
    }

    func testTheModelIsSavedAndClearedByItsID() {
        settings.model = .qwen3
        XCTAssertEqual(settings.model, .qwen3)
        XCTAssertEqual(defaults.string(forKey: "fork.dashscope.model"), "qwen3-asr-flash")
        settings.clear()
        XCTAssertNil(defaults.object(forKey: "fork.dashscope.model"))
        XCTAssertEqual(settings.model, .stream)
    }

    // MARK: - Live words

    @MainActor
    func testQwen3GetsAQuietSourceThatNeverConnects() throws {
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

    // MARK: - Request

    func testBodyHoldsTheAudioTheDictionaryAndTheOptions() throws {
        settings.language = .en
        settings.vocabularyID = "vocab-qa-0000"
        settings.disfluencyRemoval = true
        let audio = Data((0..<255).map(UInt8.init))
        let words = ForkDashScopeWords(all: ["qa-super", "qa-hint", "qa 詞"], superWords: ["qa-super"])
        let body = try parse(ForkDashScopeQwen3.body(audio: audio, words: words, settings: settings))
        XCTAssertEqual(Set(body.keys), ["model", "messages", "stream", "asr_options"])
        XCTAssertEqual(body["model"] as? String, "qwen3-asr-flash")
        XCTAssertEqual(body["stream"] as? Bool, false)
        XCTAssertEqual(try systemText(body), "qa-super, qa-hint, qa 詞")
        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.count, 2)
        XCTAssertEqual(messages[1]["role"] as? String, "user")
        let content = try XCTUnwrap(messages[1]["content"] as? [[String: Any]])
        XCTAssertEqual(content.count, 1)
        XCTAssertEqual(content[0]["type"] as? String, "input_audio")
        let data = try XCTUnwrap((content[0]["input_audio"] as? [String: Any])?["data"] as? String)
        let prefix = "data:audio/ogg;base64,"
        XCTAssertTrue(data.hasPrefix(prefix))
        XCTAssertEqual(Data(base64Encoded: String(data.dropFirst(prefix.count))), audio)
        let options = try XCTUnwrap(body["asr_options"] as? [String: Any])
        XCTAssertEqual(options["enable_itn"] as? Bool, true)
        XCTAssertEqual(options["language"] as? String, "en")
        XCTAssertEqual(options.count, 2)
    }

    func testTheLanguageSettingMapsToAsrOptionsLanguage() throws {
        let expected: [ForkDashScopeLanguage: String?] = [.auto: nil, .zh: "zh", .en: "en", .yue: "yue"]
        XCTAssertEqual(expected.count, ForkDashScopeLanguage.allCases.count)
        for (language, code) in expected {
            settings.language = language
            let body = try parse(ForkDashScopeQwen3.body(audio: Data([1]), words: noWords, settings: settings))
            let options = try XCTUnwrap(body["asr_options"] as? [String: Any])
            XCTAssertEqual(options["language"] as? String, code, "\(language)")
            XCTAssertEqual(options["enable_itn"] as? Bool, true)
        }
    }

    func testWithoutWordsThereIsNoSystemMessageAndNoVocabularyID() throws {
        settings.vocabularyID = "vocab-qa-0000"
        let body = try parse(ForkDashScopeQwen3.body(audio: Data([1]), words: noWords, settings: settings))
        XCTAssertNil(try systemText(body))
        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.count, 1)
        XCTAssertEqual(messages[0]["role"] as? String, "user")
        XCTAssertNil(body["parameters"])
        XCTAssertNil(body["vocabulary_id"])
        XCTAssertNil((body["asr_options"] as? [String: Any])?["vocabulary_id"])
    }

    func testSuperWordsComeFirstInTheDictionary() throws {
        settings.superWordsText = "qa-super-1, qa-super-2"
        let words = ForkDashScopeVocabulary.words(
            hints: ["qa-hint"],
            settings: settings,
            vocabulary: CustomVocabularySettings(defaults: defaults),
            macCopy: nil
        )
        let body = try parse(ForkDashScopeQwen3.body(audio: Data([1]), words: words, settings: settings))
        let text = try XCTUnwrap(try systemText(body))
        XCTAssertTrue(text.hasPrefix("qa-super-1, qa-super-2"), text)
        XCTAssertTrue(text.hasSuffix("qa-hint"), text)
    }

    func testTheDictionaryStopsAt3000CharactersAndNeverCutsAWord() {
        let word = String(repeating: "a", count: 98)
        let all = (0..<40).map { "\($0 % 10)" + word + "\(String(format: "%02d", $0))" }
        XCTAssertTrue(all.allSatisfy { $0.count == 101 })
        let words = ForkDashScopeWords(all: all, superWords: [])
        let text = ForkDashScopeQwen3.terms(words)
        let pieces = text?.components(separatedBy: ", ")
        XCTAssertEqual(pieces?.count, 29)
        XCTAssertEqual(text?.count, 29 * 101 + 28 * 2)
        XCTAssertLessThanOrEqual(text?.count ?? 0, 3_000)
        XCTAssertEqual(pieces, Array(all.prefix(29)))
    }

    func testTheDictionaryMayFillExactly3000Characters() {
        let first = String(repeating: "x", count: 2_997)
        XCTAssertEqual(ForkDashScopeQwen3.terms(ForkDashScopeWords(all: [first, "y"], superWords: []))?.count, 3_000)
        XCTAssertEqual(ForkDashScopeQwen3.terms(ForkDashScopeWords(all: [first, "yy"], superWords: [])), first)
        XCTAssertEqual(ForkDashScopeQwen3.terms(ForkDashScopeWords(all: [String(repeating: "z", count: 3_001)], superWords: [])), nil)
        XCTAssertNil(ForkDashScopeQwen3.terms(noWords))
    }

    func testRequestGoesToTheSavedBeijingHost() throws {
        let request = try ForkDashScopeQwen3.request(
            host: "ws-qa1.cn-beijing.maas.aliyuncs.com",
            key: "sk-qa-key",
            audio: Data([1]),
            words: noWords,
            settings: settings,
            timeout: .seconds(12)
        )
        XCTAssertEqual(request.url?.absoluteString, "https://ws-qa1.cn-beijing.maas.aliyuncs.com/compatible-mode/v1/chat/completions")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sk-qa-key")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertNil(request.value(forHTTPHeaderField: "X-DashScope-SSE"))
        XCTAssertEqual(request.timeoutInterval, 12)
        XCTAssertEqual(request.cachePolicy, .reloadIgnoringLocalCacheData)
        let publicHost = try ForkDashScopeQwen3.request(
            host: "dashscope.aliyuncs.com", key: "sk-qa-key", audio: Data([1]), words: noWords, settings: settings, timeout: .seconds(1)
        )
        XCTAssertEqual(publicHost.url?.absoluteString, "https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions")
    }

    func testTimeoutGrowsWithTheAudio() {
        XCTAssertEqual(ForkDashScopeQwen3.timeout(bytes: 0), .seconds(10))
        XCTAssertEqual(ForkDashScopeQwen3.timeout(bytes: 30_000), .seconds(11))
        XCTAssertEqual(ForkDashScopeQwen3.timeout(bytes: 900_000), .seconds(40))
    }

    func testTheDataURILimitIs10MiB() throws {
        let uriPrefix = "data:audio/ogg;base64,".utf8.count
        let fits = Data(count: 7_864_302)
        XCTAssertEqual(uriPrefix + (fits.count + 2) / 3 * 4, ForkDashScopeQwen3.maxURIBytes - 2)
        XCTAssertNoThrow(try ForkDashScopeQwen3.body(audio: fits, words: noWords, settings: settings))
        XCTAssertThrowsError(try ForkDashScopeQwen3.body(audio: Data(count: 7_864_303), words: noWords, settings: settings)) {
            XCTAssertEqual($0 as? ForkDashScopeFailure, .tooLong)
        }
    }

    // MARK: - Response

    func testAnswerIsReadFromTheFirstChoiceInTraditionalChinese() throws {
        let heard = try ForkDashScopeQwen3.answer(data: json(response(" 软件 Dropline\n")), status: 200)
        XCTAssertEqual(heard.text, "軟件 Dropline")
    }

    func testAReplyThatStoppedAtTheOutputLimitIsInvalid() {
        func failure(_ body: [String: Any]) -> ForkDashScopeFailure? {
            do {
                _ = try ForkDashScopeQwen3.answer(data: json(body), status: 200)
                return nil
            } catch {
                return error as? ForkDashScopeFailure
            }
        }
        XCTAssertEqual(failure(response("qa", finishReason: "length")), .invalidResponse)
        XCTAssertEqual(failure(response("qa", completionTokens: 4_095)), .invalidResponse)
        XCTAssertEqual(failure(response("qa", completionTokens: 5_000)), .invalidResponse)
        XCTAssertNil(failure(response("qa", completionTokens: 4_094)))
        XCTAssertNil(failure(["choices": [["message": ["content": "qa"]]]]))
    }

    func testAnEchoOfTheDictionaryMeansNoSpeech() throws {
        let terms = "qa-alpha, qa-beta, qa-gamma, qa-delta, qa-epsilon"
        func text(_ spoken: String) throws -> String {
            try ForkDashScopeQwen3.answer(data: json(response(spoken)), status: 200, terms: terms).text
        }
        XCTAssertEqual(try text("qa-alpha, qa-beta"), "")
        XCTAssertEqual(try text("qa-alpha, qa-beta, qa-gamma, qa-delta, qa-epsilon"), "")
        XCTAssertEqual(try text("QA-Beta，qa-gamma、qa-delta"), "")
        XCTAssertEqual(try text("qa-beta, qa-gamma"), "qa-beta, qa-gamma")
        XCTAssertEqual(try text("qa-gamma, qa-beta, qa-alpha"), "qa-gamma, qa-beta, qa-alpha")
        XCTAssertEqual(try text("qa-alpha"), "qa-alpha")
        XCTAssertEqual(try text("qa-alpha, hello"), "qa-alpha, hello")
        XCTAssertEqual(try ForkDashScopeQwen3.answer(data: json(response("qa-alpha, qa-beta")), status: 200).text, "qa-alpha, qa-beta")
    }

    func testStatusesMapToFailures() {
        func failure(_ status: Int, _ body: [String: Any] = [:]) -> ForkDashScopeFailure? {
            do {
                _ = try ForkDashScopeQwen3.answer(data: json(body), status: status)
                return nil
            } catch {
                return error as? ForkDashScopeFailure
            }
        }
        XCTAssertEqual(failure(200, ["choices": []]), .invalidResponse)
        XCTAssertEqual(failure(200, ["choices": [["message": ["content": 5]]]]), .invalidResponse)
        XCTAssertEqual(failure(200), .invalidResponse)
        XCTAssertEqual(failure(400, ["code": "AUDIO_DURATION_TOO_LONG", "message": "qa"]), .tooLong)
        XCTAssertEqual(failure(400, ["code": "InvalidFile.AudioLengthError", "message": "qa"]), .tooLong)
        XCTAssertEqual(failure(400, ["error": ["code": "invalid_parameter_error", "message": "The audio is too long"]]), .tooLong)
        XCTAssertEqual(failure(400, ["error": ["code": "invalid_parameter_error", "message": "qa"]]), .http(status: 400))
        XCTAssertEqual(failure(401), .keyRefused(status: 401))
        XCTAssertEqual(failure(403), .keyRefused(status: 403))
        XCTAssertEqual(failure(429), .rateLimited)
        XCTAssertEqual(failure(500), .http(status: 500))
        XCTAssertEqual(failure(503), .http(status: 503))
    }

    // MARK: - Dictation

    func testADictationSendsOneChatRequestAndNoSocket() async throws {
        http.enqueue(answer("qa-软件"))
        let result = try await recognize(makeRecognition())
        guard case .dashScope(let heard) = result else { return XCTFail("expected Qwen") }
        XCTAssertEqual(heard.text, "qa-軟件")
        XCTAssertEqual(http.requests.count, 1)
        XCTAssertEqual(connector.connects, 0)
        XCTAssertNil(settings.lastFallback)
        let request = http.requests[0]
        XCTAssertEqual(request.url?.path, "/compatible-mode/v1/chat/completions")
        XCTAssertEqual(request.url?.host, "dashscope.aliyuncs.com")
        let body = try parse(try XCTUnwrap(request.httpBody))
        XCTAssertEqual(body["model"] as? String, "qwen3-asr-flash")
    }

    func testTheSavedHostIsUsed() async throws {
        settings.host = "ws-qa1.cn-beijing.maas.aliyuncs.com"
        http.enqueue(answer("qa"))
        _ = try await recognize(makeRecognition())
        XCTAssertEqual(http.requests.first?.url?.host, "ws-qa1.cn-beijing.maas.aliyuncs.com")
    }

    func testTheDictationSendsItsWordsAsTheSystemMessage() async throws {
        settings.superWordsText = "qa-super"
        http.enqueue(answer("qa"))
        let recognition = makeRecognition()
        _ = try await recognition.recognize(url, hints: ["qa-hint"], budget: .seconds(20)) { "qa-local" }
        let text = try systemText(try parse(try XCTUnwrap(http.requests[0].httpBody)))
        XCTAssertTrue(text?.hasPrefix("qa-super, ") ?? false)
        XCTAssertTrue(text?.contains("qa-hint") ?? false)
    }

    func testAParkedStreamIsDroppedNotUsed() async throws {
        let handoff = ForkDashScopeHandoff()
        let parked = Task<ForkDashScopeAnswer, Error> {
            try await Task.sleep(for: .seconds(3_600))
            return ForkDashScopeAnswer(text: "qa-stream")
        }
        handoff.park(.init(answer: parked, fedSeconds: 5, recording: .init(frames: 80_000, head: Data()), at: .now))
        http.enqueue(answer("qa-whole"))
        let result = try await recognize(makeRecognition(handoff: handoff))
        guard case .dashScope(let heard) = result else { return XCTFail("expected Qwen") }
        XCTAssertEqual(heard.text, "qa-whole")
        await FakeDashScopeSocket.eventually("the parked task is cancelled") { parked.isCancelled }
        XCTAssertNil(handoff.take(matching: nil))
    }

    func testTheRecordingEncoderKeepsUpTo298SecondsOfSpeech() throws {
        do {
            _ = try ForkOpusOggEncoder()
        } catch {
            throw XCTSkip("The Opus encoder is unavailable here: \(error)")
        }
        XCTAssertEqual(ForkDashScopeBatch.maxKeptSeconds, 298)
        let encodeBatch = ForkDashScopeRecognition().encodeBatch
        let within = try writeTone(seconds: 200)
        let over = try writeTone(seconds: 300)
        defer {
            try? FileManager.default.removeItem(at: within)
            try? FileManager.default.removeItem(at: over)
        }
        XCTAssertFalse(try encodeBatch(within).isEmpty)
        XCTAssertThrowsError(try encodeBatch(over)) {
            XCTAssertEqual($0 as? ForkDroplineFailure, .tooLong)
        }
    }

    private func writeTone(seconds: Int) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("qa-qwen3-\(UUID().uuidString).wav")
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true))
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatInt16, interleaved: true)
        let total = 16_000 * seconds
        var written = 0
        while written < total {
            let count = min(4_096, total - written)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)))
            buffer.frameLength = AVAudioFrameCount(count)
            let samples = try XCTUnwrap(buffer.int16ChannelData?[0])
            for index in 0..<count {
                samples[index] = Int16(sin(Double(written + index) / 16_000 * 2 * .pi * 440) * 0.3 * 32_767)
            }
            try file.write(from: buffer)
            written += count
        }
        return url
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

    func testARetryNeedsFiveSecondsLeft() async throws {
        http.enqueue(FakeDroplineHTTP.json(502, [:]))
        http.enqueue(answer("qa-unused"))
        let result = try await recognize(makeRecognition(), budget: .seconds(4))
        guard case .local(_, let fallback) = result else { return XCTFail("expected local") }
        XCTAssertEqual(fallback, .http(status: 502))
        XCTAssertEqual(http.requests.count, 1)
    }

    func testA429IsNotRetriedAndFallsBack() async throws {
        http.enqueue(FakeDroplineHTTP.json(429, [:]))
        http.enqueue(answer("qa-unused"))
        let result = try await recognize(makeRecognition())
        guard case .local(let local, let fallback) = result else { return XCTFail("expected local") }
        XCTAssertEqual(local, "qa-local")
        XCTAssertEqual(fallback, .rateLimited)
        XCTAssertEqual(http.requests.count, 1)
        XCTAssertEqual(settings.lastFallback?.reason, "請求太頻繁（HTTP 429）")
    }

    func testARefusedKeyAnd400AreNotRetried() async throws {
        http.enqueue(FakeDroplineHTTP.json(401, [:]))
        let refused = try await recognize(makeRecognition())
        guard case .local(_, let keyFailure) = refused else { return XCTFail("expected local") }
        XCTAssertEqual(keyFailure, .keyRefused(status: 401))
        XCTAssertEqual(http.requests.count, 1)
        http.enqueue(FakeDroplineHTTP.json(400, ["error": ["message": "The audio is too long"]]))
        let long = try await recognize(makeRecognition())
        guard case .local(_, let lengthFailure) = long else { return XCTFail("expected local") }
        XCTAssertEqual(lengthFailure, .tooLong)
        XCTAssertEqual(http.requests.count, 2)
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

    func testAnInvalidResponseAndAnOutputLimitFallBack() async throws {
        http.enqueue(FakeDroplineHTTP.json(200, ["choices": []]))
        let invalid = try await recognize(makeRecognition())
        guard case .local(_, let first) = invalid else { return XCTFail("expected local") }
        XCTAssertEqual(first, .invalidResponse)
        http.enqueue(answer("qa-repeat", finishReason: "length"))
        let limit = try await recognize(makeRecognition())
        guard case .local(_, let second) = limit else { return XCTFail("expected local") }
        XCTAssertEqual(second, .invalidResponse)
        XCTAssertEqual(http.requests.count, 2)
    }

    func testARecordingOver10MiBSendsNothing() async throws {
        var recognition = makeRecognition()
        recognition.encodeBatch = { _ in Data(count: 7_864_303) }
        let result = try await recognize(recognition)
        guard case .local(_, let fallback) = result else { return XCTFail("expected local") }
        XCTAssertEqual(fallback, .tooLong)
        XCTAssertEqual(settings.lastFallback?.reason, "錄音超過上限")
        XCTAssertTrue(http.requests.isEmpty)
    }

    func testTooLongToEncodeSendsNothing() async throws {
        var recognition = makeRecognition()
        recognition.encodeBatch = { _ in throw ForkDroplineFailure.tooLong }
        let result = try await recognize(recognition)
        guard case .local(_, let fallback) = result else { return XCTFail("expected local") }
        XCTAssertEqual(fallback, .tooLong)
        XCTAssertTrue(http.requests.isEmpty)
        recognition.encodeBatch = { _ in throw URLError(.cannotDecodeRawData) }
        let other = try await recognize(recognition)
        guard case .local(_, let encoding) = other else { return XCTFail("expected local") }
        XCTAssertEqual(encoding, .encoding)
        XCTAssertTrue(http.requests.isEmpty)
    }

    func testAnEmptyAnswerMeansNoSpeech() async throws {
        http.enqueue(answer(""))
        let local = Qwen3RoutingTranscriber()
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

    func testAnEchoedDictionaryMeansNoSpeech() async throws {
        settings.superWordsText = "qa-alpha, qa-beta"
        http.enqueue(answer("qa-alpha, qa-beta"))
        let heard = try await makeRecognition().answer(for: url, hints: [], budget: .seconds(20))
        XCTAssertEqual(heard?.text, "")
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

private actor Qwen3RoutingTranscriber: LocalTranscribing {
    nonisolated let engine: DictationEngine = .appleSpeech
    let languageName = "English"
    private(set) var calls = 0

    func prepare(progressHandler: @escaping @Sendable (ModelPreparationProgress) -> Void) async throws {}

    func transcribe(_ audioURL: URL) async throws -> String {
        calls += 1
        return "qa-local"
    }
}
