import FluidAudio
import SwiftUI

/// Labs › SenseVoice（中文） (fork), after the Dictation card: the switch, the model's download
/// with its progress, started by turning the switch on, and once it's on the iPhone, whether the
/// keyboard runs it (`ForkSenseVoiceKeyboardLine`), the recent dictations' engines
/// (`ForkSenseVoiceRecentDictations`), and Remove model.
struct ForkSenseVoiceSettingsCard: View {
    @State private var download = ForkSenseVoiceDownload.shared
    @State private var isEnabled = ForkSenseVoice.isEnabled
    @State private var isInstalled = ForkSenseVoice.isInstalled

    var body: some View {
        SettingsCard {
            SettingsToggleRow(
                title: "SenseVoice（中文）",
                detail: detail,
                isOn: Binding(get: { isEnabled }, set: setEnabled)
            )

            if let fraction = download.fraction {
                ProgressView(value: fraction)
                    .tint(HexTheme.success)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
            } else if isInstalled {
                if isEnabled {
                    ForkSenseVoiceKeyboardLine()
                    SettingsDivider()
                    ForkSenseVoiceRecentDictations()
                }

                SettingsDivider()

                Button(role: .destructive) {
                    let removal = download.remove()
                    refresh()
                    Task {
                        await removal.value
                        refresh()
                    }
                } label: {
                    Text(verbatim: "移除模型")
                        .font(.system(size: 15))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .frame(minHeight: 48)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(HexTheme.danger)
            }
        }
        .padding(.top, 8)
        .onAppear {
            refresh()
            if isEnabled { download.start(source: .labsAppear) }
        }
        .onChange(of: download.fraction == nil) { refresh() }
    }

    private var detail: String {
        if let fraction = download.fraction { return "下載中 \(Int(fraction * 100))%" }
        if download.failed { return "模型沒下載完成，請檢查網路後再開一次" }
        if !isInstalled { return "開啟後下載模型（約 230 MB）" }
        return "辨識時不參考 Custom vocabulary，Word replacements 照常套用"
    }

    private func setEnabled(_ value: Bool) {
        ForkSenseVoice.isEnabled = value
        isEnabled = value
        if value { download.start(source: .toggleOn) }
        if !value { download.cancel() }
    }

    private func refresh() {
        isEnabled = ForkSenseVoice.isEnabled
        isInstalled = ForkSenseVoice.isInstalled
    }
}

/// Under the switch once the model is on the iPhone: whether the keyboard runs SenseVoice, the limit
/// the keyboard measured, and the limit SenseVoice needs (`ForkSenseVoiceBudget.requiredLimit`), in
/// the words Settings › Dictation uses for Parakeet in the keyboard (`KeyboardParakeetStatus`). The
/// keyboard's word, written as it opens (`ForkSenseVoiceKeyboardStatus`), is read every 2 s, as there.
struct ForkSenseVoiceKeyboardLine: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 2)) { context in
            let status = ForkSenseVoiceKeyboardStatus()
            let lines = Self.lines(
                parakeetTakes: KeyboardParakeetPlan.current().modelChoice != nil,
                keyboardLimit: KeyboardParakeetSettings().keyboardLimit,
                keyboardState: status.state,
                reason: status.reason,
                free: status.free,
                now: context.date
            )
            VStack(alignment: .leading, spacing: 4) {
                ForEach(lines, id: \.self) { Text(verbatim: $0) }
            }
            .font(.system(size: 13))
            .foregroundStyle(HexTheme.textBase)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("fork-sensevoice-keyboard-status")
        }
    }

    /// Parakeet's plan taking the keyboard comes first, then a limit under SenseVoice's, then the
    /// limit and what the keyboard last said. Upstream's lines keep their words (and translations);
    /// only the two without a counterpart there are new.
    static func lines(
        parakeetTakes: Bool,
        keyboardLimit: Int?,
        keyboardState: (state: KeyboardParakeetSettings.KeyboardState, at: Date)?,
        reason: KeyboardParakeetSettings.UnavailableReason?,
        free: Int?,
        now: Date
    ) -> [String] {
        if parakeetTakes { return ["The keyboard uses Hex's speech model for this language instead of SenseVoice."] }
        let state = stateLine(keyboardState, reason: reason, free: free, now: now)
        guard let keyboardLimit, KeyboardParakeetStatus.megabytes(keyboardLimit) > 0 else { return [state] }
        let has = KeyboardParakeetStatus.megabytes(keyboardLimit)
        let needs = KeyboardParakeetStatus.megabytes(ForkSenseVoiceBudget.requiredLimit)
        guard keyboardLimit >= ForkSenseVoiceBudget.requiredLimit else {
            return [String(localized: "This iPhone's keyboard has \(has) MB; the model needs \(needs) MB, so it uses Apple's speech recognition.")]
        }
        return ["This iPhone's keyboard has \(has) MB; the model needs \(needs) MB.", state]
    }

    /// `KeyboardParakeetStatus.keyboardLine` with SenseVoice's load headroom.
    private static func stateLine(
        _ keyboardState: (state: KeyboardParakeetSettings.KeyboardState, at: Date)?,
        reason: KeyboardParakeetSettings.UnavailableReason?,
        free: Int?,
        now: Date
    ) -> String {
        switch keyboardState {
        case (.preparing, let at)? where now.timeIntervalSince(at) < 180:
            return String(localized: "Getting ready in the keyboard. After a download or an update, this takes a little longer.")
        case (.ready, _)?:
            return String(localized: "Ready in the keyboard")
        case (.unavailable, _)? where reason == .shortOfMemory:
            let needs = ForkSenseVoiceBudget.loadHeadroom
            guard let free, free < needs, KeyboardParakeetStatus.megabytes(free) > 0 else {
                return KeyboardParakeetStatus.unavailableLine(.shortOfMemory)
            }
            return String(localized: "The keyboard had \(KeyboardParakeetStatus.megabytes(free)) MB free when it last opened; loading the model needs \(KeyboardParakeetStatus.megabytes(needs)) MB, so it used Apple's speech recognition. It tries again the next time it opens.")
        case (.unavailable, _)? where reason != nil:
            return KeyboardParakeetStatus.unavailableLine(reason)
        default:
            return KeyboardParakeetStatus.unavailableLine(nil)
        }
    }
}

/// SenseVoice's model download, kept while Settings closes: FluidAudio's int8 files into
/// `ForkSenseVoice.directory` in the App Group, where the keyboard loads them too; the fp16 encoder
/// an earlier build downloaded is deleted once they're in. A download that fails or stalls turns
/// the lab off again, and its files resume the next time; one that finishes loads the model in the
/// app (`ForkSenseVoice.prewarm`). A new download or a removal waits for a cancelled one to finish,
/// and a cancelled one's progress and end no longer show (`generation`).
@MainActor
@Observable
final class ForkSenseVoiceDownload {
    enum Source: String {
        case labsAppear = "labs-appear"
        case toggleOn = "toggle-on"
    }

    typealias Transfer = @Sendable (@escaping @Sendable (Double) -> Void) async throws -> Void

    static let shared = ForkSenseVoiceDownload()

    /// The share downloaded while a download runs.
    private(set) var fraction: Double?
    private(set) var failed = false
    private let loader: ForkSenseVoiceLoader
    private let prewarm: (ForkSenseVoiceLoader) -> Void
    private let transfer: Transfer
    private var task: Task<Void, Never>?
    private var generation = 0

    init(
        loader: ForkSenseVoiceLoader = .shared,
        prewarm: @escaping (ForkSenseVoiceLoader) -> Void = { ForkSenseVoice.prewarm(loader: $0) },
        transfer: @escaping Transfer = ForkSenseVoiceDownload.transferModel
    ) {
        self.loader = loader
        self.prewarm = prewarm
        self.transfer = transfer
    }

    @discardableResult
    func start(source: Source) -> Task<Void, Never> {
        if fraction != nil, let task { return task }
        generation += 1
        let current = generation
        let previous = task
        let next = Task {
            await previous?.value
            guard generation == current, !Task.isCancelled else { return }
            defer {
                if generation == current {
                    fraction = nil
                    task = nil
                }
            }
            guard ForkSenseVoice.isEnabled else { return }
            failed = false
            if ForkSenseVoice.isInstalled {
                prewarm(loader)
                return
            }
            fraction = 0
            await loader.beginFileChange()
            var completed = false
            if generation == current, !Task.isCancelled, ForkSenseVoice.isEnabled {
                let directory = ForkSenseVoice.directory
                let required = [
                    SpeechModelStore.completeMarker,
                    ModelNames.SenseVoice.preprocessorFile,
                    ModelNames.SenseVoice.encoderInt8File,
                    ModelNames.SenseVoice.vocabularyFile,
                ]
                let missing = required.filter { !FileManager.default.fileExists(atPath: directory.appendingPathComponent($0).path) }
                let started = ContinuousClock.now
                ForkSenseVoice.note(ForkSenseVoice.Record(event: "download-started", detail: "\(source.rawValue) missing=\(missing.joined(separator: ","))"))
                do {
                    try await Self.download(using: transfer) { [weak self] value in
                        Task { @MainActor in
                            guard let self, self.generation == current, self.fraction != nil else { return }
                            self.fraction = value
                        }
                    }
                    if generation == current, !Task.isCancelled {
                        SpeechModelStore.markComplete(directory)
                        try? FileManager.default.removeItem(at: directory.appendingPathComponent(ModelNames.SenseVoice.encoderFile))
                        ForkSenseVoice.note(ForkSenseVoice.Record(event: "downloaded", detail: ForkSenseVoice.engineName, seconds: (ContinuousClock.now - started) / .seconds(1)))
                        completed = true
                    }
                } catch is CancellationError {
                } catch {
                    if generation == current, !Task.isCancelled {
                        failed = true
                        ForkSenseVoice.isEnabled = false
                        let ns = error as NSError
                        ForkSenseVoice.note(ForkSenseVoice.Record(event: "download-failed", detail: "\(ns.domain) \(ns.code)"))
                    }
                }
            }
            await loader.endFileChange()
            if completed, generation == current, !Task.isCancelled, ForkSenseVoice.isEnabled {
                prewarm(loader)
            }
        }
        task = next
        return next
    }

    func cancel() {
        generation += 1
        task?.cancel()
        fraction = nil
    }

    /// Turns the lab off and deletes the files once any download and load have stopped.
    func remove() -> Task<Void, Never> {
        cancel()
        ForkSenseVoice.isEnabled = false
        let current = generation
        let previous = task
        let next = Task {
            await previous?.value
            await loader.beginFileChange()
            let directory = ForkSenseVoice.directory
            SpeechModelStore.clearComplete(directory)
            if (try? FileManager.default.removeItem(at: directory)) != nil {
                ForkSenseVoice.note(ForkSenseVoice.Record(event: "removed", detail: "explicit"))
            }
            await loader.endFileChange()
            if generation == current { task = nil }
        }
        task = next
        return next
    }

    /// FluidAudio's download reports 0–50%, leaving the rest for a compile it doesn't do here.
    nonisolated private static func download(using transfer: @escaping Transfer, progress: @escaping @Sendable (Double) -> Void) async throws {
        try Task.checkCancellation()
        let reading = ProgressReading()
        SpeechModelStore.prepareRoot()
        let work = Task {
            try await transfer { value in
                reading.value = value
                progress(min(1, value * 2))
            }
        }
        do {
            try await StallWatch.run(
                limit: ParakeetTranscriber.downloadStallLimit,
                progress: { reading.value },
                operation: { try await work.value }
            )
        } catch {
            work.cancel()
            _ = await work.result
            throw error
        }
    }

    nonisolated private static func transferModel(progress: @escaping @Sendable (Double) -> Void) async throws {
        try await ModelHub.download(.senseVoiceSmall, to: SpeechModelStore.root, variant: SenseVoiceEncoderPrecision.int8.rawValue) { event in
            progress(event.fractionCompleted)
        }
    }
}
