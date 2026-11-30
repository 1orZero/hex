import XCTest
@testable import HEX

final class ForkDashScopeTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!
    private var settings: ForkDashScopeSettings!
    private var http: FakeDroplineHTTP!
    private var clock: FakeDroplineClock!
    private var secrets: FakeDashScopeSecrets!
    private var connector: FakeDashScopeConnector!
    private var directory: URL!

    override func setUp() {
        super.setUp()
        suiteName = "qa-fork-dashscope-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        settings = ForkDashScopeSettings(defaults: defaults)
        http = FakeDroplineHTTP()
        clock = FakeDroplineClock(now: Date(timeIntervalSince1970: 1_800_000_000))
        secrets = FakeDashScopeSecrets()
        connector = FakeDashScopeConnector()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(suiteName)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    private func makeRecognition(selected: Bool = true, handoff: ForkDashScopeHandoff = ForkDashScopeHandoff()) -> ForkDashScopeRecognition {
        if selected {
            settings.isEnabled = true
            secrets.stored = "sk-qa-key"
        }
        var recognition = ForkDashScopeRecognition(
            settings: settings,
            secrets: secrets,
            http: http,
            connector: connector,
            clock: clock,
            handoff: handoff,
            encode: { _ in Data(repeating: 7, count: 7_000) }
        )
        recognition.seconds = { _ in 5 }
        return recognition
    }

    // MARK: - Host

    func testHostIsNormalizedAndOnlyBeijingIsAccepted() {
        XCTAssertEqual(ForkDashScopeHost.normalized(" HTTPS://DashScope.AliYuncs.com/api/v1 "), "dashscope.aliyuncs.com")
        XCTAssertEqual(ForkDashScopeHost.normalized("wss://ws-qa123.cn-beijing.maas.aliyuncs.com/x"), "ws-qa123.cn-beijing.maas.aliyuncs.com")
        for accepted in ["dashscope.aliyuncs.com", "ws-qa123.cn-beijing.maas.aliyuncs.com"] {
            XCTAssertTrue(ForkDashScopeHost.isBeijing(accepted), accepted)
        }
        for refused in [
            "dashscope-intl.aliyuncs.com", "ws-qa.ap-southeast-1.maas.aliyuncs.com",
            "evil.aliyuncs.com.example.com", "ws-1.cn-beijing.maas.aliyuncs.com:8443", "",
        ] {
            XCTAssertFalse(ForkDashScopeHost.isBeijing(refused), refused)
        }
    }

    // MARK: - Settings

    func testDefaultsAndSelection() {
        XCTAssertFalse(settings.isEnabled)
        XCTAssertEqual(settings.host, "dashscope.aliyuncs.com")
        XCTAssertEqual(settings.language, .auto)
        XCTAssertEqual(settings.superWords, [])
        XCTAssertEqual(settings.vocabularyID, "")
        XCTAssertFalse(settings.disfluencyRemoval)
        XCTAssertFalse(settings.isSelected)
        settings.isEnabled = true
        XCTAssertTrue(settings.isSelected)
        defaults.set("dashscope-intl.aliyuncs.com", forKey: "fork.dashscope.host")
        XCTAssertNil(settings.host)
        XCTAssertFalse(settings.isSelected, "a saved host that isn't Beijing is never used")
    }

    func testClearRemovesEverySetting() {
        settings.isEnabled = true
        settings.host = "ws-qa1.cn-beijing.maas.aliyuncs.com"
        settings.language = .en
        settings.superWordsText = "qa-a"
        settings.vocabularyID = "vocab-qa"
        settings.disfluencyRemoval = true
        settings.recordFallback("qa", at: Date())
        settings.clear()
        XCTAssertTrue(defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix("fork.dashscope.") }.isEmpty)
    }

    func testQwenAndDroplineExcludeEachOther() {
        let dropline = ForkDroplineSettings(defaults: defaults)
        dropline.isEnabled = true
        settings.isEnabled = true
        XCTAssertTrue(settings.isEnabled)
        XCTAssertFalse(dropline.isEnabled)
        dropline.isEnabled = true
        XCTAssertTrue(dropline.isEnabled)
        XCTAssertFalse(settings.isEnabled)
        dropline.isEnabled = false
        settings.isEnabled = false
        XCTAssertFalse(dropline.isEnabled)
    }

    func testSuperWordsSplitOnEverySeparatorWithoutDuplicatesAtMostFifty() {
        XCTAssertEqual(
            ForkDashScopeSettings.superWords(from: " qa-a,qa-b，qa-c、qa-d\nQA-A ,, qa-e "),
            ["qa-a", "qa-b", "qa-c", "qa-d", "qa-e"]
        )
        XCTAssertEqual(ForkDashScopeSettings.superWords(from: "qa-a\r\nqa-b\u{2028}qa-c\rqa-d"), ["qa-a", "qa-b", "qa-c", "qa-d"])
        let many = (1...80).map { "qa-word-\($0)" }.joined(separator: ",")
        XCTAssertEqual(ForkDashScopeSettings.superWords(from: many).count, 50)
        XCTAssertEqual(ForkDashScopeSettings.superWords(from: many).first, "qa-word-1")
    }

    func testLanguageHintsAreOnlyZhAndEn() {
        XCTAssertEqual(ForkDashScopeLanguage.zh.streamHint, "zh")
        XCTAssertEqual(ForkDashScopeLanguage.en.streamHint, "en")
        XCTAssertNil(ForkDashScopeLanguage.yue.streamHint)
        XCTAssertNil(ForkDashScopeLanguage.auto.streamHint)
    }

    // MARK: - Vocabulary

    private func writeMacCopy(_ terms: [String]) throws -> URL {
        let url = directory.appendingPathComponent("fork-mac-vocabulary.json")
        try JSONEncoder().encode(["terms": terms]).write(to: url)
        return url
    }

    func testWordsKeepTheOrderDeduplicateAndIgnoreTheVocabularySwitch() throws {
        let vocabulary = CustomVocabularySettings(defaults: defaults)
        XCTAssertFalse(vocabulary.isEnabled)
        vocabulary.terms = ["qa-phone-1", "QA-Super", "qa-phone-2"]
        settings.superWordsText = "qa-super, qa-hot"
        let mac = try writeMacCopy((1...120).map { "qa-mac-\($0)" } + ["qa-PHONE-1"])
        let words = ForkDashScopeVocabulary.words(
            hints: ["qa-hint", "qa-mac-2", "qa-learned"],
            settings: settings,
            vocabulary: vocabulary,
            macCopy: mac
        )
        XCTAssertEqual(Array(words.all.prefix(5)), ["qa-super", "qa-hot", "qa-phone-1", "qa-phone-2", "qa-mac-1"])
        XCTAssertTrue(words.all.contains("qa-mac-91"))
        XCTAssertTrue(words.all.contains("qa-mac-120"))
        XCTAssertEqual(Array(words.all.suffix(2)), ["qa-hint", "qa-learned"])
        XCTAssertEqual(words.all.count, 2 + 2 + 120 + 2)
    }

    func testMacTermsPassTheIPhoneListsLengthAndSizeChecks() throws {
        let tooLong = String(repeating: "a", count: CustomVocabularySettings.maxTermLength + 1)
        let longest = String(repeating: "b", count: CustomVocabularySettings.maxTermLength)
        let mac = try writeMacCopy(["qa-mac-1", tooLong, "x", " - ", "  ", longest, "qa-mac-2"])
        let words = ForkDashScopeVocabulary.words(
            hints: [],
            settings: settings,
            vocabulary: CustomVocabularySettings(defaults: defaults),
            macCopy: mac
        )
        XCTAssertEqual(words.all, ["qa-mac-1", longest, "qa-mac-2"])
    }

    @MainActor
    func testTheKeyboardsLiveWordsGetTheHintsTheFinalTextGets() {
        let vocabulary = CustomVocabularySettings(defaults: defaults)
        vocabulary.isEnabled = true
        vocabulary.terms = ["qa-phone-1", "qa-phone-2"]
        XCTAssertEqual(ForkDashScopeLiveWords.dictationHints(vocabulary: vocabulary, corrections: { [] }), ["qa-phone-1", "qa-phone-2"])
        vocabulary.isEnabled = false
        XCTAssertEqual(ForkDashScopeLiveWords.dictationHints(vocabulary: vocabulary, corrections: { [] }), [])
    }

    func testWordsWithoutAMacCopy() {
        let words = ForkDashScopeVocabulary.words(
            hints: ["qa-hint"],
            settings: settings,
            vocabulary: CustomVocabularySettings(defaults: defaults),
            macCopy: directory.appendingPathComponent("missing.json")
        )
        XCTAssertEqual(words.all, ["qa-hint"])
    }

    func testHotwordsWeighSuperWordsFiftyTheRestFiveAtMostTwoThousand() {
        let words = ForkDashScopeWords(all: ["qa-super"] + (1...2_500).map { "qa-word-\($0)" }, superWords: ["qa-super"])
        let hotwords = words.hotwords
        XCTAssertEqual(hotwords.count, 2_000)
        XCTAssertEqual(hotwords["qa-super"], 50)
        XCTAssertEqual(hotwords["qa-word-1"], 5)
        XCTAssertNil(hotwords["qa-word-2000"])
    }

    // MARK: - Requests

    private func parse(_ text: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    func testRunTaskCarriesEveryParameter() throws {
        settings.language = .zh
        settings.vocabularyID = " vocab-qa-0000 "
        settings.disfluencyRemoval = true
        let words = ForkDashScopeWords(all: ["qa-超級熱詞", "Dropline"], superWords: ["qa-超級熱詞"])
        let frame = try parse(ForkDashScopeRequests.runTask(taskID: "qa-task", format: "pcm", words: words, settings: settings))
        let header = try XCTUnwrap(frame["header"] as? [String: Any])
        XCTAssertEqual(header["action"] as? String, "run-task")
        XCTAssertEqual(header["task_id"] as? String, "qa-task")
        XCTAssertEqual(header["streaming"] as? String, "duplex")
        let payload = try XCTUnwrap(frame["payload"] as? [String: Any])
        XCTAssertEqual(payload["model"] as? String, "qwen-audio-3.1-asr-flash-message")
        XCTAssertEqual(payload["task_group"] as? String, "audio")
        XCTAssertEqual(payload["function"] as? String, "recognition")
        XCTAssertEqual((payload["input"] as? [String: Any])?.count, 0)
        let parameters = try XCTUnwrap(payload["parameters"] as? [String: Any])
        XCTAssertEqual(parameters["format"] as? String, "pcm")
        XCTAssertEqual(parameters["sample_rate"] as? Int, 16_000)
        XCTAssertEqual(parameters["intermediate_result_enabled"] as? Bool, true)
        XCTAssertEqual(parameters["heartbeat"] as? Bool, true)
        XCTAssertEqual(parameters["keep_dialect"] as? Bool, true)
        XCTAssertEqual(parameters["disfluency_removal_enabled"] as? Bool, true)
        XCTAssertEqual(parameters["vocabulary"] as? [String: Int], ["qa-超級熱詞": 50, "Dropline": 5])
        XCTAssertEqual(parameters["vocabulary_id"] as? String, "vocab-qa-0000")
        XCTAssertEqual(parameters["language_hints"] as? [String], ["zh"])
    }

    func testRunTaskLeavesOutWhatIsNotSet() throws {
        for language in [ForkDashScopeLanguage.auto, .yue] {
            settings.language = language
            let frame = try parse(ForkDashScopeRequests.runTask(
                taskID: "qa-task", format: "opus", words: ForkDashScopeWords(all: [], superWords: []), settings: settings
            ))
            let parameters = try XCTUnwrap((frame["payload"] as? [String: Any])?["parameters"] as? [String: Any])
            XCTAssertEqual(parameters["format"] as? String, "opus")
            XCTAssertNil(parameters["vocabulary"])
            XCTAssertNil(parameters["vocabulary_id"])
            XCTAssertNil(parameters["language_hints"])
            XCTAssertEqual(parameters["disfluency_removal_enabled"] as? Bool, false)
        }
    }

    func testFinishTaskShape() throws {
        let frame = try parse(ForkDashScopeRequests.finishTask(taskID: "qa-task"))
        XCTAssertEqual((frame["header"] as? [String: Any])?["action"] as? String, "finish-task")
        XCTAssertEqual((frame["header"] as? [String: Any])?["task_id"] as? String, "qa-task")
        XCTAssertEqual(((frame["payload"] as? [String: Any])?["input"] as? [String: Any])?.count, 0)
    }

    func testEventsAreParsed() {
        XCTAssertEqual(ForkDashScopeRequests.event(FakeDashScopeSocket.started), .started)
        XCTAssertEqual(ForkDashScopeRequests.event(FakeDashScopeSocket.finished), .finished)
        XCTAssertEqual(ForkDashScopeRequests.event(FakeDashScopeSocket.failed("qa-code")), .failed(code: "qa-code"))
        XCTAssertEqual(
            ForkDashScopeRequests.event(FakeDashScopeSocket.sentence(2, "qa-text", end: true)),
            .sentence(id: 2, text: "qa-text", end: true, heartbeat: false)
        )
        XCTAssertEqual(ForkDashScopeRequests.event("not json"), .other)
    }

    // MARK: - Sentences

    func testSentencesKeepEndedOnesInOrderAndTheOneBeingSaid() {
        var sentences = ForkDashScopeSentences()
        sentences.apply(id: 1, text: "qa-one", end: false, heartbeat: false)
        XCTAssertEqual(sentences.settled, "")
        XCTAssertEqual(sentences.tentative, "qa-one")
        sentences.apply(id: 1, text: "qa-one.", end: true, heartbeat: false)
        XCTAssertEqual(sentences.settled, "qa-one.")
        XCTAssertEqual(sentences.tentative, "")
        sentences.apply(id: 3, text: "qa-three", end: true, heartbeat: false)
        sentences.apply(id: 2, text: "qa-two.", end: true, heartbeat: false)
        sentences.apply(id: 4, text: "qa-four", end: false, heartbeat: false)
        XCTAssertEqual(sentences.settled, "qa-one. qa-two. qa-three")
        XCTAssertEqual(sentences.tentative, "qa-four")
    }

    func testHeartbeatsChangeNothing() {
        var sentences = ForkDashScopeSentences()
        sentences.apply(id: 1, text: "qa-one", end: false, heartbeat: false)
        XCTAssertFalse(sentences.apply(id: 1, text: "", end: true, heartbeat: true))
        XCTAssertEqual(sentences.tentative, "qa-one")
        XCTAssertEqual(sentences.settled, "")
    }

    func testJoinAddsASpaceOnlyBetweenLatinSentences() {
        XCTAssertEqual(ForkDashScopeRequests.join(["Hello.", "World"]), "Hello. World")
        XCTAssertEqual(ForkDashScopeRequests.join(["version 2", "3 items"]), "version 2 3 items")
        XCTAssertEqual(ForkDashScopeRequests.join(["你好。", "Hello"]), "你好。Hello")
        XCTAssertEqual(ForkDashScopeRequests.join(["Hello", "你好"]), "Hello你好")
        XCTAssertEqual(ForkDashScopeRequests.join(["你好", "世界"]), "你好世界")
        XCTAssertEqual(ForkDashScopeRequests.join(["a", "", "b"]), "a b")
    }

    // MARK: - Failures

    func testEveryFailureHasItsReasonAndSaysWhetherAResendCouldHelp() {
        let cases: [(ForkDashScopeFailure, String, Bool)] = [
            (.notConfigured, "找不到 API 金鑰", true),
            (.keyRefused(status: 401), "金鑰被拒（HTTP 401）", true),
            (.keyRefused(status: 403), "金鑰被拒（HTTP 403）", true),
            (.rateLimited, "請求太頻繁（HTTP 429）", true),
            (.taskFailed(code: "qa-code"), "DashScope 錯誤（qa-code）", true),
            (.http(status: 500), "HTTP 500", false),
            (.timeout, "逾時", false),
            (.network, "網路錯誤", false),
            (.invalidResponse, "回應格式錯誤", false),
            (.tooLong, "錄音超過上限", true),
            (.encoding, "編碼失敗", true),
        ]
        for (failure, reason, final) in cases {
            XCTAssertEqual(failure.reason, reason)
            XCTAssertEqual(failure.resendCannotHelp, final, reason)
        }
        XCTAssertEqual(ForkDashScopeFailure.httpStatus(401, handshake: true), .keyRefused(status: 401))
        XCTAssertEqual(ForkDashScopeFailure.httpStatus(429, handshake: true), .rateLimited)
        XCTAssertEqual(ForkDashScopeFailure.httpStatus(502, handshake: true), .network)
    }

    func testSetupErrorMessages() {
        XCTAssertEqual(ForkDashScopeSetupError.invalidHost.message, "這不是北京區域的 DashScope 主機")
        XCTAssertEqual(ForkDashScopeSetupError.invalidKey.message, "金鑰無效")
        XCTAssertEqual(ForkDashScopeSetupError.unavailable.message, "無法連線到 DashScope，請稍後再試")
        XCTAssertEqual(ForkDashScopeSetupError.keychain(-34018).message, "無法存入鑰匙圈（-34018）")
    }

    // MARK: - Save

    func testASavedKeyIsCheckedFirstAndStoredOnly_WhenDashScopeAcceptsIt() async throws {
        http.enqueue(FakeDroplineHTTP.json(200, ["data": []]))
        try await makeRecognition(selected: false).save(key: "  sk-qa-key \n", host: "HTTPS://dashscope.aliyuncs.com/")
        let request = try XCTUnwrap(http.requests.first)
        XCTAssertEqual(request.url?.absoluteString, "https://dashscope.aliyuncs.com/compatible-mode/v1/models")
        XCTAssertEqual(request.httpMethod ?? "GET", "GET")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sk-qa-key")
        XCTAssertEqual(request.timeoutInterval, 10)
        XCTAssertEqual(secrets.stored, "sk-qa-key")
        XCTAssertEqual(settings.host, "dashscope.aliyuncs.com")
        XCTAssertTrue(settings.isEnabled)
    }

    func testSavingTurnsDroplineOff() async throws {
        let dropline = ForkDroplineSettings(defaults: defaults)
        dropline.isEnabled = true
        http.enqueue(FakeDroplineHTTP.json(200, [:]))
        try await makeRecognition(selected: false).save(key: "sk-qa-key", host: "dashscope.aliyuncs.com")
        XCTAssertFalse(dropline.isEnabled)
    }

    func testRefusedKeyStoresNothing() async {
        for status in [401, 403] {
            http.enqueue(FakeDroplineHTTP.json(status, [:]))
            await XCTAssertThrowsSetup(.invalidKey) { try await self.makeRecognition(selected: false).save(key: "sk-qa-invalid", host: "dashscope.aliyuncs.com") }
            assertNothingStored()
        }
    }

    func testServerErrorAndNetworkFailureAreUnavailable() async {
        http.enqueue(FakeDroplineHTTP.json(500, [:]))
        await XCTAssertThrowsSetup(.unavailable) { try await self.makeRecognition(selected: false).save(key: "sk-qa-key", host: "dashscope.aliyuncs.com") }
        assertNothingStored()
        http.enqueue { _ in throw URLError(.notConnectedToInternet) }
        await XCTAssertThrowsSetup(.unavailable) { try await self.makeRecognition(selected: false).save(key: "sk-qa-key", host: "dashscope.aliyuncs.com") }
        assertNothingStored()
        clock.timesOut = true
        http.enqueue(FakeDroplineHTTP.hang)
        await XCTAssertThrowsSetup(.unavailable) { try await self.makeRecognition(selected: false).save(key: "sk-qa-key", host: "dashscope.aliyuncs.com") }
        assertNothingStored()
    }

    func testAHostOutsideBeijingSendsNothing() async {
        await XCTAssertThrowsSetup(.invalidHost) { try await self.makeRecognition(selected: false).save(key: "sk-qa-key", host: "dashscope-intl.aliyuncs.com") }
        XCTAssertTrue(http.requests.isEmpty)
        assertNothingStored()
    }

    func testAnEmptyKeySendsNothing() async {
        await XCTAssertThrowsSetup(.invalidKey) { try await self.makeRecognition(selected: false).save(key: "   ", host: "dashscope.aliyuncs.com") }
        XCTAssertTrue(http.requests.isEmpty)
    }

    func testChangingTheHostChecksTheSavedKeyThereAndKeepsTheOldHostOnFailure() async throws {
        let recognition = makeRecognition()
        try await recognition.updateHost("dashscope.aliyuncs.com")
        XCTAssertTrue(http.requests.isEmpty, "the same host sends nothing")

        http.enqueue(FakeDroplineHTTP.json(401, [:]))
        await XCTAssertThrowsSetup(.invalidKey) { try await recognition.updateHost("ws-qa1.cn-beijing.maas.aliyuncs.com") }
        XCTAssertEqual(settings.host, "dashscope.aliyuncs.com")

        await XCTAssertThrowsSetup(.invalidHost) { try await recognition.updateHost("ws-qa1.ap-southeast-1.maas.aliyuncs.com") }
        XCTAssertEqual(http.requests.count, 1)

        http.enqueue(FakeDroplineHTTP.json(200, [:]))
        try await recognition.updateHost("ws-qa1.cn-beijing.maas.aliyuncs.com")
        XCTAssertEqual(settings.host, "ws-qa1.cn-beijing.maas.aliyuncs.com")
        let request = try XCTUnwrap(http.requests.last)
        XCTAssertEqual(request.url?.host, "ws-qa1.cn-beijing.maas.aliyuncs.com")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sk-qa-key")
    }

    func testRemoveDeletesTheKeyAndEverySetting() async {
        let recognition = makeRecognition()
        settings.language = .en
        settings.superWordsText = "qa-hot"
        settings.vocabularyID = "vocab-qa"
        settings.disfluencyRemoval = true
        settings.host = "ws-qa1.cn-beijing.maas.aliyuncs.com"
        await recognition.remove()
        XCTAssertNil(secrets.stored)
        XCTAssertFalse(settings.isEnabled)
        XCTAssertEqual(settings.language, .auto)
        XCTAssertEqual(settings.superWords, [])
        XCTAssertEqual(settings.vocabularyID, "")
        XCTAssertFalse(settings.disfluencyRemoval)
        XCTAssertEqual(settings.host, ForkDashScopeSettings.defaultHost)
    }

    private func assertNothingStored(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNil(secrets.stored, file: file, line: line)
        XCTAssertFalse(settings.isEnabled, file: file, line: line)
        XCTAssertNil(defaults.string(forKey: "fork.dashscope.host"), file: file, line: line)
    }

    private func XCTAssertThrowsSetup(
        _ expected: ForkDashScopeSetupError,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ body: () async throws -> Void
    ) async {
        do {
            try await body()
            XCTFail("expected \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? ForkDashScopeSetupError, expected, file: file, line: line)
        }
    }

    // MARK: - Recognition and fallback

    private func serveAnswer(_ text: String) {
        connector.socket.onFinish = [
            FakeDashScopeSocket.sentence(1, text, end: true),
            FakeDashScopeSocket.finished,
        ]
    }

    func testNotSelectedRunsTheLocalEngineAlone() async throws {
        let recognition = makeRecognition(selected: false)
        let result = try await recognition.recognize(URL(fileURLWithPath: "/qa.wav"), hints: [], budget: .seconds(20)) { "qa-local" }
        guard case .local(let text, let fallback) = result else { return XCTFail("expected local") }
        XCTAssertEqual(text, "qa-local")
        XCTAssertNil(fallback)
        XCTAssertNil(settings.lastFallback)
        XCTAssertEqual(connector.connects, 0)
    }

    func testAWholeRecordingGoesOutAsOpusInChunksOnANewTask() async throws {
        serveAnswer("qa-软件 hello")
        settings.language = .en
        let recognition = makeRecognition()
        let result = try await recognition.recognize(URL(fileURLWithPath: "/qa.wav"), hints: ["qa-hint"], budget: .seconds(20)) { "qa-local" }
        guard case .dashScope(let answer) = result else { return XCTFail("expected Qwen") }
        XCTAssertEqual(answer.text, "qa-軟件 hello", "the text is Traditional Chinese")
        XCTAssertEqual(connector.connects, 1)
        XCTAssertEqual(connector.hosts, ["dashscope.aliyuncs.com"])
        XCTAssertEqual(connector.keys, ["sk-qa-key"])
        let socket = connector.socket
        let task = try parse(try XCTUnwrap(socket.texts.first))
        let parameters = try XCTUnwrap((task["payload"] as? [String: Any])?["parameters"] as? [String: Any])
        XCTAssertEqual(parameters["format"] as? String, "opus")
        XCTAssertEqual(parameters["language_hints"] as? [String], ["en"])
        XCTAssertEqual((parameters["vocabulary"] as? [String: Int])?["qa-hint"], 5)
        XCTAssertEqual(socket.binaries.map(\.count), [3_200, 3_200, 600])
        XCTAssertEqual(socket.texts.count, 2)
        XCTAssertTrue(socket.texts[1].contains("finish-task"))
    }

    func testEveryFailureFallsBackToTheLocalEngineAndIsRecorded() async throws {
        secrets.stored = nil
        settings.isEnabled = true
        let recognition = makeRecognition(selected: false)
        let result = try await recognition.recognize(URL(fileURLWithPath: "/qa.wav"), hints: [], budget: .seconds(20)) { "qa-local" }
        guard case .local(let text, let fallback) = result else { return XCTFail("expected local") }
        XCTAssertEqual(text, "qa-local")
        XCTAssertEqual(fallback, .notConfigured)
        XCTAssertEqual(settings.lastFallback?.reason, "找不到 API 金鑰")
        XCTAssertEqual(settings.lastFallback?.at, clock.now())
    }

    func testATaskFailureFallsBack() async throws {
        connector.socket.onFinish = [FakeDashScopeSocket.failed("InvalidParameter")]
        let result = try await makeRecognition().recognize(URL(fileURLWithPath: "/qa.wav"), hints: [], budget: .seconds(20)) { "qa-local" }
        guard case .local(_, let fallback) = result else { return XCTFail("expected local") }
        XCTAssertEqual(fallback, .taskFailed(code: "InvalidParameter"))
        XCTAssertEqual(settings.lastFallback?.reason, "DashScope 錯誤（InvalidParameter）")
    }

    func testAConnectionFailureIsANetworkFailure() async throws {
        connector.socket.failReceive(ForkDashScopeFailure.network)
        let result = try await makeRecognition().recognize(URL(fileURLWithPath: "/qa.wav"), hints: [], budget: .seconds(20)) { "qa-local" }
        guard case .local(_, let fallback) = result else { return XCTFail("expected local") }
        XCTAssertEqual(fallback, .network)
    }

    func testARecordingTooLongFallsBack() async throws {
        var recognition = makeRecognition()
        recognition.encode = { _ in throw ForkDroplineFailure.tooLong }
        let result = try await recognition.recognize(URL(fileURLWithPath: "/qa.wav"), hints: [], budget: .seconds(20)) { "qa-local" }
        guard case .local(_, let fallback) = result else { return XCTFail("expected local") }
        XCTAssertEqual(fallback, .tooLong)
        recognition.encode = { _ in throw URLError(.cannotDecodeRawData) }
        let other = try await recognition.recognize(URL(fileURLWithPath: "/qa.wav"), hints: [], budget: .seconds(20)) { "qa-local" }
        guard case .local(_, let encoding) = other else { return XCTFail("expected local") }
        XCTAssertEqual(encoding, .encoding)
        XCTAssertEqual(connector.connects, 0)
    }

    func testAnEmptyAnswerMeansNoSpeech() async throws {
        serveAnswer("")
        let result = try await makeRecognition().recognize(URL(fileURLWithPath: "/qa.wav"), hints: [], budget: .seconds(20)) { "qa-local" }
        guard case .dashScope(let answer) = result else { return XCTFail("expected Qwen") }
        XCTAssertThrowsError(try answer.spokenText()) { error in
            XCTAssertTrue((error as? NoSpeechError)?.meansNoSpeech ?? false)
        }
        XCTAssertNil(settings.lastFallback)
    }

    func testCancellationThrowsAndRecordsNoFallback() async {
        connector.socket.holdsFinish = true
        let recognition = makeRecognition()
        let task = Task {
            try await recognition.recognize(URL(fileURLWithPath: "/qa.wav"), hints: [], budget: .seconds(20)) { "qa-local" }
        }
        await FakeDashScopeSocket.eventually("finish sent") { self.connector.socket.texts.count == 2 }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertNil(settings.lastFallback)
    }

    func testCancellingARunGivesItsWaitersACancellationNotANetworkFailure() async {
        let run = ForkDashScopeRun(socket: connector.socket, clock: clock) { _ in "{}" }
        await run.start()
        let waiting = Task { try await run.result() }
        await run.cancel()
        do {
            _ = try await waiting.value
            XCTFail("expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        do {
            _ = try await run.result()
            XCTFail("expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }

    // MARK: - transcribePreferringDropline

    /// Dropline with its own empty settings and secrets, so these tests never read the device's.
    private var unconfiguredDropline: ForkDroplineRecognition {
        ForkDroplineRecognition(settings: ForkDroplineSettings(defaults: defaults), secrets: FakeDroplineSecrets())
    }

    func testTheSelectedQwenAnswersInsteadOfTheLocalEngine() async throws {
        serveAnswer("qa-heard")
        let local = QwenRoutingTranscriber()
        let text = try await local.transcribePreferringDropline(URL(fileURLWithPath: "/qa.wav"), vocabulary: [], dashScope: makeRecognition(), dropline: unconfiguredDropline)
        XCTAssertEqual(text, "qa-heard")
        let calls = await local.calls
        XCTAssertEqual(calls, 0)
    }

    func testAnEmptyQwenAnswerEndsAsNoSpeechWithoutTheLocalEngine() async {
        serveAnswer("")
        let local = QwenRoutingTranscriber()
        do {
            _ = try await local.transcribePreferringDropline(URL(fileURLWithPath: "/qa.wav"), vocabulary: [], dashScope: makeRecognition(), dropline: unconfiguredDropline)
            XCTFail("expected no speech")
        } catch {
            XCTAssertTrue((error as? NoSpeechError)?.meansNoSpeech ?? false)
        }
        let calls = await local.calls
        XCTAssertEqual(calls, 0)
    }

    func testWithoutQwenSelectedTheLocalEngineTranscribes() async throws {
        let local = QwenRoutingTranscriber()
        let text = try await local.transcribePreferringDropline(URL(fileURLWithPath: "/qa.wav"), vocabulary: [], dashScope: makeRecognition(selected: false), dropline: unconfiguredDropline)
        XCTAssertEqual(text, "qa-local")
        let calls = await local.calls
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(connector.connects, 0)
    }
}

private actor QwenRoutingTranscriber: LocalTranscribing {
    nonisolated let engine: DictationEngine = .appleSpeech
    let languageName = "English"
    private(set) var calls = 0

    func prepare(progressHandler: @escaping @Sendable (ModelPreparationProgress) -> Void) async throws {}

    func transcribe(_ audioURL: URL) async throws -> String {
        calls += 1
        return "qa-local"
    }
}

// MARK: - Fakes

final class FakeDashScopeSecrets: ForkDashScopeSecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?

    var stored: String? {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }

    func apiKey() -> String? { stored }

    func saveAPIKey(_ key: String) throws { stored = key }

    func deleteAPIKey() { stored = nil }
}

final class FakeDashScopeConnector: ForkDashScopeConnecting, @unchecked Sendable {
    private let lock = NSLock()
    private var opened: [(String, String)] = []
    let socket = FakeDashScopeSocket()

    var connects: Int { lock.withLock { opened.count } }
    var hosts: [String] { lock.withLock { opened.map(\.0) } }
    var keys: [String] { lock.withLock { opened.map(\.1) } }

    func connect(host: String, key: String) throws -> any ForkDashScopeSocket {
        lock.withLock { opened.append((host, key)) }
        return socket
    }
}

/// Stands in for DashScope's WebSocket: records what is sent and plays the server's frames.
/// By default it answers a run-task with task-started and a finish-task with `onFinish`.
final class FakeDashScopeSocket: ForkDashScopeSocket, @unchecked Sendable {
    private let lock = NSLock()
    private var sentTexts: [String] = []
    private var sentBinaries: [Data] = []
    private var inbox: [Result<String, Error>] = []
    private var waiter: CheckedContinuation<String, Error>?
    private var closedFlag = false
    var startsOnRunTask = true
    var onFinish: [String] = []
    var holdsFinish = false

    var texts: [String] { lock.withLock { sentTexts } }
    var binaries: [Data] { lock.withLock { sentBinaries } }
    var isClosed: Bool { lock.withLock { closedFlag } }

    func serve(_ frame: String) {
        deliver(.success(frame))
    }

    func failReceive(_ error: Error) {
        deliver(.failure(error))
    }

    private func deliver(_ result: Result<String, Error>) {
        let waiting = lock.withLock { () -> CheckedContinuation<String, Error>? in
            if let waiter {
                self.waiter = nil
                return waiter
            }
            inbox.append(result)
            return nil
        }
        waiting?.resume(with: result)
    }

    func send(text: String) async throws {
        lock.withLock { sentTexts.append(text) }
        if text.contains("run-task"), startsOnRunTask {
            serve(Self.started)
        } else if text.contains("finish-task"), !holdsFinish {
            onFinish.forEach(serve)
        }
    }

    func send(binary: Data) async throws {
        lock.withLock { sentBinaries.append(binary) }
    }

    func receive() async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let ready = lock.withLock { () -> Result<String, Error>? in
                if closedFlag { return .failure(CancellationError()) }
                if !inbox.isEmpty { return inbox.removeFirst() }
                waiter = continuation
                return nil
            }
            if let ready { continuation.resume(with: ready) }
        }
    }

    /// A second connection to the same fake, after the first one ended.
    func reopen() {
        lock.withLock {
            closedFlag = false
            inbox = []
        }
    }

    func close() {
        let waiting = lock.withLock { () -> CheckedContinuation<String, Error>? in
            closedFlag = true
            defer { waiter = nil }
            return waiter
        }
        waiting?.resume(throwing: CancellationError())
    }

    static let started = #"{"header":{"event":"task-started","task_id":"qa"},"payload":{}}"#
    static let finished = #"{"header":{"event":"task-finished","task_id":"qa"},"payload":{"usage":{"duration":1}}}"#

    static func failed(_ code: String) -> String {
        #"{"header":{"event":"task-failed","task_id":"qa","error_code":"\#(code)","error_message":"qa-message"},"payload":{}}"#
    }

    static func sentence(_ id: Int, _ text: String, end: Bool, heartbeat: Bool = false) -> String {
        #"{"header":{"event":"result-generated","task_id":"qa"},"payload":{"output":{"sentence":{"sentence_id":\#(id),"text":"\#(text)","sentence_end":\#(end),"heartbeat":\#(heartbeat)}}}}"#
    }

    nonisolated(nonsending) static func eventually(_ what: String, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) async {
        for _ in 0..<3_000 {
            if condition() { return }
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(1))
        }
        XCTFail("timed out waiting for \(what)", file: file, line: line)
    }
}
