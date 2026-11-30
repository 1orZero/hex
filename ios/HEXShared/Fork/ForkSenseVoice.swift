import AVFAudio
import CoreML
import Darwin
import FluidAudio
import Foundation
import os
import OSLog
import UIKit

/// Labs › SenseVoice（中文） (fork): while it is on, its model is downloaded, and the dictation
/// language is English, Mandarin, or Cantonese, SenseVoice-Small (`ForkSenseVoiceEngine`) writes
/// the final text of dictations Apple's speech recognition would transcribe, in the app
/// (`AppleSpeechTranscriber`) and in the keyboard (`KeyboardSpeech`). It tells Mandarin,
/// Cantonese, and English apart itself. If it returns a letter or number, Apple's readings don't
/// run. When it can't read the recording (too long, short of memory, the model not loaded yet,
/// a load or read error, or no text), Apple's own path transcribes it. The app loads the model as a
/// dictation starts (`prewarm`) and where it would have loaded Apple's (`prepareToAnalyze`); the
/// keyboard loads it as it opens, as it loads Parakeet (`ForkKeyboardSenseVoice`). The keyboard's
/// live words come from SenseVoice too (`ForkSenseVoiceLiveWords`).
nonisolated enum ForkSenseVoice {
    static let enabledKey = "fork.senseVoice.enabled"
    static let engineName = "SenseVoice-Small"
    /// Longer recordings go to the caller's engine: SenseVoice reads them in 15 s pieces
    /// (`ForkSenseVoiceSegments.pieces`) and holds every sample at once.
    static let longestAudio: TimeInterval = 120

    static var isEnabled: Bool {
        get { UserDefaults(suiteName: KeyboardBridge.appGroup)?.bool(forKey: enabledKey) ?? false }
        set { UserDefaults(suiteName: KeyboardBridge.appGroup)?.set(newValue, forKey: enabledKey) }
    }

    /// FluidAudio's folder name under Hex's `SpeechModelStore.root`, in the App Group.
    static var directory: URL {
        SpeechModelStore.root.appendingPathComponent(Repo.senseVoiceSmall.folderName, isDirectory: true)
    }

    static var isInstalled: Bool {
        SpeechModelStore.isComplete(directory) && SenseVoiceModels.modelsExist(at: directory, precision: .int8)
    }

    /// English, Mandarin, or Cantonese in any region.
    static func covers(_ language: String?) -> Bool {
        guard let language, let code = Locale(identifier: language).language.languageCode?.identifier else { return false }
        return ["en", "zh", "yue"].contains(code)
    }

    /// Why SenseVoice doesn't read a dictation, or nil when it does.
    static func skipReason(enabled: Bool, installed: Bool, language: String?) -> String? {
        guard enabled else { return "lab-off" }
        guard installed else { return "not-installed" }
        guard covers(language) else { return "language=\(language ?? "none")" }
        return nil
    }

    /// The keyboard's process, which loads the model only as it opens (`ForkKeyboardSenseVoice`).
    static var isKeyboard: Bool { Bundle.main.bundleURL.pathExtension == "appex" }

    static var hasNeuralEngine: Bool {
        MLModel.availableComputeDevices.contains { device in
            if case .neuralEngine = device { return true }
            return false
        }
    }

    /// Why a dictation SenseVoice would read goes to the caller's engine, or nil when SenseVoice
    /// reads it: too long, a model that failed to load in this process, no room
    /// (`ForkSenseVoiceBudget.allowsRead`), or a model that hasn't loaded yet: a dictation never
    /// waits for it. `loadsHere`: the process starts loading it then (`loading`, the app, where
    /// `ForkSenseVoiceBudget.allowsLoad`); the keyboard loads only as it opens (`not-loaded`).
    static func fallbackReason(audio: TimeInterval, footprint: Int, available: Int, model: ForkSenseVoiceLoader.State, loadsHere: Bool) -> String? {
        guard audio <= longestAudio else { return "too-long" }
        switch model {
        case .failed:
            return "load-failed"
        case .loaded:
            return ForkSenseVoiceBudget.allowsRead(footprint: footprint, available: available, audioSeconds: audio) ? nil : "memory"
        case .notLoaded:
            guard loadsHere else { return "not-loaded" }
            return ForkSenseVoiceBudget.allowsLoad(footprint: footprint, available: available) ? "loading" : "memory"
        }
    }

    /// A result without any letters or numbers counts as empty.
    static func textReason(_ text: String) -> String? {
        text.contains { $0.isLetter || $0.isNumber } ? nil : "empty"
    }

    static var dictationLanguage: String? {
        LanguageSettings().effectiveDictationLanguage ?? Locale.preferredLanguages.first
    }

    /// The dictation's text from SenseVoice, or nil for the caller's own engine: SenseVoice
    /// doesn't apply, isn't loaded yet, failed, or returned no text. The reason is logged.
    static func transcribe(_ url: URL, dictationLanguage: String?) async -> String? {
        let enabled = isEnabled
        if let reason = skipReason(enabled: enabled, installed: isInstalled, language: dictationLanguage) {
            if enabled { note(Record(event: "skipped", detail: reason)) }
            return nil
        }
        let started = ContinuousClock.now
        let state = Task { await applicationState() }
        let peak = PeakFootprint()
        defer { peak.stop() }
        func finish(_ record: Record) {
            note(record, state: state)
        }
        var audio: TimeInterval?
        do {
            let file = try AVAudioFile(forReading: url)
            let length = Double(file.length) / file.fileFormat.sampleRate
            audio = length
            let reason = fallbackReason(
                audio: length,
                footprint: ForkSenseVoiceBudget.footprint(),
                available: Int(os_proc_available_memory()),
                model: ForkSenseVoiceLoader.state,
                loadsHere: !isKeyboard
            )
            if let reason {
                if reason == "loading" { ForkSenseVoiceLoader.shared.load() }
                finish(Record(event: "fallback", detail: reason, audio: length, memory: peak.megabytes))
                return nil
            }
            // A memory warning may have let the keyboard's model go since; it isn't loaded again here.
            guard let engine = await ForkSenseVoiceLoader.shared.current() else {
                finish(Record(event: "fallback", detail: "not-loaded", audio: length, memory: peak.megabytes))
                return nil
            }
            let samples = try AudioConverter(sampleRate: Double(ForkSenseVoiceEngine.sampleRate)).resampleAudioFile(url)
            let reading = try await engine.readWhole(samples, dictationLanguage: dictationLanguage)
            let seconds = (ContinuousClock.now - started) / .seconds(1)
            if let reason = textReason(reading.text) {
                finish(Record(event: "fallback", detail: reason, language: reading.language, audio: length, seconds: seconds, memory: peak.megabytes))
                return nil
            }
            finish(Record(event: "transcribed", detail: engineName, language: reading.language, audio: length, seconds: seconds, memory: peak.megabytes))
            return reading.text
        } catch {
            finish(failure(error, audio: audio, seconds: (ContinuousClock.now - started) / .seconds(1), memory: peak.megabytes))
            return nil
        }
    }

    /// The error a read threw, without the piece `ForkSenseVoiceEngine.ReadFailure` adds.
    static func rootError(_ error: any Error) -> NSError {
        ((error as? ForkSenseVoiceEngine.ReadFailure)?.underlying ?? error) as NSError
    }

    /// The record of a read that threw, `fallback` for a dictation (Error in Recent dictations) or
    /// `live` for live words: `error <domain> <code>` of the outermost error, the whole chain, where
    /// Core ML ran it, and for a read, its piece, frames, bucket, and the language it was read in.
    static func failure(_ error: any Error, event: String = "fallback", audio: Double?, seconds: Double, memory: Double) -> Record {
        let read = error as? ForkSenseVoiceEngine.ReadFailure
        let root = rootError(error)
        var record = Record(event: event, detail: "error \(root.domain) \(root.code)", language: read?.language, audio: audio, seconds: seconds, memory: memory)
        record.error = ErrorLink.chain(root)
        if let read {
            record.piece = "\(read.piece)/\(read.pieces)"
            record.frames = read.frames
            record.bucket = read.bucket
        }
        record.addCompute()
        return record
    }

    /// The app's state (`active`, `inactive`, `background`), or nil in the keyboard, which runs
    /// while it is on screen. From iOS 27 an app in the background reaches the Neural Engine only
    /// with the Background Inference entitlement. `sharedApplication` is looked up by name, since
    /// this file is built into the keyboard too, where `UIApplication.shared` isn't available.
    static func applicationState() async -> String? {
        guard !isKeyboard else { return nil }
        return await MainActor.run {
            let shared = NSSelectorFromString("sharedApplication")
            guard UIApplication.responds(to: shared),
                  let app = UIApplication.perform(shared)?.takeUnretainedValue() as? UIApplication else { return nil }
            return switch app.applicationState {
            case .active: "active"
            case .inactive: "inactive"
            case .background: "background"
            @unknown default: "unknown"
            }
        }
    }

    /// Starts loading the model in the app as a dictation starts or the download finishes, when
    /// SenseVoice would read the dictation and the app has room (`ForkSenseVoiceBudget.allowsLoad`).
    /// Not while Dropline is selected: it writes the dictation first (as in `KeyboardParakeet.warmUp`),
    /// and a local fallback starts the load itself (`transcribe`).
    static func prewarm(
        loader: ForkSenseVoiceLoader = .shared,
        language: @autoclosure () -> String? = dictationLanguage,
        available: @autoclosure () -> Int = Int(os_proc_available_memory())
    ) {
        guard isEnabled, !ForkDroplineSettings().isSelected,
              skipReason(enabled: true, installed: isInstalled, language: language()) == nil,
              ForkSenseVoiceBudget.allowsLoad(footprint: ForkSenseVoiceBudget.footprint(), available: available()) else { return }
        loader.load()
    }

    private static let log = Logger(subsystem: "anomaly.hex.mobile", category: "fork-sensevoice")

    /// Logs `record` with `state`, the app's state as its work started, without waiting for it.
    static func note(_ record: Record, state: Task<String?, Never>) {
        Task.detached(priority: .utility) {
            var record = record
            record.state = await state.value
            note(record)
        }
    }

    static func note(_ record: Record) {
        log.notice("sensevoice \(record.event, privacy: .public) \(record.detail, privacy: .public) language=\(record.language ?? "", privacy: .public) audio=\(record.audio ?? 0, privacy: .public) seconds=\(record.seconds ?? 0, privacy: .public) memory=\(record.memory ?? 0, privacy: .public) state=\(record.state ?? "", privacy: .public) error=\(record.error?.map(\.description).joined(separator: " <- ") ?? "", privacy: .public)")
        Record.append(record)
    }

    /// One error of a chain the log keeps, outermost first.
    struct ErrorLink: Codable, Equatable, Sendable {
        var domain: String
        var code: Int
        var description: String
        /// `NSDebugDescriptionErrorKey` and `NSLocalizedFailureReasonErrorKey`, where the
        /// description doesn't already say them.
        var debug: String?
        var reason: String?

        static let deepest = 5
        static let longestText = 500
        static let keptTail = 150

        /// `error` and the errors under it (`NSUnderlyingErrorKey`, or the first of
        /// `NSMultipleUnderlyingErrorsKey`), at most `deepest`, each text `cut`.
        static func chain(_ error: any Error) -> [ErrorLink] {
            var links: [ErrorLink] = []
            var next: NSError? = error as NSError
            while let error = next, links.count < deepest {
                let description = error.localizedDescription
                let debug = (error.userInfo[NSDebugDescriptionErrorKey] as? String).flatMap { $0.isEmpty || description.contains($0) ? nil : $0 }
                let reason = (error.userInfo[NSLocalizedFailureReasonErrorKey] as? String).flatMap { $0.isEmpty || description.contains($0) || debug?.contains($0) == true ? nil : $0 }
                links.append(ErrorLink(domain: error.domain, code: error.code, description: cut(description), debug: debug.map(cut), reason: reason.map(cut)))
                next = error.userInfo[NSUnderlyingErrorKey] as? NSError ?? (error.userInfo[NSMultipleUnderlyingErrorsKey] as? [NSError])?.first
            }
            return links
        }

        /// `text`, or when it's longer than `longestText` characters its start and last `keptTail`
        /// around "…", that many in all.
        static func cut(_ text: String) -> String {
            guard text.count > longestText else { return text }
            return String(text.prefix(longestText - keptTail - 1)) + "…" + String(text.suffix(keptTail))
        }
    }

    /// One SenseVoice decision, the newest `limit` kept in the App Group's
    /// `Library/fork-sensevoice.json` to read off the iPhone later. Never the transcript.
    struct Record: Codable, Equatable, Sendable {
        /// `transcribed`, `fallback`, `skipped`, `live` (one keyboard dictation's live words),
        /// `loaded`, `load-failed`, or `released` (this process's model), `keyboard` (why the
        /// keyboard didn't load it as it opened), `warm-restart` (Dictate opened Hex to warm the mic
        /// again, or why it didn't: `ForkSenseVoiceWarmRestart.Hold`), `download-started`, `downloaded`,
        /// `download-failed`, or `removed`.
        var event: String
        /// The engine, why the dictation fell back or skipped SenseVoice, `not-loaded` for live words
        /// left to the keyboard's own while the model isn't loaded, why the keyboard didn't load or let
        /// it go, or what the load or download did.
        var detail: String
        /// The language SenseVoice detected.
        var language: String?
        /// Seconds of audio.
        var audio: Double?
        /// Seconds from the recording to the text; for `live`, the longest round; for `loaded`,
        /// `load-failed`, and `downloaded`, how long that took.
        var seconds: Double?
        /// The process's highest footprint while SenseVoice ran, in MB.
        var memory: Double?
        var at = Date()
        var process = ForkSenseVoice.isKeyboard ? "keyboard" : "app"
        /// The app's state then (`ForkSenseVoice.applicationState`), for dictations and loads; none in the keyboard.
        var state: String?
        /// For an error (`fallback` `error …`, `load-failed`): the error and the ones under it.
        var error: [ErrorLink]?
        /// For a read error: the piece that threw (`2/3`), its frames, and the encoder bucket they
        /// were padded to; `language` is then the language it was read in, none for detected.
        var piece: String?
        var frames: Int?
        var bucket: Int?
        /// For an error or a load (`addCompute`): the encoder's compute units, the devices Core ML
        /// lists, the Neural Engine memory the process held in MB outside its footprint (`neural`) and
        /// in it (`neuralFootprint`; iOS 27 may count it there), what `os_proc_available_memory` left
        /// it in MB (0 where iOS sets no limit), and the OS version.
        var units: String?
        var devices: String?
        var neural: Double?
        var neuralFootprint: Double?
        var available: Double?
        var os: String?

        static let limit = 50

        init(event: String, detail: String, language: String? = nil, audio: Double? = nil, seconds: Double? = nil, memory: Double? = nil) {
            self.event = event
            self.detail = detail
            self.language = language
            self.audio = audio.map { ($0 * 100).rounded() / 100 }
            self.seconds = seconds.map { ($0 * 100).rounded() / 100 }
            self.memory = memory.map { $0.rounded() }
        }

        mutating func addCompute() {
            units = switch ForkSenseVoiceEngine.computeUnits {
            case .cpuOnly: "cpuOnly"
            case .cpuAndGPU: "cpuAndGPU"
            case .all: "all"
            case .cpuAndNeuralEngine: "cpuAndNeuralEngine"
            @unknown default: "\(ForkSenseVoiceEngine.computeUnits.rawValue)"
            }
            devices = MLModel.availableComputeDevices.map { device in
                switch device {
                case .cpu: "cpu"
                case .gpu: "gpu"
                case .neuralEngine(let engine): "neuralEngine(\(engine.totalCoreCount))"
                @unknown default: "unknown"
                }
            }.joined(separator: " ")
            neural = Self.megabytes(ForkSenseVoiceBudget.neuralEngineMemory())
            neuralFootprint = Self.megabytes(ForkSenseVoiceBudget.neuralEngineFootprint())
            available = Self.megabytes(Int(os_proc_available_memory()))
            let version = ProcessInfo.processInfo.operatingSystemVersion
            os = "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
        }

        private static func megabytes(_ bytes: Int) -> Double {
            (Double(bytes) / 1_048_576).rounded()
        }

        static var url: URL? {
            FileManager.default
                .containerURL(forSecurityApplicationGroupIdentifier: KeyboardBridge.appGroup)?
                .appendingPathComponent("Library/fork-sensevoice.json")
        }

        static let writes = DispatchQueue(label: "anomaly.hex.mobile.fork-sensevoice-log", qos: .utility)

        /// Adds `record` to the log on a serial queue, so nothing waits for the file.
        static func append(_ record: Record) {
            guard let url else { return }
            writes.async { write(record, to: url) }
        }

        /// Adds `record` to the log at `url`, keeping the newest `limit`. The app and the keyboard
        /// both write it, so the read and write hold an exclusive `flock` on `<url>.lock`.
        static func write(_ record: Record, to url: URL) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let lock = open(url.path(percentEncoded: false) + ".lock", O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
            guard lock >= 0 else { return }
            defer { close(lock) }
            guard flock(lock, LOCK_EX) == 0 else { return }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]
            let existing = (try? Data(contentsOf: url)).flatMap { try? decoder.decode([Record].self, from: $0) } ?? []
            guard let data = try? encoder.encode(Array((existing + [record]).suffix(limit))) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }

    /// The process's highest physical footprint while it runs, sampled every 20 ms.
    final class PeakFootprint: @unchecked Sendable {
        private let lock = NSLock()
        private var peak = 0
        private let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))

        init() {
            record()
            timer.schedule(deadline: .now(), repeating: .milliseconds(20))
            timer.setEventHandler { [weak self] in self?.record() }
            timer.resume()
        }

        var megabytes: Double {
            record()
            return lock.withLock { Double(peak) / 1_048_576 }
        }

        func stop() { timer.cancel() }

        private func record() {
            let footprint = ForkSenseVoiceBudget.footprint()
            lock.withLock { peak = max(peak, footprint) }
        }
    }
}

/// Loads SenseVoice in each process: the app's when a dictation starts or the download finishes,
/// the keyboard's as it opens (`ForkKeyboardSenseVoice`). Dictations don't wait for it
/// (`ForkSenseVoice.fallbackReason`): the first load of a new build compiles the encoder for the
/// Neural Engine, 23–31 s on a Mac (`ForkSenseVoiceShapes`), against 0.1 s for later loads.
actor ForkSenseVoiceLoader {
    enum State: Sendable { case notLoaded, loaded, failed }
    /// A read found no engine: a memory warning let the keyboard's go.
    struct NotLoaded: Error {}

    static let shared = ForkSenseVoiceLoader()

    private struct LoadFailure: Error {
        let error: any Error
        let retryAfter: ContinuousClock.Instant
    }

    private enum Status {
        case notLoaded, loaded, failed(LoadFailure)
    }

    private let buildEngine: @Sendable (URL) async throws -> ForkSenseVoiceEngine
    private let now: @Sendable () -> ContinuousClock.Instant
    private let status = OSAllocatedUnfairLock(initialState: Status.notLoaded)
    private var loaded: ForkSenseVoiceEngine?
    private var loading: Task<Result<ForkSenseVoiceEngine, LoadFailure>, Never>?
    private(set) var isChangingFiles = false
    private var generation = 0
    /// A release asked for while a load was still running: the load's engine isn't kept.
    private var releasesOnLoad = false

    init(
        buildEngine: @escaping @Sendable (URL) async throws -> ForkSenseVoiceEngine = { try ForkSenseVoiceEngine(directory: $0) },
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }
    ) {
        self.buildEngine = buildEngine
        self.now = now
    }

    /// This process's load, read without waiting for the loader.
    nonisolated static var state: State { shared.loadState }

    nonisolated var loadState: State {
        switch status.withLock({ $0 }) {
        case .notLoaded: return .notLoaded
        case .loaded: return .loaded
        case .failed(let failure): return now() < failure.retryAfter ? .failed : .notLoaded
        }
    }

    /// Starts or joins a load in the background.
    nonisolated func load() {
        Task.detached(priority: .userInitiated) { _ = try? await self.engine() }
    }

    /// The loaded engine, without loading it.
    func current() -> ForkSenseVoiceEngine? { isChangingFiles ? nil : loaded }

    func beginFileChange() async {
        precondition(!isChangingFiles)
        isChangingFiles = true
        generation += 1
        let task = loading
        status.withLock { $0 = .notLoaded }
        _ = await task?.value
    }

    func endFileChange() {
        loaded = nil
        loading = nil
        releasesOnLoad = false
        status.withLock { $0 = .notLoaded }
        isChangingFiles = false
    }

    /// Lets the loaded engine go (Core ML keeps about 28 MB of the first load), so the next use
    /// loads it again; one still loading isn't kept when it finishes, and
    /// a read under way keeps it until it ends. False when none was loaded or loading.
    func release() -> Bool {
        if loaded != nil {
            loaded = nil
            status.withLock { $0 = .notLoaded }
            return true
        }
        guard loading != nil else { return false }
        releasesOnLoad = true
        return true
    }

    /// The engine, loading it first if needed. The load is logged once, `loaded` or
    /// `load-failed`, with its seconds.
    func engine() async throws -> ForkSenseVoiceEngine {
        guard !isChangingFiles else { throw NotLoaded() }
        if let loaded { return loaded }
        if case .failed(let failure) = status.withLock({ $0 }) {
            guard now() >= failure.retryAfter else { throw failure.error }
            status.withLock { $0 = .notLoaded }
        }
        let startedGeneration = generation
        let task = loading ?? Task.detached(priority: .userInitiated) { [buildEngine, now] () -> Result<ForkSenseVoiceEngine, LoadFailure> in
            let started = ContinuousClock.now
            let state = Task { await ForkSenseVoice.applicationState() }
            let peak = ForkSenseVoice.PeakFootprint()
            defer { peak.stop() }
            func finish(_ record: ForkSenseVoice.Record, error: (any Error)? = nil) {
                var record = record
                record.error = error.map(ForkSenseVoice.ErrorLink.chain)
                record.addCompute()
                ForkSenseVoice.note(record, state: state)
            }
            do {
                let engine = try await buildEngine(ForkSenseVoice.directory)
                finish(ForkSenseVoice.Record(event: "loaded", detail: ForkSenseVoice.engineName, seconds: (ContinuousClock.now - started) / .seconds(1), memory: peak.megabytes))
                return .success(engine)
            } catch {
                let retryAfter = now().advanced(by: .seconds(30))
                let ns = error as NSError
                finish(ForkSenseVoice.Record(event: "load-failed", detail: "\(ns.domain) \(ns.code)", seconds: (ContinuousClock.now - started) / .seconds(1), memory: peak.megabytes), error: error)
                return .failure(LoadFailure(error: error, retryAfter: retryAfter))
            }
        }
        loading = task
        let result = await task.value
        guard generation == startedGeneration else { throw NotLoaded() }
        if loading == task {
            loading = nil
            switch result {
            case .success(let engine):
                if !releasesOnLoad {
                    loaded = engine
                    status.withLock { $0 = .loaded }
                }
            case .failure(let failure):
                status.withLock { $0 = .failed(failure) }
            }
            releasesOnLoad = false
        }
        switch result {
        case .success(let engine): return engine
        case .failure(let failure): throw failure.error
        }
    }
}
