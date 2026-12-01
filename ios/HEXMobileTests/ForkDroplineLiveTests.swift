import AVFAudio
import UIKit
import XCTest
@testable import HEX

/// The fork's live words while Dropline is selected (`ForkDroplineLiveWords`): drafts of the
/// recording so far every 2 s of audio, at most two out at once and within the per-minute
/// budget, none past 180 s, Listening… until the first text, older answers dropped, every
/// request cancelled on stop, one session with the final text, and no other engine; and the
/// last live text standing in for a final text that fails.
@MainActor
final class ForkDroplineLiveTests: XCTestCase {
    private let endpoint = URL(string: "https://qa-worker.example/v1/dropline-private/token")!
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "qa-fork-dropline-live-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    // MARK: - Rounds

    func testDraftsGoOutEveryTwoSecondsOfAudioWithTheRecordingSoFar() async {
        let sender = DraftSender()
        let live = makeLive(sender)
        var shown: [String] = []
        live.onUpdate = { shown.append($0.text) }

        feed(live, seconds: 1.9)
        XCTAssertEqual(sender.calls, 0)
        for round in 1...3 {
            sender.enqueue(.success(ForkDroplineAnswer(text: "qa-draft-\(round)", language: nil)))
            feed(live, seconds: round == 1 ? 0.1 : 2)
            await eventually("draft \(round) shown") { shown.count == round }
        }

        XCTAssertEqual(sender.audioSeconds, [2, 4, 6])
        XCTAssertEqual(shown, ["qa-draft-1", "qa-draft-2", "qa-draft-3"])
        XCTAssertEqual(live.sent, 3)
        XCTAssertEqual(live.skipped, 0)
    }

    func testUpToTwoRequestsGoOutAtOnceAndAThirdRoundIsSkipped() async {
        let sender = DraftSender()
        let live = makeLive(sender)
        var shown: [String] = []
        live.onUpdate = { shown.append($0.text) }

        feed(live, seconds: 2)
        await eventually("the first request out") { sender.waiting == 1 }
        feed(live, seconds: 2)
        await eventually("the second request out") { sender.waiting == 2 }
        feed(live, seconds: 2)
        XCTAssertEqual(sender.calls, 2, "the round at 6 s waits for nothing: two are out, so it is skipped")
        XCTAssertEqual(live.skipped, 1)

        sender.answer("qa-draft-1", request: 1)
        await eventually("the first text") { shown == ["qa-draft-1"] }
        feed(live, seconds: 2)
        await eventually("the next request") { sender.calls == 3 }

        XCTAssertEqual(sender.audioSeconds, [2, 4, 8])
        XCTAssertEqual(live.sent, 3)
        XCTAssertEqual(live.skipped, 1)
        live.stop()
    }

    func testListeningShowsUntilTheFirstTextArrives() async {
        let sender = DraftSender()
        let live = makeLive(sender)
        let text = LiveDictationText()
        // What `KeyboardLiveDictation.attach` does with a source.
        text.begin(showsPreview: true, typesIntoField: false)
        live.onUpdate = { text.update($0) }
        let preview = LiveDictationPreviewView(frame: CGRect(x: 0, y: 0, width: 390, height: 216))
        preview.textInsets = UIEdgeInsets(top: 12, left: 16, bottom: 12, right: 16)

        preview.show(text.transcript ?? LiveTranscript())
        XCTAssertEqual(text.transcript, LiveTranscript())
        XCTAssertEqual(preview.accessibilityLabel, "Listening…")
        attachRender(of: preview, named: "fork-dropline-live-1-listening")

        sender.enqueue(.success(ForkDroplineAnswer(text: "", language: nil)))
        feed(live, seconds: 2)
        await eventually("the empty answer") { sender.calls == 1 && live.sent == 1 }
        await settle()
        XCTAssertEqual(text.transcript, LiveTranscript(), "no speech yet: still Listening…")

        sender.enqueue(.success(ForkDroplineAnswer(text: "qa-今天下午三點開會", language: "zh")))
        feed(live, seconds: 2)
        await eventually("the first text") { text.transcript?.text == "qa-今天下午三點開會" }
        preview.show(text.transcript ?? LiveTranscript())
        XCTAssertEqual(preview.accessibilityLabel, "qa-今天下午三點開會")
        attachRender(of: preview, named: "fork-dropline-live-2-first-text")
        live.stop()
    }

    func testNoRequestAfter180SecondsAndTheLastTextStays() async {
        let sender = DraftSender()
        let live = makeLive(sender)
        var shown: [String] = []
        live.onUpdate = { shown.append($0.text) }

        for round in 1...90 {
            sender.enqueue(.success(ForkDroplineAnswer(text: "qa-draft-\(round)", language: nil)))
            feed(live, seconds: 2, chunk: 1)
            await eventually("draft \(round)") { shown.count == round }
        }
        sender.enqueue(.success(ForkDroplineAnswer(text: "qa-too-late", language: nil)))
        feed(live, seconds: 20, chunk: 1)
        await settle()

        XCTAssertEqual(sender.calls, 90)
        XCTAssertEqual(sender.audioSeconds.last, 180)
        XCTAssertEqual(shown.last, "qa-draft-90")
        live.stop()
    }

    func testTooManyRequestsStopsTheDraftsAndKeepsTheText() async {
        let sender = DraftSender()
        let live = makeLive(sender)
        var shown: [String] = []
        live.onUpdate = { shown.append($0.text) }

        sender.enqueue(.success(ForkDroplineAnswer(text: "qa-draft-1", language: nil)))
        feed(live, seconds: 2)
        await eventually("the first text") { shown.count == 1 }
        sender.enqueue(.failure(ForkDroplineFailure.http(status: 429)))
        feed(live, seconds: 2)
        await eventually("the refused request back") { sender.calls == 2 && sender.waiting == 0 }
        await settle()
        feed(live, seconds: 12)
        await settle()

        XCTAssertEqual(sender.calls, 2, "Dropline's limit is left for the final text")
        XCTAssertEqual(shown, ["qa-draft-1"])
        live.stop()
    }

    func testATimeoutLeavesTheNextRoundsGoing() async {
        let sender = DraftSender()
        let live = makeLive(sender)
        var shown: [String] = []
        live.onUpdate = { shown.append($0.text) }

        sender.enqueue(.failure(ForkDroplineFailure.timeout))
        feed(live, seconds: 2)
        await eventually("the failed request back") { sender.calls == 1 && sender.waiting == 0 }
        await settle()
        sender.enqueue(.success(ForkDroplineAnswer(text: "qa-draft-2", language: nil)))
        feed(live, seconds: 2)
        await eventually("the next text") { shown == ["qa-draft-2"] }
        live.stop()
    }

    func testStopDropsTheRequestOutAndShowsNothingMore() async {
        let sender = DraftSender()
        let live = makeLive(sender)
        var shown: [String] = []
        live.onUpdate = { shown.append($0.text) }

        feed(live, seconds: 2)
        await eventually("the request out") { sender.waiting == 1 }
        live.stop()
        sender.answer("qa-late")
        feed(live, seconds: 8)
        await settle()

        XCTAssertEqual(shown, [])
        XCTAssertEqual(sender.calls, 1)
    }

    func testAnOlderAnswerArrivingAfterANewerOneIsDropped() async {
        let sender = DraftSender()
        let live = makeLive(sender)
        var shown: [String] = []
        live.onUpdate = { shown.append($0.text) }

        feed(live, seconds: 2)
        feed(live, seconds: 2)
        await eventually("both requests out") { sender.waiting == 2 }
        sender.answer("qa-newer", request: 2)
        await eventually("the newer text") { shown == ["qa-newer"] }
        sender.answer("qa-older", request: 1)
        await eventually("the older answer dropped") { live.stale == 1 }
        await settle()

        XCTAssertEqual(shown, ["qa-newer"])
        XCTAssertEqual(live.stale, 1)
        live.stop()
    }

    func testStopCancelsEveryRequestOutAndShowsNothingMore() async {
        let sender = DraftSender()
        let live = makeLive(sender)
        var shown: [String] = []
        live.onUpdate = { shown.append($0.text) }

        feed(live, seconds: 2)
        feed(live, seconds: 2)
        await eventually("both requests out") { sender.waiting == 2 }
        live.stop()
        await eventually("both cancelled") { sender.cancelled == 2 }
        sender.answer("qa-late")
        feed(live, seconds: 8)
        await settle()

        XCTAssertEqual(shown, [])
        XCTAssertEqual(sender.cancelled, 2)
        XCTAssertEqual(sender.calls, 2)
    }

    func testStopCancelsTheDraftsHTTPRequest() async throws {
        let http = HangingDroplineHTTP()
        let clock = FakeDroplineClock(now: Date(timeIntervalSince1970: 1_800_000_000))
        let tokens = ForkDroplineTokenCache()
        let recognition = makeRecognition(http: http, clock: clock, tokens: tokens)
        await tokens.store(
            ForkDroplineAccessToken(value: "qa-access", expiresAt: clock.now().addingTimeInterval(3600)),
            for: ForkDroplineCredential(endpoint: endpoint, bearer: "qa-bearer")
        )
        let live = try XCTUnwrap(ForkDroplineLiveWords.source(sampleRate: 16_000, recognition: recognition, hints: []))

        feed(live, seconds: 2)
        await eventually("the draft's request on the wire") { http.requests == 1 }
        XCTAssertEqual(http.cancelled, 0)
        live.stop()
        await eventually("the request cancelled on the wire") { http.cancelled == 1 }
    }

    func testDraftsStopAtTheRequestBudgetAndResumeAsTheWindowMoves() async {
        let sender = DraftSender()
        let clock = FakeDroplineClock(now: Date(timeIntervalSince1970: 1_800_000_000))
        let live = makeLive(sender, window: ForkDroplineRequestWindow(clock: clock, draftLimit: 3))
        var shown: [String] = []
        live.onUpdate = { shown.append($0.text) }

        for round in 1...3 {
            sender.enqueue(.success(ForkDroplineAnswer(text: "qa-draft-\(round)", language: nil)))
            feed(live, seconds: 2)
            await eventually("draft \(round) shown") { shown.count == round }
        }
        feed(live, seconds: 2)
        await settle()
        XCTAssertEqual(sender.calls, 3, "the fourth round has no budget")
        XCTAssertEqual(live.skipped, 1)

        clock.advance(60)
        sender.enqueue(.success(ForkDroplineAnswer(text: "qa-draft-4", language: nil)))
        feed(live, seconds: 2)
        await eventually("the draft after the window moved") { shown.count == 4 }

        XCTAssertEqual(sender.audioSeconds, [2, 4, 6, 10])
        XCTAssertEqual(live.skipped, 1)
        live.stop()
    }

    func testA48kHzCaptureGoesOutAt16kHz() async {
        let sender = DraftSender()
        let live = makeLive(sender, sampleRate: 48_000)

        feed(live, seconds: 2.3, rate: 48_000)
        await eventually("the first request") { sender.calls == 1 }

        let seconds = try? XCTUnwrap(sender.audioSeconds.first)
        XCTAssertGreaterThanOrEqual(seconds ?? 0, 2)
        XCTAssertLessThan(seconds ?? 0, 2.2)
        live.stop()
    }

    // MARK: - Dropline selected or not

    func testDroplineLiveWordsOnlyWhileDroplineIsSelected() {
        let settings = ForkDroplineSettings(defaults: defaults)
        let recognition = ForkDroplineRecognition(settings: settings, secrets: FakeDroplineSecrets())

        XCTAssertFalse(settings.isSelected)
        XCTAssertNil(ForkDroplineLiveWords.source(sampleRate: 16_000, recognition: recognition, hints: []))
        settings.isEnabled = true
        XCTAssertFalse(settings.isSelected, "no endpoint yet")
        XCTAssertNil(ForkDroplineLiveWords.source(sampleRate: 16_000, recognition: recognition, hints: []))
        settings.endpoint = endpoint
        XCTAssertTrue(settings.isSelected, "the keyboard's speech model doesn't load either")
        XCTAssertNotNil(ForkDroplineLiveWords.source(sampleRate: 16_000, recognition: recognition, hints: []))
        settings.isEnabled = false
        XCTAssertNil(ForkDroplineLiveWords.source(sampleRate: 48_000, recognition: recognition, hints: []))
    }

    func testDraftsAndTheFinalTextGoOutInOneSessionWithTheVocabularyAndNoOtherEngine() async throws {
        let http = FakeDroplineHTTP()
        let clock = FakeDroplineClock(now: Date(timeIntervalSince1970: 1_800_000_000))
        let tokens = ForkDroplineTokenCache()
        let recognition = makeRecognition(http: http, clock: clock, tokens: tokens)
        await tokens.store(
            ForkDroplineAccessToken(value: "qa-access", expiresAt: clock.now().addingTimeInterval(3600)),
            for: ForkDroplineCredential(endpoint: endpoint, bearer: "qa-bearer")
        )
        http.enqueue(FakeDroplineHTTP.json(200, [:]))
        await recognition.prepare(hints: ["qa-Dropline"])
        let session = try XCTUnwrap(
            ((JSONSerialization.jsonObject(with: http.requests[0].httpBody ?? Data()) as? [String: Any])?["client"] as? [String: Any])?["session_id"] as? String
        )

        let live = try XCTUnwrap(ForkDroplineLiveWords.source(sampleRate: 16_000, recognition: recognition, hints: ["qa-Dropline"]))
        var shown: [String] = []
        live.onUpdate = { shown.append($0.text) }
        http.enqueue(FakeDroplineHTTP.json(200, ["final_text": "qa-第一段"]))
        feed(live, seconds: 2)
        await eventually("draft 1") { shown.count == 1 }
        clock.advance(2)
        http.enqueue(FakeDroplineHTTP.json(200, ["final_text": "qa-第一段第二段"]))
        feed(live, seconds: 2)
        await eventually("draft 2") { shown.count == 2 }
        live.stop()

        clock.advance(150)
        let local = ForkDroplineCounter()
        http.enqueue(FakeDroplineHTTP.json(200, ["final_text": "qa-第一段第二段。"]))
        let result = try await recognition.recognize(URL(fileURLWithPath: "/tmp/qa.wav"), hints: ["qa-Dropline"]) {
            local.increment()
            return "qa-local"
        }

        guard case .dropline(let answer) = result else { return XCTFail("expected Dropline's text") }
        XCTAssertEqual(answer.text, "qa-第一段第二段。")
        XCTAssertEqual(shown, ["qa-第一段", "qa-第一段第二段"])
        XCTAssertEqual(local.value, 0, "no local engine while Dropline answers")
        let dictations = http.requests.filter { $0.url?.path == "/client/dictate" }
        XCTAssertEqual(dictations.count, 3)
        for request in dictations {
            let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            XCTAssertTrue(body.contains(#""session_id":"\#(session)""#), "every request in the prepared session")
            XCTAssertTrue(body.contains(#""text":"qa-Dropline""#), "with the vocabulary as context")
        }
        XCTAssertNil(ForkDroplineSettings(defaults: defaults).lastFallback)
    }

    func testTheLocalEngineRunsOnlyWhenDroplinesFinalTextFails() async throws {
        let http = FakeDroplineHTTP()
        let clock = FakeDroplineClock(now: Date(timeIntervalSince1970: 1_800_000_000))
        let tokens = ForkDroplineTokenCache()
        let recognition = makeRecognition(http: http, clock: clock, tokens: tokens)
        await tokens.store(
            ForkDroplineAccessToken(value: "qa-access", expiresAt: clock.now().addingTimeInterval(3600)),
            for: ForkDroplineCredential(endpoint: endpoint, bearer: "qa-bearer")
        )
        let local = ForkDroplineCounter()
        let url = URL(fileURLWithPath: "/tmp/qa.wav")

        http.enqueue(FakeDroplineHTTP.json(500, [:]))
        do {
            _ = try await recognition.draft([[Int16](repeating: 0, count: 16_000)], hints: [])
            XCTFail("expected the draft to fail")
        } catch {
            XCTAssertEqual(error as? ForkDroplineFailure, .http(status: 500))
        }
        XCTAssertNil(ForkDroplineSettings(defaults: defaults).lastFallback, "a draft never records a fallback")

        http.enqueue(FakeDroplineHTTP.json(200, ["final_text": "qa-ok"]))
        _ = try await recognition.recognize(url, hints: []) { local.increment(); return "qa-local" }
        XCTAssertEqual(local.value, 0)

        http.enqueue(FakeDroplineHTTP.json(500, [:]))
        let fallback = try await recognition.recognize(url, hints: []) { local.increment(); return "qa-local" }
        guard case .local(let text, let failure) = fallback else { return XCTFail("expected the local engine") }
        XCTAssertEqual(text, "qa-local")
        XCTAssertEqual(failure, .http(status: 500))
        XCTAssertEqual(local.value, 1)
        XCTAssertEqual(ForkDroplineSettings(defaults: defaults).lastFallback?.reason, "HTTP 500")
    }

    // MARK: - Live text standing in for the final text

    func testStopParksTheLastShownTextWithItsCoverage() async throws {
        let handoff = ForkDroplineLiveHandoff()
        let chunks = toneChunks(seconds: 5, tone: { _ in true })
        let url = try writeRecording(chunks)
        defer { try? FileManager.default.removeItem(at: url) }

        await parkLiveText(chunks, answers: ["qa-draft-2", "qa-draft-4"], handoff: handoff)

        let parked = try XCTUnwrap(handoff.take(for: url))
        XCTAssertEqual(parked.text, "qa-draft-4")
        XCTAssertEqual(parked.coveredSeconds, 4)
        XCTAssertEqual(parked.recording.frames, 80_000)
        XCTAssertNil(handoff.take(for: url), "taking empties the slot")
    }

    func testStopParksNothingBeforeTheFirstText() async throws {
        let handoff = ForkDroplineLiveHandoff()
        let sender = DraftSender()
        let live = makeLive(sender, handoff: handoff)
        let url = try silentRecording(seconds: 2)
        defer { try? FileManager.default.removeItem(at: url) }

        sender.enqueue(.success(ForkDroplineAnswer(text: "", language: nil)))
        feed(live, seconds: 2)
        await eventually("the empty answer") { sender.calls == 1 && live.sent == 1 }
        await settle()
        live.stop()

        XCTAssertNil(handoff.take(for: url))
    }

    func testIDCountsAudioAfterDraftsStop() async throws {
        let handoff = ForkDroplineLiveHandoff()
        let sender = DraftSender()
        let live = makeLive(sender, handoff: handoff)
        var shown: [String] = []
        live.onUpdate = { shown.append($0.text) }

        for round in 1...90 {
            sender.enqueue(.success(ForkDroplineAnswer(text: "qa-draft-\(round)", language: nil)))
            feed(live, seconds: 2, chunk: 1)
            await eventually("draft \(round)") { shown.count == round }
        }
        feed(live, seconds: 1, chunk: 1)
        await settle()
        XCTAssertEqual(sender.calls, 90, "past 180 s no request goes out")
        feed(live, seconds: 0.5, chunk: 0.5)
        live.stop()

        let url = try writeRecording([[Int16]](repeating: [Int16](repeating: 0, count: 16_000), count: 181) + [[Int16](repeating: 0, count: 8_000)])
        defer { try? FileManager.default.removeItem(at: url) }
        let parked = try XCTUnwrap(handoff.take(for: url), "the ID still counts the audio after the drafts stopped")
        XCTAssertEqual(parked.recording.frames, 181 * 16_000 + 8_000)
        XCTAssertEqual(parked.text, "qa-draft-90")
        XCTAssertEqual(parked.coveredSeconds, 180)
    }

    func testAFailedFinalTextUsesLiveTextThatCoversTheRecording() async throws {
        for failure in [FakeDroplineHTTP.json(503, [:]), { @Sendable _ in throw URLError(.timedOut) }] as [FakeDroplineHTTP.Handler] {
            let handoff = ForkDroplineLiveHandoff()
            let chunks = toneChunks(seconds: 5, tone: { _ in true })
            let url = try writeRecording(chunks)
            defer { try? FileManager.default.removeItem(at: url) }
            await parkLiveText(chunks, answers: ["qa-draft-2", "qa-draft-4"], handoff: handoff)
            let http = FakeDroplineHTTP()
            let (recognition, _) = await makeStoredRecognition(http: http, handoff: handoff)
            http.enqueue(failure)
            let local = ForkDroplineCounter()

            let result = try await recognition.recognize(url, hints: []) { local.increment(); return "qa-local" }

            guard case .dropline(let answer) = result else { return XCTFail("expected the live text") }
            XCTAssertEqual(answer.text, "qa-draft-4")
            XCTAssertTrue(answer.fromLiveText)
            XCTAssertEqual(local.value, 0)
            let fallback = try XCTUnwrap(ForkDroplineSettings(defaults: defaults).lastFallback)
            XCTAssertTrue(fallback.reason == "HTTP 503" || fallback.reason == ForkDroplineFailure.timeout.reason)
            XCTAssertTrue(fallback.usedLiveText)
        }
    }

    func testLiveTextMoreThanTwoSecondsShortRunsTheLocalEngine() async throws {
        let handoff = ForkDroplineLiveHandoff()
        let chunks = toneChunks(seconds: 7, tone: { _ in true })
        let url = try writeRecording(chunks)
        defer { try? FileManager.default.removeItem(at: url) }
        await parkLiveText(chunks, answers: ["qa-draft-2", "qa-draft-4"], handoff: handoff)
        let http = FakeDroplineHTTP()
        let (recognition, _) = await makeStoredRecognition(http: http, handoff: handoff)
        http.enqueue(FakeDroplineHTTP.json(503, [:]))
        let local = ForkDroplineCounter()

        let result = try await recognition.recognize(url, hints: []) { local.increment(); return "qa-local" }

        guard case .local(let text, let failure) = result else { return XCTFail("expected the local engine") }
        XCTAssertEqual(text, "qa-local")
        XCTAssertEqual(failure, .http(status: 503))
        XCTAssertEqual(local.value, 1)
        XCTAssertEqual(ForkDroplineSettings(defaults: defaults).lastFallback?.usedLiveText, false)
    }

    func testLiveTextOfAnotherRecordingIsNotUsed() async throws {
        let handoff = ForkDroplineLiveHandoff()
        await parkLiveText(toneChunks(seconds: 5, tone: { _ in true }), answers: ["qa-draft-2", "qa-draft-4"], handoff: handoff)
        let other = toneChunks(seconds: 5, tone: { $0 >= 1 })
        let url = try writeRecording(other)
        defer { try? FileManager.default.removeItem(at: url) }
        let http = FakeDroplineHTTP()
        let (recognition, _) = await makeStoredRecognition(http: http, handoff: handoff)
        http.enqueue(FakeDroplineHTTP.json(503, [:]))
        let local = ForkDroplineCounter()

        let result = try await recognition.recognize(url, hints: []) { local.increment(); return "qa-local" }

        guard case .local = result else { return XCTFail("a text of another recording must not stand in") }
        XCTAssertEqual(local.value, 1)
    }

    func testAParkedTextOlderThanFiveSecondsIsDropped() throws {
        let handoff = ForkDroplineLiveHandoff()
        let url = try silentRecording(seconds: 5)
        defer { try? FileManager.default.removeItem(at: url) }
        let recording = try XCTUnwrap(ForkDashScopeRecordingID(fileAt: url))
        let at = ContinuousClock.now
        let parked = ForkDroplineLiveHandoff.Parked(text: "qa-draft", coveredSeconds: 4, recording: recording, at: at)

        handoff.park(parked)
        XCTAssertEqual(handoff.take(for: url, now: at + .seconds(4)), parked, "fresh enough")

        handoff.park(parked)
        XCTAssertNil(handoff.take(for: url, now: at + .seconds(6)))
        XCTAssertNil(handoff.take(for: url, now: at), "the slot is empty after the late take")
    }

    func testAnEmptyFinalTextEndsQuietlyEvenWithLiveText() async throws {
        let handoff = ForkDroplineLiveHandoff()
        let chunks = toneChunks(seconds: 5, tone: { _ in true })
        let url = try writeRecording(chunks)
        defer { try? FileManager.default.removeItem(at: url) }
        await parkLiveText(chunks, answers: ["qa-draft-2", "qa-draft-4"], handoff: handoff)
        let http = FakeDroplineHTTP()
        let (recognition, _) = await makeStoredRecognition(http: http, handoff: handoff)
        http.enqueue(FakeDroplineHTTP.json(200, ["final_text": ""]))

        let result = try await recognition.recognize(url, hints: []) { "qa-local" }

        guard case .dropline(let answer) = result else { return XCTFail("expected Dropline's answer") }
        XCTAssertEqual(answer.text, "")
        XCTAssertFalse(answer.fromLiveText)
        XCTAssertThrowsError(try answer.spokenText()) { XCTAssertTrue($0 is ForkDroplineNoSpeech) }
        XCTAssertNil(handoff.take(for: url), "the slot is emptied either way")
        XCTAssertNil(ForkDroplineSettings(defaults: defaults).lastFallback)
    }

    func testCancellingTheFinalTextDoesNotUseTheLiveText() async throws {
        let handoff = ForkDroplineLiveHandoff()
        let chunks = toneChunks(seconds: 5, tone: { _ in true })
        let url = try writeRecording(chunks)
        defer { try? FileManager.default.removeItem(at: url) }
        await parkLiveText(chunks, answers: ["qa-draft-2", "qa-draft-4"], handoff: handoff)
        let http = HangingDroplineHTTP()
        let clock = FakeDroplineClock(now: Date(timeIntervalSince1970: 1_800_000_000))
        let tokens = ForkDroplineTokenCache()
        let recognition = makeRecognition(http: http, clock: clock, tokens: tokens, liveHandoff: handoff)
        await tokens.store(
            ForkDroplineAccessToken(value: "qa-access", expiresAt: clock.now().addingTimeInterval(3600)),
            for: ForkDroplineCredential(endpoint: endpoint, bearer: "qa-bearer")
        )

        let task = Task { try await recognition.recognize(url, hints: []) { "qa-local" } }
        await eventually("the final request on the wire") { http.requests == 1 }
        task.cancel()

        do {
            _ = try await task.value
            XCTFail("expected the cancellation to propagate")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertNil(ForkDroplineSettings(defaults: defaults).lastFallback)
    }

    func testNotConfiguredDoesNotUseTheLiveText() async throws {
        let handoff = ForkDroplineLiveHandoff()
        let chunks = toneChunks(seconds: 5, tone: { _ in true })
        let url = try writeRecording(chunks)
        defer { try? FileManager.default.removeItem(at: url) }
        await parkLiveText(chunks, answers: ["qa-draft-2", "qa-draft-4"], handoff: handoff)
        let (recognition, _) = await makeStoredRecognition(http: FakeDroplineHTTP(), handoff: handoff, bearer: nil)
        let local = ForkDroplineCounter()

        let result = try await recognition.recognize(url, hints: []) { local.increment(); return "qa-local" }

        guard case .local(_, let failure) = result else { return XCTFail("expected the local engine") }
        XCTAssertEqual(failure, .notConfigured)
        XCTAssertEqual(local.value, 1)
    }

    func testWhichFailuresLetTheLiveTextStandIn() {
        XCTAssertTrue(ForkDroplineFailure.timeout.liveTextCanStandIn)
        XCTAssertTrue(ForkDroplineFailure.network.liveTextCanStandIn)
        for status in [413, 429, 503] {
            XCTAssertTrue(ForkDroplineFailure.http(status: status).liveTextCanStandIn, "HTTP \(status)")
        }
        XCTAssertTrue(ForkDroplineFailure.unauthorized.liveTextCanStandIn)
        XCTAssertTrue(ForkDroplineFailure.tokenEndpoint("HTTP 500").liveTextCanStandIn)
        XCTAssertTrue(ForkDroplineFailure.invalidResponse.liveTextCanStandIn)
        XCTAssertTrue(ForkDroplineFailure.encoding.liveTextCanStandIn)
        XCTAssertTrue(ForkDroplineFailure.tooLong.liveTextCanStandIn)
        XCTAssertFalse(ForkDroplineFailure.notConfigured.liveTextCanStandIn)
    }

    func testTheCardSaysWhichFallbackWasUsed() {
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(
            ForkDroplineSettingsCard.fallbackLine(.init(reason: "HTTP 503", at: at, usedLiveText: true), relative: "3 分鐘前"),
            "上次改用即時文字：HTTP 503（3 分鐘前）"
        )
        XCTAssertEqual(
            ForkDroplineSettingsCard.fallbackLine(.init(reason: "HTTP 503", at: at), relative: "3 分鐘前"),
            "上次改用本機模型：HTTP 503（3 分鐘前）"
        )

        let settings = ForkDroplineSettings(defaults: defaults)
        settings.recordFallback("HTTP 503", at: at, usedLiveText: true)
        XCTAssertEqual(settings.lastFallback, .init(reason: "HTTP 503", at: at, usedLiveText: true))
        settings.recordFallback("逾時", at: at)
        XCTAssertEqual(settings.lastFallback?.usedLiveText, false, "each record writes the flag")
        settings.recordFallback("HTTP 503", at: at, usedLiveText: true)
        settings.clear()
        XCTAssertNil(settings.lastFallback)
        XCTAssertNil(defaults.object(forKey: "fork.dropline.fallbackUsedLiveText"))
    }

    func testTheFinalTextGoesWhenTheWindowIsFullAndCounts() async throws {
        let http = FakeDroplineHTTP()
        let clock = FakeDroplineClock(now: Date(timeIntervalSince1970: 1_800_000_000))
        let window = ForkDroplineRequestWindow(clock: clock, draftLimit: 2)
        let tokens = ForkDroplineTokenCache()
        let recognition = makeRecognition(http: http, clock: clock, tokens: tokens, window: window)
        await tokens.store(
            ForkDroplineAccessToken(value: "qa-access", expiresAt: clock.now().addingTimeInterval(3600)),
            for: ForkDroplineCredential(endpoint: endpoint, bearer: "qa-bearer")
        )
        XCTAssertTrue(window.takeDraft())
        XCTAssertTrue(window.takeDraft())
        XCTAssertFalse(window.takeDraft(), "no budget left for a draft")
        XCTAssertEqual(window.count, 2)
        http.enqueue(FakeDroplineHTTP.json(200, ["final_text": "qa-final"]))

        let result = try await recognition.recognize(URL(fileURLWithPath: "/tmp/qa.wav"), hints: []) { "qa-local" }

        guard case .dropline(let answer) = result else { return XCTFail("expected Dropline's text") }
        XCTAssertEqual(answer.text, "qa-final")
        XCTAssertEqual(window.count, 3, "the final request counts")
    }

    // MARK: - Draft audio

    func testDraftAudioIsMeasuredAndEncodedAsARecordingFileIs() throws {
        let chunks = toneChunks(seconds: 4, tone: { $0 < 1 || $0 >= 3 })
        let url = try writeRecording(chunks)
        defer { try? FileManager.default.removeItem(at: url) }
        var fromFile: [UInt8] = []
        var fromChunks: [UInt8] = []
        try ForkDroplineAudio.forEachBlock(of: url) { fromFile.append(ForkDroplineAudio.level(of: $0)) }
        try ForkDroplineAudio.forEachBlock(of: chunks) { fromChunks.append(ForkDroplineAudio.level(of: $0)) }
        XCTAssertEqual(fromChunks.count, 200)
        XCTAssertEqual(fromChunks, fromFile)

        do {
            _ = try ForkOpusOggEncoder()
        } catch {
            throw XCTSkip("The Opus encoder is unavailable here: \(error)")
        }
        let encoded = try ForkDroplineAudio.encoded(chunks: chunks)
        XCTAssertEqual(encoded.prefix(4), Data("OggS".utf8))
        XCTAssertNotNil(encoded.range(of: Data("OpusHead".utf8)))
    }

    func testDraftAudioOver178SecondsOfSpeechIsRefused() {
        XCTAssertThrowsError(try ForkDroplineAudio.encoded(chunks: toneChunks(seconds: 179, tone: { _ in true }))) { error in
            XCTAssertEqual(error as? ForkDroplineFailure, .tooLong)
        }
    }

    // MARK: - Helpers

    private func makeLive(
        _ sender: DraftSender,
        sampleRate: Double = 16_000,
        window: ForkDroplineRequestWindow = ForkDroplineRequestWindow(draftLimit: .max),
        handoff: ForkDroplineLiveHandoff = ForkDroplineLiveHandoff()
    ) -> ForkDroplineLiveTranscriber {
        ForkDroplineLiveTranscriber(sampleRate: sampleRate, window: window, handoff: handoff) { try await sender.send($0) }
    }

    private func makeRecognition(
        http: any ForkDroplineHTTP,
        clock: FakeDroplineClock,
        tokens: ForkDroplineTokenCache,
        window: ForkDroplineRequestWindow? = nil,
        liveHandoff: ForkDroplineLiveHandoff = ForkDroplineLiveHandoff(),
        bearer: String? = "qa-bearer"
    ) -> ForkDroplineRecognition {
        let settings = ForkDroplineSettings(defaults: defaults)
        settings.endpoint = endpoint
        settings.isEnabled = true
        let secrets = FakeDroplineSecrets()
        secrets.stored = bearer
        return ForkDroplineRecognition(
            settings: settings,
            secrets: secrets,
            client: ForkDroplineClient(http: http, clock: clock, tokens: tokens),
            sessions: ForkDroplineSessions(),
            window: window ?? ForkDroplineRequestWindow(clock: clock),
            liveHandoff: liveHandoff,
            encode: { _ in Data("qa-ogg".utf8) },
            encodeDraft: { _ in Data("qa-ogg".utf8) }
        )
    }

    /// A recognition whose access token is cached, so only dictate requests reach `http`.
    private func makeStoredRecognition(
        http: FakeDroplineHTTP,
        handoff: ForkDroplineLiveHandoff,
        bearer: String? = "qa-bearer"
    ) async -> (ForkDroplineRecognition, FakeDroplineClock) {
        let clock = FakeDroplineClock(now: Date(timeIntervalSince1970: 1_800_000_000))
        let tokens = ForkDroplineTokenCache()
        await tokens.store(
            ForkDroplineAccessToken(value: "qa-access", expiresAt: clock.now().addingTimeInterval(3600)),
            for: ForkDroplineCredential(endpoint: endpoint, bearer: "qa-bearer")
        )
        return (makeRecognition(http: http, clock: clock, tokens: tokens, liveHandoff: handoff, bearer: bearer), clock)
    }

    /// Feeds `chunks` to live words that answer round `n` with `answers[n - 1]`, waiting for each
    /// text to show, then stops them: what the keyboard's `stop()` parks in `handoff`. Audio after
    /// the last answer may start a request that nothing answers, which the stop cancels.
    private func parkLiveText(_ chunks: [[Int16]], answers: [String], handoff: ForkDroplineLiveHandoff) async {
        let sender = DraftSender()
        let live = makeLive(sender, handoff: handoff)
        var shown: [String] = []
        live.onUpdate = { shown.append($0.text) }
        let data = pcm(chunks)
        var next = 0
        var frames = 0
        for (index, text) in answers.enumerated() {
            sender.enqueue(.success(ForkDroplineAnswer(text: text, language: nil)))
            while frames < (index + 1) * 32_000, next < data.count {
                live.append(data[next])
                frames += chunks[next].count
                next += 1
            }
            await eventually("\(text) shown") { shown.count == index + 1 }
        }
        data[next...].forEach { live.append($0) }
        live.stop()
    }

    /// The same chunks as the 16-bit PCM bytes the capture sends.
    private func pcm(_ chunks: [[Int16]]) -> [Data] {
        chunks.map { chunk in chunk.withUnsafeBufferPointer { Data(buffer: $0) } }
    }

    /// A WAV of silence, as `feed` sends it.
    private func silentRecording(seconds: Int) throws -> URL {
        try writeRecording([[Int16]](repeating: [Int16](repeating: 0, count: 16_000), count: seconds))
    }

    /// Silent 16-bit mono audio at `rate`, `chunk` seconds at a time, as the capture sends it.
    private func feed(_ live: ForkDroplineLiveTranscriber, seconds: Double, rate: Double = 16_000, chunk: Double = 0.1) {
        let frames = Int((rate * chunk).rounded())
        let data = Data(count: frames * 2)
        for _ in 0..<Int((seconds / chunk).rounded()) {
            live.append(data)
        }
    }

    private func toneChunks(seconds: Double, tone: (Double) -> Bool) -> [[Int16]] {
        let rate = 16_000
        return stride(from: 0, to: Int(seconds * Double(rate)), by: 4_096).map { start in
            (start..<min(start + 4_096, Int(seconds * Double(rate)))).map { index in
                let t = Double(index) / Double(rate)
                let amplitude = tone(t) ? 0.3 : 0.0005
                return Int16(sin(t * 2 * .pi * 440) * amplitude * 32_767)
            }
        }
    }

    private func writeRecording(_ chunks: [[Int16]]) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("qa-dropline-live-\(UUID().uuidString).wav")
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true))
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatInt16, interleaved: true)
        for chunk in chunks {
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(chunk.count)))
            buffer.frameLength = AVAudioFrameCount(chunk.count)
            chunk.withUnsafeBufferPointer { source in
                buffer.int16ChannelData?[0].update(from: source.baseAddress!, count: chunk.count)
            }
            try file.write(from: buffer)
        }
        return url
    }

    /// The preview over the full keyboard's background, kept with the test results.
    private func attachRender(of preview: LiveDictationPreviewView, named name: String) {
        preview.layoutIfNeeded()
        let palette = FullKeyboardPalette(isDark: false)
        let image = UIGraphicsImageRenderer(bounds: preview.bounds).image { context in
            palette.backdrop.setFill()
            context.fill(preview.bounds)
            preview.layer.render(in: context.cgContext)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func settle() async {
        for _ in 0..<50 {
            await Task.yield()
        }
        try? await Task.sleep(for: .milliseconds(20))
    }

    private func eventually(_ what: String, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) async {
        for _ in 0..<2_000 {
            if condition() { return }
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(1))
        }
        XCTFail("timed out waiting for \(what)", file: file, line: line)
    }
}

/// Stands in for Dropline: records each request's audio and answers with the next queued result,
/// or holds the request until the test answers it (`request` is the 1-based order the requests
/// were sent in). A held request whose task is cancelled ends with `CancellationError`.
private final class DraftSender: @unchecked Sendable {
    private let lock = NSLock()
    private var lengths: [Int] = []
    private var queued: [Result<ForkDroplineAnswer, Error>] = []
    private var held: [(request: Int, continuation: CheckedContinuation<ForkDroplineAnswer, Error>)] = []
    private var cancelledCount = 0

    var calls: Int { lock.withLock { lengths.count } }
    var waiting: Int { lock.withLock { held.count } }
    var cancelled: Int { lock.withLock { cancelledCount } }
    var audioSeconds: [Double] { lock.withLock { lengths.map { Double($0) / 16_000 } } }

    func enqueue(_ result: Result<ForkDroplineAnswer, Error>) {
        lock.withLock { queued.append(result) }
    }

    func send(_ chunks: [[Int16]]) async throws -> ForkDroplineAnswer {
        let count = chunks.reduce(0) { $0 + $1.count }
        let (request, next) = lock.withLock { () -> (Int, Result<ForkDroplineAnswer, Error>?) in
            lengths.append(count)
            return (lengths.count, queued.isEmpty ? nil : queued.removeFirst())
        }
        if let next { return try next.get() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock { held.append((request, continuation)) }
                if Task.isCancelled { cancel(request) }
            }
        } onCancel: {
            cancel(request)
        }
    }

    func answer(_ text: String, request: Int? = nil) {
        let continuation = lock.withLock { () -> CheckedContinuation<ForkDroplineAnswer, Error>? in
            guard let index = held.firstIndex(where: { request == nil || $0.request == request }) else { return nil }
            return held.remove(at: index).continuation
        }
        continuation?.resume(returning: ForkDroplineAnswer(text: text, language: nil))
    }

    private func cancel(_ request: Int) {
        let continuation = lock.withLock { () -> CheckedContinuation<ForkDroplineAnswer, Error>? in
            guard let index = held.firstIndex(where: { $0.request == request }) else { return nil }
            cancelledCount += 1
            return held.remove(at: index).continuation
        }
        continuation?.resume(throwing: CancellationError())
    }
}

/// Dropline's HTTP layer that never answers: a request waits until its task is cancelled.
private final class HangingDroplineHTTP: ForkDroplineHTTP, @unchecked Sendable {
    private let lock = NSLock()
    private var started = 0
    private var cancelledCount = 0

    var requests: Int { lock.withLock { started } }
    var cancelled: Int { lock.withLock { cancelledCount } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock { started += 1 }
        do {
            try await Task.sleep(for: .seconds(3600))
        } catch {
            lock.withLock { cancelledCount += 1 }
            throw error
        }
        throw URLError(.timedOut)
    }
}
