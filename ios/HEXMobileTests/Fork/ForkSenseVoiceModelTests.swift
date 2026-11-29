import CoreML
import FluidAudio
import XCTest
@testable import HEX

/// SenseVoice with its real model, opt-in: `TEST_RUNNER_HEX_SENSEVOICE_MODEL` names a folder with
/// FluidAudio's int8 files and `TEST_RUNNER_HEX_SENSEVOICE_AUDIO` a recording. Replays the recording
/// through the keyboard's live rounds every 2 s, then the final read, and reports each round's time
/// and the process's peak footprint between `SENSEVOICE-MODEL` and `SENSEVOICE-MODEL-END`.
final class ForkSenseVoiceModelTests: XCTestCase {
    func testARecordingReadsLiveAndWhole() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let model = environment["HEX_SENSEVOICE_MODEL"], let audio = environment["HEX_SENSEVOICE_AUDIO"] else {
            throw XCTSkip("Set TEST_RUNNER_HEX_SENSEVOICE_MODEL and TEST_RUNNER_HEX_SENSEVOICE_AUDIO")
        }
        let directory = URL(fileURLWithPath: model, isDirectory: true)
        let samples = try AudioConverter(sampleRate: 16_000).resampleAudioFile(URL(fileURLWithPath: audio))
        let peak = ForkSenseVoice.PeakFootprint()
        defer { peak.stop() }
        var lines = [
            "audio \(String(format: "%.1f", Double(samples.count) / 16_000)) s",
            "compute devices \(MLModel.availableComputeDevices.map { String(describing: $0) })",
        ]

        let loadStarted = ContinuousClock.now
        let engine = try ForkSenseVoiceEngine(directory: directory)
        _ = try await engine.read([Float](repeating: 0, count: 16_000))
        lines.append("load \(String(format: "%.2f", (ContinuousClock.now - loadStarted) / .seconds(1))) s, footprint \(Int(peak.megabytes)) MB")

        var live = ForkSenseVoiceLive(dictationLanguage: "zh-TW")
        var rounds: [TimeInterval] = []
        var end = 32_000
        while end <= samples.count {
            let round = live.round(samples[...], end: end)
            let started = ContinuousClock.now
            let result = try await ForkSenseVoiceLive.read(round, tail: Array(samples[round.start..<round.end]), engine: engine)
            rounds.append((ContinuousClock.now - started) / .seconds(1))
            _ = live.apply(result, of: round)
            end += 32_000
        }
        let wholeStarted = ContinuousClock.now
        let whole = try await engine.readWhole(samples, dictationLanguage: "zh-TW")
        lines.append(String(
            format: "%d rounds, longest %.3f s, mean %.3f s; whole %.3f s, language %@; peak footprint %.0f MB",
            rounds.count, rounds.max() ?? 0, rounds.reduce(0, +) / Double(max(rounds.count, 1)),
            (ContinuousClock.now - wholeStarted) / .seconds(1), whole.language, peak.megabytes
        ))

        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuOnly
        let preprocessor = try MLModel(contentsOf: directory.appendingPathComponent(ModelNames.SenseVoice.preprocessorFile), configuration: configuration)
        let piece = Array(samples.prefix(100_000))
        let first = try features(preprocessor, piece)
        let again = try features(preprocessor, piece)
        let ours = ForkSenseVoiceFeatures.rows(piece).values
        lines.append(String(
            format: "6.25 s: the preprocessor model differs from itself by %.3f and from ForkSenseVoiceFeatures by %.3f",
            zip(first, again).map { abs($0 - $1) }.max() ?? 0, zip(first, ours).map { abs($0 - $1) }.max() ?? 0
        ))

        print((["SENSEVOICE-MODEL"] + lines + ["SENSEVOICE-MODEL-END"]).joined(separator: "\n"))
        XCTAssertFalse(whole.text.isEmpty)
    }

    func testEnglishRecordingUsesSenseVoice() async throws {
        let environment = ProcessInfo.processInfo.environment
        let model = environment["HEX_SENSEVOICE_MODEL"]
        let audio = environment["HEX_SENSEVOICE_ENGLISH_AUDIO"]
        let files = FileManager.default
        if let model {
            var isDirectory: ObjCBool = false
            guard files.fileExists(atPath: model, isDirectory: &isDirectory), isDirectory.boolValue else {
                XCTFail("HEX_SENSEVOICE_MODEL must point to a model directory")
                return
            }
        }
        if let audio {
            var isDirectory: ObjCBool = false
            guard files.fileExists(atPath: audio, isDirectory: &isDirectory), !isDirectory.boolValue,
                  files.isReadableFile(atPath: audio) else {
                XCTFail("HEX_SENSEVOICE_ENGLISH_AUDIO must point to a readable recording")
                return
            }
        }
        guard let model, let audio else {
            throw XCTSkip("Set TEST_RUNNER_HEX_SENSEVOICE_MODEL and TEST_RUNNER_HEX_SENSEVOICE_ENGLISH_AUDIO")
        }

        let directory = ForkSenseVoice.directory
        guard !files.fileExists(atPath: directory.path) else {
            XCTFail("SenseVoice must not already be installed in the test simulator")
            return
        }
        SpeechModelStore.prepareRoot()
        let staging = SpeechModelStore.root.appendingPathComponent("qa-sensevoice-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: staging) }
        let stagedModel = staging.appendingPathComponent(directory.lastPathComponent, isDirectory: true)
        try files.copyItem(at: URL(fileURLWithPath: model, isDirectory: true), to: stagedModel)
        try files.moveItem(at: stagedModel, to: directory)
        let wasEnabled = ForkSenseVoice.isEnabled
        addTeardownBlock {
            ForkSenseVoice.isEnabled = wasEnabled
            _ = await ForkSenseVoiceLoader.shared.release()
            try FileManager.default.removeItem(at: directory)
        }
        SpeechModelStore.markComplete(directory)
        ForkSenseVoice.isEnabled = true

        let engine = try await ForkSenseVoiceLoader.shared.engine()
        let url = URL(fileURLWithPath: audio)
        let language = "zh-TW"
        let samples = try AudioConverter(sampleRate: Double(ForkSenseVoiceEngine.sampleRate)).resampleAudioFile(url)
        let reading = try await engine.readWhole(samples, dictationLanguage: language)
        XCTAssertEqual(reading.language, "en")
        XCTAssertFalse(reading.text.isEmpty)
        let text = await ForkSenseVoice.transcribe(url, dictationLanguage: language)
        XCTAssertNotNil(text as Any?, "SenseVoice must accept the English model reading")
        XCTAssertTrue(text == reading.text, "The final text must match the model reading")
    }

    private func features(_ model: MLModel, _ samples: [Float]) throws -> [Float] {
        let waveform = try MLMultiArray(shape: [1, samples.count as NSNumber], dataType: .float32)
        let pointer = waveform.dataPointer.assumingMemoryBound(to: Float32.self)
        for index in samples.indices { pointer[index] = samples[index] * SenseVoiceConfig.waveformScale }
        let output = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["waveform": MLFeatureValue(multiArray: waveform)]))
        let features = try XCTUnwrap(output.featureValue(for: "features")?.multiArrayValue)
        return Array(UnsafeBufferPointer(start: features.dataPointer.assumingMemoryBound(to: Float32.self), count: features.count))
    }
}
