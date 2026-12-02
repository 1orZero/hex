import AVFAudio
import Foundation
import os

nonisolated enum ForkDashScopeResult<Local: Sendable>: Sendable {
    case dashScope(ForkDashScopeAnswer)
    /// `fallback` is why Qwen wasn't used; nil when it isn't selected.
    case local(Local, fallback: ForkDashScopeFailure?)
}

/// Qwen heard no speech: the dictation ends quietly with nothing inserted, as when a local
/// engine hears none (`EmptyCapture.endsQuietly`), and the local engine doesn't run.
nonisolated struct ForkDashScopeNoSpeech: NoSpeechError {
    var meansNoSpeech: Bool { true }
}

extension ForkDashScopeAnswer {
    /// `text`, or `ForkDashScopeNoSpeech` when it is empty.
    func spokenText() throws -> String {
        guard !text.isEmpty else { throw ForkDashScopeNoSpeech() }
        return text
    }
}

/// Which recording a stream of audio is: its length in frames and its first second of samples.
/// The live words get the same PCM bytes, in the same order, that the keyboard writes to the
/// recording's WAV file, so the two sides of a recording compute the same value, and no other
/// recording (one cancelled before, one made after) does.
nonisolated struct ForkDashScopeRecordingID: Equatable, Sendable {
    static let headFrames = 16_000

    var frames: Int64
    /// 16-bit samples as written, at most `headFrames` frames.
    var head: Data

    init(frames: Int64, head: Data) {
        self.frames = frames
        self.head = head
    }

    /// Nil when the file can't be read or holds no audio.
    init?(fileAt url: URL) {
        guard let file = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: true),
              file.length > 0 else { return nil }
        let count = AVAudioFrameCount(min(Int64(Self.headFrames), file.length))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: count),
              (try? file.read(into: buffer, frameCount: count)) != nil,
              let samples = buffer.int16ChannelData?[0] else { return nil }
        frames = file.length
        head = Data(bytes: samples, count: Int(buffer.frameLength) * Int(buffer.format.channelCount) * 2)
    }
}

/// The final text of a recording whose audio went to DashScope while it was made: parked when
/// the live words stop, taken by the transcription of the same recording.
nonisolated final class ForkDashScopeHandoff: @unchecked Sendable {
    struct Parked {
        let answer: Task<ForkDashScopeAnswer, Error>
        /// How much audio the task was given.
        let fedSeconds: Double
        /// The audio the task was given, to tell which recording it belongs to.
        let recording: ForkDashScopeRecordingID
        let at: ContinuousClock.Instant
    }

    static let shared = ForkDashScopeHandoff()
    /// A parked answer older than this belongs to another recording.
    static let maxAge: Duration = .seconds(5)
    /// A parked answer nobody takes (the dictation was cancelled) goes after this.
    static let expiry: Duration = .seconds(15)

    private let clock: any ForkDroplineClock
    private let lock = NSLock()
    private var parked: Parked?
    private var expiryTask: Task<Void, Never>?

    init(clock: any ForkDroplineClock = ForkDroplineSystemClock()) {
        self.clock = clock
    }

    func park(_ new: Parked) {
        let expiry = Task { [weak self, clock] in
            try? await clock.sleep(for: Self.expiry)
            guard !Task.isCancelled else { return }
            self?.clear()
        }
        let old = lock.withLock { () -> (Parked?, Task<Void, Never>?) in
            defer { parked = new; expiryTask = expiry }
            return (parked, expiryTask)
        }
        old.0?.answer.cancel()
        old.1?.cancel()
    }

    /// The parked answer when it belongs to `recording` and is fresh; otherwise it is cancelled
    /// and dropped (a recording that was cancelled leaves one nobody wants).
    func take(matching recording: ForkDashScopeRecordingID?, maxAge: Duration = ForkDashScopeHandoff.maxAge, now: ContinuousClock.Instant = .now) -> Parked? {
        let taken = remove()
        guard let taken, taken.recording == recording, taken.at.duration(to: now) <= maxAge else {
            taken?.answer.cancel()
            return nil
        }
        return taken
    }

    func clear() {
        remove()?.answer.cancel()
    }

    private func remove() -> Parked? {
        let (taken, expiry) = lock.withLock { () -> (Parked?, Task<Void, Never>?) in
            defer { parked = nil; expiryTask = nil }
            return (parked, expiryTask)
        }
        expiry?.cancel()
        return taken
    }
}

/// Qwen's streaming, batch or Qwen3-ASR-Flash model as a transcription provider: when it is selected, a finished
/// recording's text comes from the task that heard it (or a new one when none did; the batch
/// models always send the whole recording in one request), and any failure transcribes the same
/// file with the local engine, recording why in the App Group.
nonisolated struct ForkDashScopeRecognition: Sendable {
    /// The most audio a recording-so-far lets the handoff miss and still count as complete.
    static let handoffSlack = 0.5
    static let chunkBytes = 3_200

    var settings = ForkDashScopeSettings()
    var secrets: any ForkDashScopeSecretStore = ForkDashScopeKeychain()
    var http: any ForkDroplineHTTP = ForkDroplineURLSession()
    var connector: any ForkDashScopeConnecting = ForkDashScopeURLSessionConnector()
    var clock: any ForkDroplineClock = ForkDroplineSystemClock()
    var handoff: ForkDashScopeHandoff = .shared
    var encode: @Sendable (URL) throws -> Data = { try ForkDroplineAudio.encodedRecording(at: $0) }
    var encodeBatch: @Sendable (URL) throws -> Data = {
        try ForkDroplineAudio.encodedRecording(at: $0, maxKeptSeconds: ForkDashScopeBatch.maxKeptSeconds)
    }
    var seconds: @Sendable (URL) -> Double? = { url in
        (try? AVAudioFile(forReading: url)).map { Double($0.length) / $0.fileFormat.sampleRate }
    }

    private static let log = Logger(subsystem: "anomaly.hex.mobile", category: "fork-dashscope")

    var apiKey: String? { secrets.apiKey() }

    /// A run for audio of `format`, or nil without a key and host.
    func makeRun(format: String, hints: [String]) -> ForkDashScopeRun? {
        guard let host = settings.host, let key = apiKey, let socket = try? connector.connect(host: host, key: key) else { return nil }
        let words = ForkDashScopeVocabulary.words(hints: hints, settings: settings)
        let settings = settings
        return ForkDashScopeRun(socket: socket, clock: clock) {
            ForkDashScopeRequests.runTask(taskID: $0, format: format, words: words, settings: settings)
        }
    }

    /// Qwen when it is selected, else the local engine alone. Cancellation propagates; every
    /// other Qwen failure falls back to `local` with the same recording.
    @concurrent
    func recognize<Local: Sendable>(
        _ url: URL,
        hints: [String],
        budget: Duration,
        local: @escaping @Sendable () async throws -> Local
    ) async throws -> ForkDashScopeResult<Local> {
        guard settings.isSelected else {
            return .local(try await local(), fallback: nil)
        }
        let started = ContinuousClock.now
        do {
            guard apiKey != nil, settings.host != nil else { throw ForkDashScopeFailure.notConfigured }
            let answer = try await finalText(url, hints: hints, started: started, budget: budget)
            Self.log.info("Qwen answered in \(Self.milliseconds(since: started)) ms, \(answer.text.count) characters")
            return .dashScope(answer)
        } catch {
            if Task.isCancelled { throw CancellationError() }
            let failure = error as? ForkDashScopeFailure ?? .network
            settings.recordFallback(failure.reason, at: clock.now())
            Self.log.error("Qwen failed (\(failure.reason, privacy: .public)); using the local engine")
            return .local(try await local(), fallback: failure)
        }
    }

    /// For a caller whose local engine runs after this returns (the keyboard): Qwen's answer, or
    /// nil when it isn't selected or failed (the failure recorded as `recognize` does).
    func answer(for url: URL, hints: [String], budget: Duration) async throws -> ForkDashScopeAnswer? {
        switch try await recognize(url, hints: hints, budget: budget, local: {}) {
        case .dashScope(let answer): answer
        case .local: nil
        }
    }

    private func finalText(_ url: URL, hints: [String], started: ContinuousClock.Instant, budget: Duration) async throws -> ForkDashScopeAnswer {
        if settings.model != .stream {
            handoff.clear()
            return try await wholeRecording(url, hints: hints, started: started, budget: budget)
        }
        if let parked = handoff.take(matching: ForkDashScopeRecordingID(fileAt: url)) {
            if let length = seconds(url), parked.fedSeconds >= length - Self.handoffSlack {
                Self.log.info("Qwen handoff, fed \(Int(parked.fedSeconds)) s of \(Int(length)) s")
                do {
                    return try await forkDashScope(within: budget - started.duration(to: .now), clock: clock) {
                        try await withTaskCancellationHandler { try await parked.answer.value } onCancel: { parked.answer.cancel() }
                    }
                } catch let failure as ForkDashScopeFailure where !failure.resendCannotHelp {
                    Self.log.info("Qwen handoff failed (\(failure.reason, privacy: .public)); resending the recording")
                }
            }
            parked.answer.cancel()
        }
        return try await resend(url, hints: hints, within: budget - started.duration(to: .now))
    }

    /// The whole recording in one request, as Ogg Opus, to the batch model or Qwen3-ASR-Flash.
    private func wholeRecording(_ url: URL, hints: [String], started: ContinuousClock.Instant, budget: Duration) async throws -> ForkDashScopeAnswer {
        let audio: Data
        do {
            audio = try encodeBatch(url)
        } catch ForkDroplineFailure.tooLong {
            throw ForkDashScopeFailure.tooLong
        } catch {
            throw ForkDashScopeFailure.encoding
        }
        try Task.checkCancellation()
        guard let host = settings.host, let key = apiKey else { throw ForkDashScopeFailure.notConfigured }
        let words = ForkDashScopeVocabulary.words(hints: hints, settings: settings)
        Self.log.info("Qwen \(settings.model.rawValue, privacy: .public), \(audio.count) bytes")
        if settings.model == .qwen3 {
            return try await ForkDashScopeQwen3.recognize(
                audio: audio, words: words, settings: settings, host: host, key: key, http: http, clock: clock,
                within: budget - started.duration(to: .now)
            )
        }
        return try await ForkDashScopeBatch.recognize(
            audio: audio, words: words, settings: settings, host: host, key: key, http: http, clock: clock,
            within: budget - started.duration(to: .now)
        )
    }

    /// The whole recording on a new task, as Ogg Opus.
    private func resend(_ url: URL, hints: [String], within limit: Duration) async throws -> ForkDashScopeAnswer {
        let audio: Data
        do {
            audio = try encode(url)
        } catch ForkDroplineFailure.tooLong {
            throw ForkDashScopeFailure.tooLong
        } catch {
            throw ForkDashScopeFailure.encoding
        }
        try Task.checkCancellation()
        guard let run = makeRun(format: "opus", hints: hints) else { throw ForkDashScopeFailure.notConfigured }
        Self.log.info("Qwen resend, \(audio.count) bytes")
        await run.start()
        var offset = 0
        while offset < audio.count {
            run.send(audio.subdata(in: offset..<min(offset + Self.chunkBytes, audio.count)))
            offset += Self.chunkBytes
        }
        run.finish()
        do {
            return try await withTaskCancellationHandler {
                try await forkDashScope(within: limit, clock: clock) { try await run.result() }
            } onCancel: {
                Task { await run.cancel() }
            }
        } catch {
            await run.cancel()
            throw error
        }
    }

    /// Saves the provider only after DashScope accepts the key on `host`.
    func save(key: String, host: String) async throws {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let host = ForkDashScopeHost.normalized(host)
        guard ForkDashScopeHost.isBeijing(host) else { throw ForkDashScopeSetupError.invalidHost }
        guard !key.isEmpty else { throw ForkDashScopeSetupError.invalidKey }
        try await ForkDashScopeKeyCheck.check(host: host, key: key, http: http, clock: clock)
        try secrets.saveAPIKey(key)
        settings.host = host
        settings.isEnabled = true
    }

    /// Moves to another host with the saved key, only after DashScope accepts the key there.
    func updateHost(_ text: String) async throws {
        let host = ForkDashScopeHost.normalized(text)
        guard host != settings.host else { return }
        guard ForkDashScopeHost.isBeijing(host) else { throw ForkDashScopeSetupError.invalidHost }
        guard let key = apiKey else { throw ForkDashScopeSetupError.invalidKey }
        try await ForkDashScopeKeyCheck.check(host: host, key: key, http: http, clock: clock)
        settings.host = host
    }

    func remove() async {
        secrets.deleteAPIKey()
        settings.clear()
        handoff.clear()
    }

    private static func milliseconds(since start: ContinuousClock.Instant) -> Int {
        let (seconds, attoseconds) = start.duration(to: .now).components
        return Int(seconds * 1000 + attoseconds / 1_000_000_000_000_000)
    }
}
