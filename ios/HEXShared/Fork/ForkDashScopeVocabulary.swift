import Foundation

/// The words that help DashScope spell a dictation: Hex's vocabulary folded into one list.
nonisolated struct ForkDashScopeWords: Equatable, Sendable {
    static let superWeight = 50
    static let weight = 5
    static let limit = 2_000

    /// Every word, super words first, without duplicates (compared in lower case).
    var all: [String]
    var superWords: Set<String>

    /// The streaming model's `parameters.vocabulary`: super words at 50, the rest at 5, at most
    /// `limit` of them (the first ones).
    var hotwords: [String: Int] {
        Dictionary(uniqueKeysWithValues: all.prefix(Self.limit).map {
            ($0, superWords.contains($0.lowercased()) ? Self.superWeight : Self.weight)
        })
    }
}

nonisolated enum ForkDashScopeVocabulary {
    private struct MacCopy: Decodable {
        let terms: [String]
    }

    /// In this order: the super words, the iPhone's whole list (whatever the Custom vocabulary
    /// switch says), all of the Mac's terms (the iPhone's list holds only the first 90; they
    /// pass the iPhone list's length and size checks), then `hints` (the caller's recognition hints, with the words Hex learned).
    static func words(
        hints: [String],
        settings: ForkDashScopeSettings = ForkDashScopeSettings(),
        vocabulary: CustomVocabularySettings = CustomVocabularySettings(),
        macCopy: URL? = ForkMacVocabulary.copyURL
    ) -> ForkDashScopeWords {
        let superWords = settings.superWords
        let mac = macCopy
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode(MacCopy.self, from: $0).terms } ?? []
        let macTerms = mac.filter {
            let term = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            return term.count <= CustomVocabularySettings.maxTermLength && VocabularySpelling.normalizedKey(term).count >= 2
        }
        var seen: Set<String> = []
        var all: [String] = []
        for word in superWords + vocabulary.terms + macTerms + hints {
            let word = word.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !word.isEmpty, seen.insert(word.lowercased()).inserted else { continue }
            all.append(word)
        }
        return ForkDashScopeWords(all: all, superWords: Set(superWords.map { $0.lowercased() }))
    }
}
