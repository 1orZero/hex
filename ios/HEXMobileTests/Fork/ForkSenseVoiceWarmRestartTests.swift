import XCTest
@testable import HEX

/// Labs › SenseVoice（中文） with Keep mic warm (fork): once the warm session is over, Dictate opens Hex
/// (upstream's cold start), Hex warms the mic again for the picked duration and records that
/// dictation, and later dictations stay in the keyboard through the warm session.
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
