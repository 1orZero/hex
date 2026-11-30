import Foundation

extension LocalTranscribing {
    /// This engine's transcription behind the fork's cloud providers, Dropline
    /// (`ForkDroplineRecognition`) or Qwen (`ForkDashScopeRecognition`): the selected provider,
    /// this engine otherwise and on any provider failure. An empty answer means it heard no
    /// speech.
    nonisolated func transcribePreferringDropline(
        _ audioURL: URL,
        vocabulary: [String],
        dashScope: ForkDashScopeRecognition = ForkDashScopeRecognition(),
        dropline: ForkDroplineRecognition = ForkDroplineRecognition()
    ) async throws -> String {
        if dashScope.settings.isSelected {
            let result = try await dashScope.recognize(audioURL, hints: vocabulary, budget: .seconds(25)) {
                try await self.transcribe(audioURL, vocabulary: vocabulary)
            }
            switch result {
            case .dashScope(let answer):
                return try answer.spokenText()
            case .local(let text, _):
                return text
            }
        }
        let result = try await dropline.recognize(audioURL, hints: vocabulary) {
            try await self.transcribe(audioURL, vocabulary: vocabulary)
        }
        switch result {
        case .dropline(let answer):
            return try answer.spokenText()
        case .local(let text, _):
            return text
        }
    }
}
