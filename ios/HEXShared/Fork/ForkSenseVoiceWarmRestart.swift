import Foundation

/// Labs › SenseVoice（中文） with Keep mic warm (fork): once the warm session is over, the keyboard's
/// Dictate opens Hex the way it did before iOS 26 (upstream's cold start: `KeyboardLaunchRequest.startRecording`
/// with the keyboard's job, `DictationController.handleKeyboardLaunch`), so Hex warms the mic again for
/// the picked duration and records this dictation, which SenseVoice reads in the app. Only where the
/// keyboard wouldn't read it with SenseVoice itself, which is every keyboard under
/// `ForkSenseVoiceBudget.requiredLimit`. The keyboard asks on each sync
/// (`ForkKeyboardSenseVoice.warmRestartReason`); while the warm session runs, its route takes the
/// dictation first, so this only decides what Dictate does once the session has ended.
nonisolated enum ForkSenseVoiceWarmRestart {
    /// - Parameters:
    ///   - applies: SenseVoice reads dictations in the dictation language: the lab is on, its model is
    ///     downloaded, and the language is one it covers (`ForkSenseVoice.skipReason` is nil).
    ///   - droplineSelected: Dropline writes the dictation first, in the keyboard as in the app.
    ///   - warmDuration: Keep mic warm as `KeyboardBridge.warmDuration` reads it.
    ///   - keyboardReads: the keyboard dictates with a model of its own: SenseVoice or Parakeet loaded
    ///     or loading in this keyboard.
    static func opensHex(applies: Bool, droplineSelected: Bool, warmDuration: WarmSessionDuration, keyboardReads: Bool) -> Bool {
        applies && !droplineSelected && warmDuration != .off && !keyboardReads
    }

    /// Why Dictate keeps a dictation `opensHex` would hand to Hex in the keyboard, which dictates it
    /// as it would without the lab (Apple's speech recognition).
    enum Hold: Equatable {
        /// The warm session's time hasn't run out (`KeyboardSnapshot.expiresAt`), but Hex stopped
        /// answering it: iOS ended or suspended Hex, or its microphone stopped.
        case hexNotAnswering(warmUntil: TimeInterval)
        /// Dictate opened Hex for the warm restart less than the picked duration ago, and Hex didn't
        /// keep the session it started.
        case openedRecently(at: TimeInterval)

        /// One per hold: the log notes a hold once (`ForkKeyboardSenseVoice.warmRestartReason`).
        var key: String {
            switch self {
            case .hexNotAnswering(let until): "hex-not-answering@\(Int(until))"
            case .openedRecently(let at): "opened-recently@\(Int(at))"
            }
        }

        /// The `warm-restart` record's detail in `fork-sensevoice.json`.
        func detail(now: TimeInterval, warmDuration: WarmSessionDuration) -> String {
            switch self {
            case .hexNotAnswering(let until): "hex-not-answering: \(Int(until - now)) s of the warm session left"
            case .openedRecently(let at): "opened-recently: Hex opened \(Int(now - at)) s ago, Keep mic warm \(warmDuration.rawValue)"
            }
        }
    }

    /// Only the first Dictate once the warm session's time has run out opens Hex; nil opens it.
    /// - Parameters:
    ///   - snapshot: what Hex last wrote for the keyboard. A live session takes the dictation first.
    ///   - openedAt: when Dictate last opened Hex for the warm restart.
    static func hold(snapshot: KeyboardSnapshot, openedAt: TimeInterval?, warmDuration: WarmSessionDuration, now: TimeInterval) -> Hold? {
        guard !snapshot.isAvailable(at: now) else { return nil }
        if snapshot.expiresAt > now { return .hexNotAnswering(warmUntil: snapshot.expiresAt) }
        if let openedAt, let seconds = warmDuration.seconds, (0..<seconds).contains(now - openedAt) {
            return .openedRecently(at: openedAt)
        }
        return nil
    }
}
