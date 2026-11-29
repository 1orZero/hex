import Foundation

/// Labs › SenseVoice（中文） in the keyboard (fork), run as `KeyboardParakeet` runs Parakeet: loaded
/// from the App Group after the keyboard's first frame and launch work (`warmUp`, beside Parakeet's
/// in `KeyboardViewController.scheduleLaunchWork`), off the main thread, where
/// `ForkSenseVoiceKeyboard.decide` allows it, and kept while the keyboard's process lives, until a
/// memory warning (`handleMemoryWarning`, beside Parakeet's in `KeyboardLocalDictation`), after
/// which nothing loads for `KeyboardParakeet.reloadAfterWarning`. Never beside Parakeet: where
/// Parakeet's plan picks a model or this process holds one, SenseVoice doesn't load, and one loaded
/// goes. A dictation never waits for it: until it has loaded, `ForkSenseVoice.transcribe` leaves
/// the dictation to three-language dictation and Apple's speech recognition. What it did goes to
/// the App Group for the Labs card (`ForkSenseVoiceKeyboardStatus`), and each decision not to load
/// to `fork-sensevoice.json` as `keyboard`.
@MainActor
final class ForkKeyboardSenseVoice {
    static let shared = ForkKeyboardSenseVoice()

    private var loadTask: Task<Void, Never>?
    /// No Neural Engine, or SenseVoice didn't run on it: not loaded again in this process.
    private var setAside = false
    private var memoryWarnedAt: Date?
    private var lastNote = ""

    /// `memoryWarned`: iOS warned the keyboard's view controller about memory since it opened.
    func warmUp(memoryWarned: Bool) {
        let memory = KeyboardParakeet.memory()
        let status = ForkSenseVoiceKeyboardStatus()
        let decision = ForkSenseVoiceKeyboard.decide(
            applies: ForkSenseVoice.skipReason(
                enabled: ForkSenseVoice.isEnabled,
                installed: ForkSenseVoice.isInstalled,
                language: ForkSenseVoice.dictationLanguage
            ) == nil,
            droplineSelected: ForkDroplineSettings().isSelected,
            parakeet: KeyboardParakeet.choice() != nil || KeyboardParakeet.shared.holdsModel,
            model: ForkSenseVoiceLoader.state,
            loading: loadTask != nil,
            setAside: setAside,
            memoryWarned: memoryWarned
                || memoryWarnedAt.map { Date().timeIntervalSince($0) < KeyboardParakeet.reloadAfterWarning } == true,
            footprint: memory.footprint,
            available: memory.available,
            hasNeuralEngine: ForkSenseVoice.hasNeuralEngine
        )
        switch decision {
        case .leave:
            return
        case .release(let reason):
            release(reason)
        case .keep:
            if status.state?.state != .ready { status.set(.ready) }
        case .tooSmall(let limit):
            note("too-small", "limit \(Self.mb(limit)) MB, needs \(Self.mb(ForkSenseVoiceBudget.requiredLimit)) MB")
        case .unavailable(let reason, let free):
            if reason == .noNeuralEngine { setAside = true }
            let needs = free.map { ": \(Self.mb($0)) MB free, needs \(Self.mb(ForkSenseVoiceBudget.loadHeadroom)) MB" } ?? ""
            note(reason.rawValue, reason.rawValue + needs)
            status.set(.unavailable, reason: reason, free: free)
        case .load:
            load(neuralBefore: memory.neural)
        }
    }

    /// When Dictate last opened Hex for the warm restart (`noteOpenedHex`), in the App Group.
    static let warmRestartOpenedAtKey = "fork.senseVoice.warmRestartOpenedAt"
    /// The last hold the log noted (`ForkSenseVoiceWarmRestart.Hold.key`), across keyboard processes.
    static let warmRestartHeldKey = "fork.senseVoice.warmRestartHeld"

    /// The fork's reason for the keyboard to hand its Dictate to Hex, asked before upstream's in
    /// `KeyboardViewController.syncLocalDictationAvailability`: `.openedHex` while
    /// `ForkSenseVoiceWarmRestart.opensHex` and nothing holds it (`ForkSenseVoiceWarmRestart.hold`), so
    /// the route is `.opensHex(.openedHex)`, which from iOS 26 shows no line and opens Hex with the cold
    /// start's URL (`KeyboardViewModel.dictateWhereUnavailable`) from Dictate, the Hex key, and the bar's
    /// Hex mark; else nil, and upstream's reason stands. A hold goes to `fork-sensevoice.json` as
    /// `warm-restart`, once each, but not within `KeyboardLaunchRequest.handoffWindow` of the opening:
    /// until Hex writes its first snapshot, and while its recording opens before the session's
    /// microphone runs, the handoff reads as a hold.
    static var warmRestartReason: KeyboardSelfDictation.Reason? {
        guard ForkSenseVoice.isEnabled else { return nil }
        let bridge = KeyboardBridge()
        let warmDuration = bridge.warmDuration
        guard ForkSenseVoiceWarmRestart.opensHex(
            applies: ForkSenseVoice.skipReason(enabled: true, installed: ForkSenseVoice.isInstalled, language: ForkSenseVoice.dictationLanguage) == nil,
            droplineSelected: ForkDroplineSettings().isSelected,
            warmDuration: warmDuration,
            keyboardReads: ForkSenseVoiceLoader.state == .loaded || shared.loadTask != nil || KeyboardParakeet.shared.holdsModel
        ) else { return nil }
        let defaults = UserDefaults(suiteName: KeyboardBridge.appGroup)
        let now = Date().timeIntervalSince1970
        let openedAt = defaults?.object(forKey: warmRestartOpenedAtKey) as? Double
        guard let hold = ForkSenseVoiceWarmRestart.hold(
            snapshot: bridge.snapshot(),
            openedAt: openedAt,
            warmDuration: warmDuration,
            now: now
        ) else { return .openedHex }
        let handingOff = openedAt.map { now - $0 <= KeyboardLaunchRequest.handoffWindow } ?? false
        if !handingOff, defaults?.string(forKey: warmRestartHeldKey) != hold.key {
            defaults?.set(hold.key, forKey: warmRestartHeldKey)
            let detail = hold.detail(now: now, warmDuration: warmDuration)
            Task.detached(priority: .utility) { ForkSenseVoice.note(ForkSenseVoice.Record(event: "warm-restart", detail: detail)) }
        }
        return nil
    }

    /// The keyboard opened Hex with the cold start's URL, `reason` the route's (the fork's hook in
    /// `KeyboardViewController`'s `onOpenURL`, beside upstream's `recordHandedToHex`). From iOS 26 only
    /// `warmRestartReason` gives `.openedHex`: the time is when `ForkSenseVoiceWarmRestart.hold` counts
    /// the picked duration from, logged as `warm-restart` `opened Hex`.
    static func noteOpenedHex(_ reason: KeyboardSelfDictation.Reason) {
        guard reason == .openedHex else { return }
        UserDefaults(suiteName: KeyboardBridge.appGroup)?.set(Date().timeIntervalSince1970, forKey: warmRestartOpenedAtKey)
        Task.detached(priority: .utility) { ForkSenseVoice.note(ForkSenseVoice.Record(event: "warm-restart", detail: "opened Hex")) }
    }

    /// iOS warned the keyboard about memory: the model goes (a read under way keeps it until it
    /// ends), and no new load starts in this process for `KeyboardParakeet.reloadAfterWarning`.
    func handleMemoryWarning() {
        memoryWarnedAt = Date()
        release("memory warning")
    }

    private func load(neuralBefore: Int) {
        let status = ForkSenseVoiceKeyboardStatus()
        status.set(.preparing)
        loadTask = Task { [weak self] in
            let loaded: Bool
            do {
                _ = try await ForkSenseVoiceLoader.shared.engine()
                loaded = true
            } catch {
                loaded = false
            }
            let after = KeyboardParakeet.memory()
            guard let self else { return }
            self.loadTask = nil
            guard loaded else {
                status.set(.unavailable, reason: .loadFailed)
                return
            }
            // A memory warning while it loaded: the loader didn't keep it.
            guard ForkSenseVoiceLoader.state == .loaded else { return }
            // From iOS 27 the Neural Engine's memory is the process's to read; before, Core ML's
            // `.cpuAndNeuralEngine` on a device that lists a Neural Engine stands.
            if after.neural > 0, after.neural - neuralBefore < KeyboardParakeet.neuralEngineEvidence {
                self.setAside = true
                status.set(.unavailable, reason: .notOnNeuralEngine)
                self.release("not on the Neural Engine", clearsStatus: false)
                return
            }
            status.set(.ready)
        }
    }

    private func release(_ reason: String, clearsStatus: Bool = true) {
        Task.detached(priority: .utility) {
            guard await ForkSenseVoiceLoader.shared.release() else { return }
            ForkSenseVoice.note(ForkSenseVoice.Record(event: "released", detail: reason))
            if clearsStatus { ForkSenseVoiceKeyboardStatus().set(nil) }
        }
    }

    /// Logged once per `key` in a row, so a keyboard short of memory at every open doesn't push
    /// the dictations out of the log's 50 records.
    private func note(_ key: String, _ detail: String) {
        guard key != lastNote else { return }
        lastNote = key
        Task.detached(priority: .utility) { ForkSenseVoice.note(ForkSenseVoice.Record(event: "keyboard", detail: detail)) }
    }

    private static func mb(_ bytes: Int) -> Int { bytes / ForkSenseVoiceBudget.megabyte }
}
