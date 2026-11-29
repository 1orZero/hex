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
    ///   - keyboardReads: the keyboard dictates with a model of its own: SenseVoice loaded or loading
    ///     in this keyboard, or Parakeet's plan picks a model for it or this process holds one.
    static func opensHex(applies: Bool, droplineSelected: Bool, warmDuration: WarmSessionDuration, keyboardReads: Bool) -> Bool {
        applies && !droplineSelected && warmDuration != .off && !keyboardReads
    }
}
