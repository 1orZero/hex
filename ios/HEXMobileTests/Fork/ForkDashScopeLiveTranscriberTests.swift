import XCTest
@testable import HEX

/// The fork's live words while Qwen is selected (`ForkDashScopeLiveTranscriber`) and the
/// handoff of its task to the final text, against a fake DashScope WebSocket.
@MainActor
final class ForkDashScopeLiveTranscriberTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!
    private var socket: FakeDashScopeSocket!
    private var connector: FakeDashScopeConnector!
    private var clock: FakeDroplineClock!
    private var handoff = ForkDashScopeHandoff()
    private var secrets: FakeDashScopeSecrets!

    override func setUp() {
        super.setUp()
        suiteName = "qa-fork-dashscope-live-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        connector = FakeDashScopeConnector()
        socket = connector.socket
        clock = FakeDroplineClock(now: Date(timeIntervalSince1970: 1_800_000_000))
        handoff = ForkDashScopeHandoff(clock: clock)
        secrets = FakeDashScopeSecrets()
        secrets.stored = "sk-qa-key"
        ForkDashScopeSettings(defaults: defaults).isEnabled = true
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func recognition() -> ForkDashScopeRecognition {
        var recognition = ForkDashScopeRecognition(
            settings: ForkDashScopeSettings(defaults: defaults),
            secrets: secrets,
            connector: connector,
            clock: clock,
            handoff: handoff,
            encode: { _ in Data(repeating: 7, count: 6_400) }
        )
        recognition.seconds = { _ in 5 }
        return recognition
    }

    private func makeLive(sampleRate: Double = 16_000) -> ForkDashScopeLiveTranscriber {
        let recognition = recognition()
        return ForkDashScopeLiveTranscriber(sampleRate: sampleRate, handoff: handoff) {
            recognition.makeRun(format: "pcm", hints: ["qa-hint"])
        }
    }

    private func pcm(seconds: Double, sampleRate: Double = 16_000, value: Int16 = 1_000) -> Data {
        Data(repeating: UInt8(truncatingIfNeeded: value), count: Int(seconds * sampleRate) * 2)
    }

    // MARK: - Source

    func testNoSourceUnlessSelectedWithAKey() {
        let settings = ForkDashScopeSettings(defaults: defaults)
        settings.isEnabled = false
        XCTAssertNil(ForkDashScopeLiveWords.source(sampleRate: 16_000, recognition: recognition()))
        settings.isEnabled = true
        secrets.stored = nil
        XCTAssertNil(ForkDashScopeLiveWords.source(sampleRate: 16_000, recognition: recognition()))
        secrets.stored = "sk-qa-key"
        XCTAssertNotNil(ForkDashScopeLiveWords.source(sampleRate: 16_000, recognition: recognition()))
    }

    // MARK: - Audio

    func testNothingConnectsBeforeTheFirstAudio() {
        let live = makeLive()
        live.stop()
        XCTAssertEqual(connector.connects, 0)
        XCTAssertTrue(handoff.take() == nil, "no audio, nothing to hand off")
    }

    func testAudioBeforeTaskStartedIsQueuedAndGoesOutInOrder() async {
        socket.startsOnRunTask = false
        let live = makeLive()
        live.append(Data(repeating: 1, count: 3_200))
        live.append(Data(repeating: 2, count: 3_200))
        await FakeDashScopeSocket.eventually("run-task sent") { self.socket.texts.count == 1 }
        XCTAssertTrue(socket.texts[0].contains("run-task"))
        XCTAssertTrue(socket.binaries.isEmpty, "no audio goes out before task-started")

        socket.serve(FakeDashScopeSocket.started)
        live.append(Data(repeating: 3, count: 3_200))
        await FakeDashScopeSocket.eventually("audio sent") { self.socket.binaries.count == 3 }
        XCTAssertEqual(socket.binaries.map { $0[0] }, [1, 2, 3])
        live.stop()
    }

    func testAudioAt48KilohertzGoesOutAs16KilohertzSamples() async {
        let live = makeLive(sampleRate: 48_000)
        for _ in 0..<10 { live.append(pcm(seconds: 0.1, sampleRate: 48_000)) }
        await FakeDashScopeSocket.eventually("audio sent") { self.socket.binaries.count >= 9 }
        let bytes = socket.binaries.reduce(0) { $0 + $1.count }
        XCTAssertEqual(Double(bytes), 32_000, accuracy: 1_000, "one second at 16 kHz, 16-bit")
        live.stop()
    }

    // MARK: - Words

    func testSettledAndTentativeWordsAreTraditionalChinese() async {
        let live = makeLive()
        var shown: [LiveTranscript] = []
        live.onUpdate = { shown.append($0) }
        live.append(pcm(seconds: 0.1))
        await FakeDashScopeSocket.eventually("started") { !self.socket.texts.isEmpty }
        socket.serve(FakeDashScopeSocket.sentence(1, "qa-请打开软件", end: false))
        await FakeDashScopeSocket.eventually("first words") { shown.count == 1 }
        socket.serve(FakeDashScopeSocket.sentence(1, "qa-请打开软件。", end: true))
        socket.serve(FakeDashScopeSocket.sentence(2, "qa-读取", end: false))
        socket.serve(FakeDashScopeSocket.sentence(2, "", end: true, heartbeat: true))
        await FakeDashScopeSocket.eventually("second sentence") { shown.last?.tentative == "qa-讀取" }

        XCTAssertEqual(shown.first, LiveTranscript(settled: "", tentative: "qa-請打開軟件"))
        XCTAssertEqual(shown.last, LiveTranscript(settled: "qa-請打開軟件。", tentative: "qa-讀取"))
        live.stop()
    }

    func testAFailureIsReportedOnce() async {
        let live = makeLive()
        var reasons: [String] = []
        live.onFailure = { reasons.append($0) }
        live.append(pcm(seconds: 0.1))
        await FakeDashScopeSocket.eventually("started") { !self.socket.texts.isEmpty }
        socket.serve(FakeDashScopeSocket.failed("qa-code"))
        await FakeDashScopeSocket.eventually("failure") { !reasons.isEmpty }
        live.append(pcm(seconds: 0.1))
        socket.failReceive(ForkDashScopeFailure.network)
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(reasons, ["DashScope 錯誤（qa-code）"])
        live.stop()
    }

    func testATaskThatIsNeverStartedTimesOut() async {
        socket.startsOnRunTask = false
        clock.timesOut = true
        let live = makeLive()
        var reasons: [String] = []
        live.onFailure = { reasons.append($0) }
        live.append(pcm(seconds: 0.1))
        await FakeDashScopeSocket.eventually("timeout") { !reasons.isEmpty }
        XCTAssertEqual(reasons, ["逾時"])
        live.stop()
    }

    // MARK: - Stop and handoff

    func testStopFinishesTheTaskAndParksItWithTheAudioItWasGiven() async throws {
        socket.onFinish = [FakeDashScopeSocket.sentence(1, "qa-final", end: true), FakeDashScopeSocket.finished]
        let live = makeLive()
        var shown: [LiveTranscript] = []
        live.onUpdate = { shown.append($0) }
        for _ in 0..<10 { live.append(pcm(seconds: 0.1)) }
        await FakeDashScopeSocket.eventually("audio sent") { self.socket.binaries.count == 10 }
        live.stop()

        let parked = try XCTUnwrap(handoff.take())
        XCTAssertEqual(parked.fedSeconds, 1, accuracy: 0.001)
        let answer = try await parked.answer.value
        XCTAssertEqual(answer.text, "qa-final")
        XCTAssertTrue(socket.texts.last?.contains("finish-task") ?? false)
        XCTAssertTrue(shown.isEmpty, "no words are shown after stop")
    }

    func testFinalTextTakesTheParkedAnswerWithoutResending() async throws {
        socket.onFinish = [FakeDashScopeSocket.sentence(1, "qa-heard", end: true), FakeDashScopeSocket.finished]
        let live = makeLive()
        live.append(pcm(seconds: 5))
        await FakeDashScopeSocket.eventually("audio sent") { !self.socket.binaries.isEmpty }
        live.stop()

        let result = try await recognition().recognize(URL(fileURLWithPath: "/qa.wav"), hints: [], budget: .seconds(20)) { "qa-local" }
        guard case .dashScope(let answer) = result else { return XCTFail("expected Qwen") }
        XCTAssertEqual(answer.text, "qa-heard")
        XCTAssertEqual(connector.connects, 1, "no new connection: the recording isn't sent again")
    }

    func testAShortHandoffSendsTheWholeRecordingAgain() async throws {
        socket.onFinish = [FakeDashScopeSocket.sentence(1, "qa-again", end: true), FakeDashScopeSocket.finished]
        let live = makeLive()
        live.append(pcm(seconds: 2))
        await FakeDashScopeSocket.eventually("audio sent") { !self.socket.binaries.isEmpty }
        live.stop()
        XCTAssertEqual(connector.connects, 1)
        await FakeDashScopeSocket.eventually("first task finished") { self.socket.isClosed }
        socket.reopen()

        let result = try await recognition().recognize(URL(fileURLWithPath: "/qa.wav"), hints: [], budget: .seconds(20)) { "qa-local" }
        guard case .dashScope(let answer) = result else { return XCTFail("expected Qwen") }
        XCTAssertEqual(answer.text, "qa-again")
        XCTAssertEqual(connector.connects, 2)
        XCTAssertTrue(socket.texts.contains { $0.contains(#""format":"opus""#) })
    }

    func testARefusedKeyInTheParkedTaskIsNotSentAgain() async throws {
        handoff.park(.init(
            answer: Task { throw ForkDashScopeFailure.keyRefused(status: 401) },
            fedSeconds: 5,
            at: .now
        ))
        let result = try await recognition().recognize(URL(fileURLWithPath: "/qa.wav"), hints: [], budget: .seconds(20)) { "qa-local" }
        guard case .local(let text, let fallback) = result else { return XCTFail("expected local") }
        XCTAssertEqual(text, "qa-local")
        XCTAssertEqual(fallback, .keyRefused(status: 401))
        XCTAssertEqual(connector.connects, 0)
    }

    func testAParkedTimeoutIsSentAgain() async throws {
        socket.onFinish = [FakeDashScopeSocket.sentence(1, "qa-retry", end: true), FakeDashScopeSocket.finished]
        handoff.park(.init(answer: Task { throw ForkDashScopeFailure.timeout }, fedSeconds: 5, at: .now))
        let result = try await recognition().recognize(URL(fileURLWithPath: "/qa.wav"), hints: [], budget: .seconds(20)) { "qa-local" }
        guard case .dashScope(let answer) = result else { return XCTFail("expected Qwen") }
        XCTAssertEqual(answer.text, "qa-retry")
        XCTAssertEqual(connector.connects, 1)
    }

    func testAParkedAnswerOlderThanFiveSecondsIsNotTaken() {
        let answer = Task<ForkDashScopeAnswer, Error> { try await Task.sleep(for: .seconds(3600)); return ForkDashScopeAnswer(text: "") }
        handoff.park(.init(answer: answer, fedSeconds: 1, at: .now))
        XCTAssertNil(handoff.take(now: .now + .seconds(6)))
        XCTAssertTrue(answer.isCancelled)
    }

    func testAParkedAnswerNobodyTakesIsCancelledAfterFifteenSeconds() async {
        clock.timesOut = true
        let answer = Task<ForkDashScopeAnswer, Error> { try await Task.sleep(for: .seconds(3600)); return ForkDashScopeAnswer(text: "") }
        handoff.park(.init(answer: answer, fedSeconds: 1, at: .now))
        await FakeDashScopeSocket.eventually("expiry") { answer.isCancelled }
        XCTAssertNil(handoff.take())
    }

    func testParkingAgainCancelsTheOldAnswer() {
        let old = Task<ForkDashScopeAnswer, Error> { try await Task.sleep(for: .seconds(3600)); return ForkDashScopeAnswer(text: "") }
        handoff.park(.init(answer: old, fedSeconds: 1, at: .now))
        handoff.park(.init(answer: Task { ForkDashScopeAnswer(text: "qa") }, fedSeconds: 1, at: .now))
        XCTAssertTrue(old.isCancelled)
        handoff.clear()
    }
}
