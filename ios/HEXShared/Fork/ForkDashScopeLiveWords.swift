import Foundation
import os

/// Where the keyboard's live words come from while Qwen is selected (the fork's hook in
/// `KeyboardLiveDictation.resolve`): DashScope's own intermediate results, so neither Apple's
/// speech recognition nor the speech model runs while recording. Nil while Qwen isn't selected,
/// there is no key, or the capture's rate can't become 16 kHz; the keyboard's own live words
/// run as before. While another model than the stream is selected it is a `ForkDashScopeQuietSource`.
@MainActor
enum ForkDashScopeLiveWords {
    static func source(
        sampleRate: Double,
        recognition: ForkDashScopeRecognition = ForkDashScopeRecognition(),
        hints: [String]? = nil
    ) -> (any LiveTranscriptSource)? {
        guard recognition.settings.isSelected, recognition.apiKey != nil else { return nil }
        if recognition.settings.model != .stream { return ForkDashScopeQuietSource() }
        let hints = hints ?? dictationHints()
        let transcriber = ForkDashScopeLiveTranscriber(sampleRate: sampleRate) {
            recognition.makeRun(format: "pcm", hints: hints)
        }
        return transcriber.isUsable ? transcriber : nil
    }

    /// What the keyboard's final transcription is given (`Preferences.recognitionHints`): the
    /// vocabulary and the meant words of the learned fixes, so the live words and a resend
    /// hear the same list.
    static func dictationHints(
        vocabulary: CustomVocabularySettings = CustomVocabularySettings(),
        corrections: () -> [DictationCorrection] = {
            let language = LanguageLearning.dictationCode(LanguageSettings().effectiveDictationLanguage)
            return TypingJournal.sharedIfEnabled()?.dictationCorrections(language: language) ?? []
        }
    ) -> [String] {
        DictationCorrections.recognitionHints(vocabulary: vocabulary.activeTerms, corrections: corrections())
    }
}

/// Live words while a model that takes the whole recording is selected: none. It takes the preview's place so
/// neither Apple's recogniser nor DashScope runs while recording, and the preview says
/// Listening… until the dictation goes in. The audio is dropped; the final text comes from the
/// recording's file.
@MainActor
final class ForkDashScopeQuietSource: LiveTranscriptSource {
    var onUpdate: ((LiveTranscript) -> Void)?
    var onFailure: ((String) -> Void)?

    func append(_ pcm: Data) {}

    func stop() {
        onUpdate = nil
        onFailure = nil
    }
}

/// Live words from DashScope's streaming model: the capture's audio goes out as 16 kHz
/// s16le while it is made, on one WebSocket, which opens with the first audio. Ended
/// sentences are settled words, the sentence still being said is tentative. Nothing shows
/// before the first text, so the preview says Listening… until then. `stop()` ends the audio
/// and parks the task for the final text (`ForkDashScopeHandoff`).
@MainActor
final class ForkDashScopeLiveTranscriber: LiveTranscriptSource {
    typealias MakeRun = @MainActor () -> ForkDashScopeRun?

    var onUpdate: ((LiveTranscript) -> Void)?
    var onFailure: ((String) -> Void)?

    private let makeRun: MakeRun
    private let handoff: ForkDashScopeHandoff
    private let resampler: ForkDroplineResampler?
    private let passesThrough: Bool
    private var run: ForkDashScopeRun?
    private var samples = 0
    private var frames: Int64 = 0
    private var head = Data()
    private var stopped = false
    private var failed = false
    private var watchers: [Task<Void, Never>] = []

    private static let log = Logger(subsystem: "anomaly.hex.mobile", category: "fork-dashscope")

    /// `sampleRate`: the capture's 16-bit mono chunks. The ICU table the Traditional Chinese
    /// conversion needs loads in the background now, not with the first words.
    init(sampleRate: Double, handoff: ForkDashScopeHandoff = .shared, makeRun: @escaping MakeRun) {
        self.makeRun = makeRun
        self.handoff = handoff
        passesThrough = sampleRate == ForkDroplineAudio.sampleRate
        resampler = passesThrough ? nil : ForkDroplineResampler(from: sampleRate)
        Task.detached(priority: .utility) { _ = ForkDroplineClient.traditionalChinese("测试") }
    }

    /// False when the capture's rate can't become 16 kHz.
    var isUsable: Bool { passesThrough || resampler != nil }

    func append(_ pcm: Data) {
        guard !stopped, !failed, isUsable, pcm.count >= 2 else { return }
        let whole = pcm.prefix(pcm.count - pcm.count % 2)
        frames += Int64(whole.count / 2)
        head.append(whole.prefix(max(0, ForkDashScopeRecordingID.headFrames * 2 - head.count)))
        let audio: Data
        if let resampler {
            let converted = resampler.convert(pcm)
            audio = converted.withUnsafeBytes { Data($0) }
        } else {
            audio = pcm
        }
        guard !audio.isEmpty else { return }
        guard let run = run ?? open() else { return }
        samples += audio.count / 2
        run.send(audio)
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        onUpdate = nil
        onFailure = nil
        watchers.forEach { $0.cancel() }
        watchers = []
        guard let run else { return }
        self.run = nil
        run.finish()
        let fed = Double(samples) / ForkDroplineAudio.sampleRate
        Self.log.info("Qwen live: stopped after \(Int(fed)) s of audio")
        let answer = Task<ForkDashScopeAnswer, Error> {
            do {
                return try await forkDashScope(within: .seconds(10), clock: ForkDroplineSystemClock()) { try await run.result() }
            } catch {
                await run.cancel()
                throw error
            }
        }
        handoff.park(.init(answer: answer, fedSeconds: fed, recording: .init(frames: frames, head: head), at: .now))
    }

    private func open() -> ForkDashScopeRun? {
        guard let run = makeRun() else {
            fail(.notConfigured)
            return nil
        }
        self.run = run
        watchers = [
            Task { [weak self] in
                await run.start()
                for await transcript in run.updates {
                    self?.onUpdate?(transcript)
                }
            },
            Task { [weak self] in
                do {
                    _ = try await run.result()
                } catch let failure as ForkDashScopeFailure {
                    self?.fail(failure)
                } catch {}
            },
        ]
        return run
    }

    private func fail(_ failure: ForkDashScopeFailure) {
        guard !stopped, !failed else { return }
        failed = true
        Self.log.error("Qwen live: failed (\(failure.reason, privacy: .public))")
        onFailure?(failure.reason)
    }
}
