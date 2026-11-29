import XCTest
@testable import HEX

/// Labs › SenseVoice（中文） with Keep mic warm (fork): once the warm session is over, Dictate opens Hex
/// (upstream's cold start), Hex warms the mic again for the picked duration and records that
/// dictation, and later dictations stay in the keyboard through the warm session. Only the first
/// Dictate once the session's time has run out opens Hex.
@MainActor
final class ForkSenseVoiceWarmRestartTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() async throws {
        suiteName = "qa-fork-warm-restart.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    func testDictateOpensHexOnlyWhileSenseVoiceNeedsTheWarmSession() {
        func opensHex(applies: Bool = true, dropline: Bool = false, warm: WarmSessionDuration = .fiveMinutes, keyboardReads: Bool = false) -> Bool {
            ForkSenseVoiceWarmRestart.opensHex(applies: applies, droplineSelected: dropline, warmDuration: warm, keyboardReads: keyboardReads)
        }
        for warm in [WarmSessionDuration.fiveMinutes, .fifteenMinutes, .oneHour] {
            XCTAssertTrue(opensHex(warm: warm), "\(warm)")
        }
        XCTAssertFalse(opensHex(applies: false), "lab off, no model, or another language")
        XCTAssertFalse(opensHex(dropline: true), "Dropline writes the dictation first")
        XCTAssertFalse(opensHex(warm: .off), "Keep mic warm off")
        XCTAssertFalse(opensHex(keyboardReads: true), "the keyboard reads it with its own model")
    }

    /// A session Hex stopped answering with time left (iOS ended or suspended Hex) keeps Dictate in the
    /// keyboard until that time is up, and so does a Hex Dictate opened less than the picked duration ago.
    func testOnlyTheFirstDictateOnceTheWarmTimeRunsOutOpensHex() {
        let now = 30_000.0
        func hold(_ snapshot: KeyboardSnapshot, openedAt: TimeInterval? = nil, warm: WarmSessionDuration = .fiveMinutes) -> ForkSenseVoiceWarmRestart.Hold? {
            ForkSenseVoiceWarmRestart.hold(snapshot: snapshot, openedAt: openedAt, warmDuration: warm, now: now)
        }
        let ended = KeyboardSnapshot(state: .offline, heartbeat: 0, expiresAt: 0)
        XCTAssertNil(hold(KeyboardSnapshot(state: .ready, heartbeat: now - 1, expiresAt: now + 200)), "a live session takes it")
        XCTAssertNil(hold(ended), "its time ran out")
        XCTAssertEqual(hold(KeyboardSnapshot(state: .ready, heartbeat: now - 10, expiresAt: now + 200)), .hexNotAnswering(warmUntil: now + 200))
        XCTAssertEqual(hold(KeyboardSnapshot(state: .recording, heartbeat: now - 30, expiresAt: now + 200)), .hexNotAnswering(warmUntil: now + 200), "a recording Hex left")
        XCTAssertEqual(hold(ended, openedAt: now - 60), .openedRecently(at: now - 60))
        XCTAssertNil(hold(ended, openedAt: now - 300), "the picked 5 minutes since")
        XCTAssertEqual(hold(ended, openedAt: now - 20 * 60, warm: .oneHour), .openedRecently(at: now - 20 * 60))
        XCTAssertNil(hold(ended, openedAt: now - 20 * 60, warm: .fifteenMinutes))
    }

    /// What Hex writes for the keyboard: a session that runs out lets the next Dictate open Hex, even
    /// one Dictate opened; a session Hex stops answering doesn't until its time is up.
    func testHexsSnapshotHoldsDictateOnlyWhileTheSessionHasTimeLeft() async throws {
        var now = 40_000.0
        let openedAt = now
        let audio = CaptureAudio()
        let bridge = KeyboardBridge(defaults: defaults)
        let transcriber = ReadyTranscriber()
        let controller = DictationController(
            audio: audio,
            keyboardBridge: bridge,
            transcriber: transcriber,
            transcriberFactory: { transcriber },
            now: { now },
            autoPrepareOnInit: false
        )
        func hold() -> ForkSenseVoiceWarmRestart.Hold? {
            ForkSenseVoiceWarmRestart.hold(snapshot: bridge.snapshot(), openedAt: openedAt, warmDuration: .fiveMinutes, now: now)
        }
        controller.prepareModel()
        try await settle()
        controller.selectWarmDuration(.fiveMinutes)
        try await settle()
        XCTAssertTrue(controller.keyboardSessionEnabled)
        XCTAssertNil(hold(), "live")

        let answered = bridge.snapshot()
        now += 10
        XCTAssertEqual(hold(), .hexNotAnswering(warmUntil: answered.expiresAt), "Hex stopped answering")

        now = answered.expiresAt + 1
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(controller.keyboardSessionEnabled, "the session ran out")
        XCTAssertNil(hold())
    }

    /// Given the fork's reason (`ForkKeyboardSenseVoice.warmRestartReason`, in the keyboard's target,
    /// which these tests can't load), the route must open Hex with the cold start's URL from iOS 26,
    /// not say why with a line, and a live warm session must still take the dictation first.
    func testTheForksReasonOpensHexWithTheColdStartAndAWarmSessionStillComesFirst() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= KeyboardSelfDictation.firstVersion)
        let model = KeyboardViewModel()
        var opened: [URL] = []
        model.onOpenURL = { opened.append($0) }
        model.configureFixture(snapshot: .offline, now: 50_000)
        model.coldStartURL = KeyboardLaunchRequest.startRecording(jobID: "qa-job", requestedAt: 50_000, style: .polished).url
        model.opensHexReason = .openedHex
        XCTAssertEqual(model.route, .opensHex(.openedHex))
        XCTAssertNil(model.routeDictationBlock)
        XCTAssertTrue(model.dictationTapOpensHex)
        model.dictateWhereUnavailable()
        XCTAssertEqual(opened, [model.coldStartURL])
        XCTAssertNil(model.dictationBlock)

        model.configureFixture(snapshot: KeyboardSnapshot(state: .ready, heartbeat: 50_000, expiresAt: 50_300), now: 50_000)
        XCTAssertEqual(model.route, .warm)
    }

    /// Hex's side of the cold start once the warm session is over: the picked duration warms the
    /// mic again and the keyboard's job records at once; the pick stays.
    func testTheColdStartWarmsThePickedDurationAgainAndRecords() async throws {
        var now = 20_000.0
        let audio = CaptureAudio()
        let bridge = KeyboardBridge(defaults: defaults)
        let transcriber = ReadyTranscriber()
        let controller = DictationController(
            audio: audio,
            keyboardBridge: bridge,
            transcriber: transcriber,
            transcriberFactory: { transcriber },
            now: { now },
            autoPrepareOnInit: false
        )
        controller.prepareModel()
        try await settle()
        controller.selectWarmDuration(.fiveMinutes)
        try await settle()
        XCTAssertTrue(controller.keyboardSessionEnabled)
        controller.endWarmSession()
        XCTAssertFalse(controller.keyboardSessionEnabled)

        now += 600
        controller.handleKeyboardLaunch(.startRecording(jobID: "qa-cold-start", requestedAt: now, style: .polished))
        try await settle()
        XCTAssertEqual(controller.phase, .recording)
        XCTAssertTrue(controller.keyboardSessionEnabled, "warm again")
        XCTAssertEqual(controller.keyboardSessionRemaining, 300, accuracy: 1, "for the picked 5 minutes")
        XCTAssertEqual(bridge.snapshot().jobID, "qa-cold-start")
        XCTAssertEqual(bridge.warmDuration, .fiveMinutes)
        controller.endWarmSession()
    }

    private func settle() async throws {
        for _ in 0..<50 { await Task.yield() }
        try await Task.sleep(for: .milliseconds(20))
    }
}

@MainActor
private final class Capture: ActiveAudioCapture {
    let url: URL
    var isRecording = true
    var currentTime: TimeInterval = 1

    init(url: URL) {
        self.url = url
        FileManager.default.createFile(atPath: url.path, contents: Data("wav".utf8))
    }

    func normalizedPowerLevel() -> Float { 0.5 }
    func stop() { isRecording = false }
}

@MainActor
private final class CaptureAudio: AudioManaging {
    var isKeepaliveRunning = false
    var onSystemEvent: ((AudioSystemEvent) -> Void)?
    var onUnexpectedCaptureEnd: ((URL, Bool) -> Void)?

    func requestPermission() async -> Bool { true }
    func startKeepalive() throws { isKeepaliveRunning = true }
    func stopKeepalive() { isKeepaliveRunning = false }
    func deactivateSession() { isKeepaliveRunning = false }
    func beginCapture(at url: URL, maxDuration: TimeInterval, microphone: MicrophoneChoice) throws -> any ActiveAudioCapture {
        isKeepaliveRunning = false
        return Capture(url: url)
    }
}

private actor ReadyTranscriber: LocalTranscribing {
    nonisolated let engine: DictationEngine = .appleSpeech
    let languageName = "English"

    func prepare(progressHandler: @escaping @Sendable (ModelPreparationProgress) -> Void) async throws {
        progressHandler(ModelPreparationProgress(fractionCompleted: 1, detail: "Ready"))
    }

    func transcribe(_ audioURL: URL) async throws -> String { "" }
}
