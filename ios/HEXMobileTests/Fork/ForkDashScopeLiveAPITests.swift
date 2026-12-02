import Darwin
import XCTest
@testable import HEX

/// Runs only with a real key: `TEST_RUNNER_DASHSCOPE_API_KEY` (and `TEST_RUNNER_DASHSCOPE_HOST`,
/// `TEST_RUNNER_DASHSCOPE_LIVE_WAV`, a 16 kHz mono 16-bit WAV) reach the test without the prefix.
/// It prints timings, character counts, usage and memory, never the key or the words.
@MainActor
final class ForkDashScopeLiveAPITests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!
    private var key = ""
    private var host = ""
    private var wav = URL(fileURLWithPath: "/")

    override func setUpWithError() throws {
        try super.setUpWithError()
        let environment = ProcessInfo.processInfo.environment
        guard let apiKey = environment["DASHSCOPE_API_KEY"], !apiKey.isEmpty,
              let path = environment["DASHSCOPE_LIVE_WAV"], !path.isEmpty else {
            throw XCTSkip("no DASHSCOPE_API_KEY or DASHSCOPE_LIVE_WAV")
        }
        key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        host = ForkDashScopeHost.normalized(environment["DASHSCOPE_HOST"].flatMap { $0.isEmpty ? nil : $0 } ?? ForkDashScopeSettings.defaultHost)
        wav = URL(fileURLWithPath: path)
        suiteName = "qa-fork-dashscope-api-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        let settings = ForkDashScopeSettings(defaults: defaults)
        settings.host = host
        settings.isEnabled = true
    }

    override func tearDown() {
        defaults?.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func recognition(key: String? = nil, connector: any ForkDashScopeConnecting = ForkDashScopeURLSessionConnector(), handoff: ForkDashScopeHandoff = ForkDashScopeHandoff()) -> ForkDashScopeRecognition {
        let secrets = FakeDashScopeSecrets()
        secrets.stored = key ?? self.key
        return ForkDashScopeRecognition(
            settings: ForkDashScopeSettings(defaults: defaults),
            secrets: secrets,
            connector: connector,
            handoff: handoff
        )
    }

    private func samples() throws -> Data {
        let data = try Data(contentsOf: wav)
        let marker = try XCTUnwrap(data.range(of: Data("data".utf8)), "no data chunk")
        return Data(data.suffix(from: marker.upperBound + 4))
    }

    private func footprint() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        _ = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return Int(info.phys_footprint)
    }

    func testStreamingWhileRecordingThenTheHandoffGivesTheFinalText() async throws {
        let handoff = ForkDashScopeHandoff()
        let counting = CountingConnector()
        let recognition = recognition(connector: counting, handoff: handoff)
        let live = ForkDashScopeLiveTranscriber(sampleRate: 16_000, handoff: handoff) { recognition.makeRun(format: "pcm", hints: ["qa-Vercel", "Cloudflare"]) }
        var updates = 0
        var firstWords: Date?
        live.onUpdate = { transcript in
            updates += 1
            if firstWords == nil, !transcript.isEmpty { firstWords = Date() }
        }

        let audio = try samples()
        let before = footprint()
        var peak = before
        let started = Date()
        var offset = 0
        while offset < audio.count {
            live.append(audio.subdata(in: offset..<min(offset + 3_200, audio.count)))
            offset += 3_200
            peak = max(peak, footprint())
            try await Task.sleep(for: .milliseconds(100))
        }
        let stopped = Date()
        live.stop()

        let result = try await recognition.recognize(wav, hints: [], budget: .seconds(20)) { "qa-local" }
        guard case .dashScope(let answer) = result else { return XCTFail("fell back to the local engine") }
        let finalWait = Date().timeIntervalSince(stopped)
        print("[qa-live] streamed \(Int(stopped.timeIntervalSince(started))) s, updates \(updates), first words after \(firstWords.map { String(format: "%.2f", $0.timeIntervalSince(started)) } ?? "none") s, final text \(answer.text.count) characters, \(String(format: "%.2f", finalWait)) s after stop, connections \(counting.count), footprint +\(String(format: "%.1f", Double(peak - before) / 1_048_576)) MB")
        XCTAssertGreaterThanOrEqual(updates, 1)
        XCTAssertFalse(answer.text.isEmpty)
        XCTAssertEqual(counting.count, 1, "the final text came from the same WebSocket: nothing was sent again")
        XCTAssertLessThan(peak - before, 8 * 1_048_576)
    }

    func testAWholeRecordingSentAsOpusOnANewConnection() async throws {
        let counting = CountingConnector()
        let started = Date()
        let result = try await recognition(connector: counting).recognize(wav, hints: ["qa-Vercel"], budget: .seconds(20)) { "qa-local" }
        guard case .dashScope(let answer) = result else { return XCTFail("fell back to the local engine") }
        print("[qa-live] whole recording \(String(format: "%.2f", Date().timeIntervalSince(started))) s, \(answer.text.count) characters, connections \(counting.count)")
        XCTAssertFalse(answer.text.isEmpty)
        XCTAssertEqual(counting.count, 1)
    }

    private func batchRequest(_ audio: Data) async throws -> (status: Int, body: [String: Any], seconds: Double) {
        let request = try ForkDashScopeBatch.request(
            host: host, key: key, audio: audio, words: ForkDashScopeWords(all: ["qa-Vercel"], superWords: []),
            settings: ForkDashScopeSettings(defaults: defaults), timeout: .seconds(120)
        )
        let started = Date()
        let (data, response) = try await ForkDroplineURLSession().send(request)
        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        return (response.statusCode, body, Date().timeIntervalSince(started))
    }

    func testTheBatchModelTranscribesTheWholeRecording() async throws {
        let settings = ForkDashScopeSettings(defaults: defaults)
        let audio = try ForkDroplineAudio.encodedRecording(at: wav, maxKeptSeconds: ForkDashScopeBatch.maxKeptSeconds)
        let before = footprint()
        let started = Date()
        let answer = try await ForkDashScopeBatch.recognize(
            audio: audio, words: ForkDashScopeWords(all: ["qa-Vercel"], superWords: []), settings: settings,
            host: host, key: key, http: ForkDroplineURLSession(), clock: ForkDroplineSystemClock(), within: .seconds(60)
        )
        let elapsed = Date().timeIntervalSince(started)
        let grown = footprint() - before
        print("[qa-live] batch \(String(format: "%.2f", elapsed)) s, \(audio.count) bytes of Ogg, \(answer.text.count) characters, footprint +\(String(format: "%.1f", Double(grown) / 1_048_576)) MB")
        XCTAssertFalse(answer.text.isEmpty)
        XCTAssertLessThan(grown, 8 * 1_048_576)
    }

    func testTheBatchResponseReportsItsUsage() async throws {
        let audio = try ForkDroplineAudio.encodedRecording(at: wav, maxKeptSeconds: ForkDashScopeBatch.maxKeptSeconds)
        let result = try await batchRequest(audio)
        let usage = (try? JSONSerialization.data(withJSONObject: result.body["usage"] ?? [:], options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? "none"
        print("[qa-live] batch status \(result.status), \(String(format: "%.2f", result.seconds)) s, \(audio.count) bytes, top-level keys \(result.body.keys.sorted()), usage \(usage), code \(result.body["code"] as? String ?? "none")")
        XCTAssertEqual(result.status, 200)
    }

    func testASixMinuteRecordingShowsTheTooLongError() async throws {
        guard let path = ProcessInfo.processInfo.environment["DASHSCOPE_LIVE_LONG_WAV"], !path.isEmpty else {
            throw XCTSkip("no DASHSCOPE_LIVE_LONG_WAV")
        }
        let audio = try ForkDroplineAudio.encodedRecording(at: URL(fileURLWithPath: path), maxKeptSeconds: 10_000)
        let result = try await batchRequest(audio)
        print("[qa-live] long recording status \(result.status), \(audio.count) bytes, code \(result.body["code"] as? String ?? "none")")
        XCTAssertEqual(result.status, 400)
        XCTAssertEqual(result.body["code"] as? String, "AUDIO_DURATION_TOO_LONG")
    }

    private func qwen3Request(_ audio: Data) async throws -> (status: Int, body: [String: Any], seconds: Double) {
        let request = try ForkDashScopeQwen3.request(
            host: host, key: key, audio: audio, words: ForkDashScopeWords(all: ["qa-Vercel"], superWords: []),
            settings: ForkDashScopeSettings(defaults: defaults), timeout: .seconds(120)
        )
        let started = Date()
        let (data, response) = try await ForkDroplineURLSession().send(request)
        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        return (response.statusCode, body, Date().timeIntervalSince(started))
    }

    func testQwen3TranscribesTheWholeRecording() async throws {
        let settings = ForkDashScopeSettings(defaults: defaults)
        let audio = try ForkDroplineAudio.encodedRecording(at: wav, maxKeptSeconds: ForkDashScopeBatch.maxKeptSeconds)
        let before = footprint()
        let started = Date()
        let answer = try await ForkDashScopeQwen3.recognize(
            audio: audio, words: ForkDashScopeWords(all: ["qa-Vercel"], superWords: []), settings: settings,
            host: host, key: key, http: ForkDroplineURLSession(), clock: ForkDroplineSystemClock(), within: .seconds(60)
        )
        let elapsed = Date().timeIntervalSince(started)
        let grown = footprint() - before
        print("[qa-live] qwen3 host \(host) \(String(format: "%.2f", elapsed)) s, \(audio.count) bytes of Ogg, \(answer.text.count) characters, footprint +\(String(format: "%.1f", Double(grown) / 1_048_576)) MB")
        XCTAssertFalse(answer.text.isEmpty)
        XCTAssertLessThan(grown, 8 * 1_048_576)
    }

    func testQwen3ResponseReportsItsUsage() async throws {
        let audio = try ForkDroplineAudio.encodedRecording(at: wav, maxKeptSeconds: ForkDashScopeBatch.maxKeptSeconds)
        let result = try await qwen3Request(audio)
        let usage = (try? JSONSerialization.data(withJSONObject: result.body["usage"] ?? [:], options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? "none"
        let choice = (result.body["choices"] as? [[String: Any]])?.first
        print("[qa-live] qwen3 host \(host) status \(result.status), \(String(format: "%.2f", result.seconds)) s, \(audio.count) bytes, top-level keys \(result.body.keys.sorted()), finish_reason \(choice?["finish_reason"] as? String ?? "none"), usage \(usage), code \(result.body["code"] as? String ?? (result.body["error"] as? [String: Any])?["code"] as? String ?? "none")")
        XCTAssertEqual(result.status, 200)
    }

    func testQwen3IsTheSelectedModelOfAFullDictation() async throws {
        ForkDashScopeSettings(defaults: defaults).model = .qwen3
        let started = Date()
        let result = try await recognition().recognize(wav, hints: ["qa-Vercel"], budget: .seconds(20)) { "qa-local" }
        guard case .dashScope(let answer) = result else { return XCTFail("fell back to the local engine") }
        print("[qa-live] qwen3 dictation host \(host) \(String(format: "%.2f", Date().timeIntervalSince(started))) s, \(answer.text.count) characters")
        XCTAssertFalse(answer.text.isEmpty)
    }

    func testQwen3ASixMinuteRecordingMapsToTheTooLongFailure() async throws {
        guard let path = ProcessInfo.processInfo.environment["DASHSCOPE_LIVE_LONG_WAV"], !path.isEmpty else {
            throw XCTSkip("no DASHSCOPE_LIVE_LONG_WAV")
        }
        let audio = try ForkDroplineAudio.encodedRecording(at: URL(fileURLWithPath: path), maxKeptSeconds: 10_000)
        let request = try ForkDashScopeQwen3.request(
            host: host, key: key, audio: audio, words: ForkDashScopeWords(all: [], superWords: []),
            settings: ForkDashScopeSettings(defaults: defaults), timeout: .seconds(120)
        )
        let (data, response) = try await ForkDroplineURLSession().send(request)
        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let code = body["code"] as? String ?? (body["error"] as? [String: Any])?["code"] as? String ?? "none"
        print("[qa-live] qwen3 long recording host \(host) status \(response.statusCode), \(audio.count) bytes, code \(code)")
        XCTAssertThrowsError(try ForkDashScopeQwen3.answer(data: data, status: response.statusCode)) {
            XCTAssertEqual($0 as? ForkDashScopeFailure, .tooLong)
        }
    }

    func testAnInvalidKeyIsRefused() async throws {
        let recognition = recognition(key: "sk-qa-invalid")
        do {
            try await recognition.save(key: "sk-qa-invalid", host: host)
            XCTFail("the key check accepted an invalid key")
        } catch {
            XCTAssertEqual(error as? ForkDashScopeSetupError, .invalidKey)
        }

        let run = try XCTUnwrap(recognition.makeRun(format: "pcm", hints: []))
        await run.start()
        run.send(Data(count: 3_200))
        run.finish()
        do {
            _ = try await forkDashScope(within: .seconds(15), clock: ForkDroplineSystemClock()) { try await run.result() }
            XCTFail("the stream accepted an invalid key")
        } catch let failure as ForkDashScopeFailure {
            print("[qa-live] invalid key on the stream: \(failure.reason)")
            switch failure {
            case .keyRefused, .taskFailed: break
            default: XCTFail("unexpected failure \(failure)")
            }
        }
    }

    func testTheKeyCheckAcceptsTheRealKey() async throws {
        let recognition = recognition()
        try await recognition.save(key: key, host: host)
        XCTAssertTrue(ForkDashScopeSettings(defaults: defaults).isEnabled)
    }
}

private final class CountingConnector: ForkDashScopeConnecting, @unchecked Sendable {
    private let lock = NSLock()
    private var opened = 0

    var count: Int { lock.withLock { opened } }

    func connect(host: String, key: String) throws -> any ForkDashScopeSocket {
        lock.withLock { opened += 1 }
        return try ForkDashScopeURLSessionConnector().connect(host: host, key: key)
    }
}
