import Foundation

/// The keyboard's own dictation (`KeyboardTranscription`) behind the fork's Qwen provider:
/// Qwen's text when it is selected and answers, else nil, and the keyboard's local engine
/// transcribes the same recording. Hex's steps then run in the dictation language, as they do
/// for the app's dictations through Qwen.
enum ForkKeyboardDashScope {
    static let budget: Duration = .seconds(20)

    static func transcribe(_ url: URL, hints: [String]) async throws -> (String, SpeechLanguage, String)? {
        guard let answer = try await ForkDashScopeRecognition().answer(for: url, hints: hints, budget: budget) else { return nil }
        let identifier = LanguageSettings().effectiveDictationLanguage ?? Locale.preferredLanguages.first ?? "en-US"
        return (try answer.spokenText(), SpeechLanguage(locale: Locale(identifier: identifier), module: .speech), ForkDashScopeSettings().model.engine)
    }
}
