import XCTest
@testable import HEX

@MainActor
final class ForkTranscriptRulesTests: XCTestCase {
    private struct MacCases: Decodable {
        let removeFillers: [String: String]
        let spaceCjk: [String: String]
    }

    private func macCases() throws -> MacCases {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "qa-transcript-rules", withExtension: "json"))
        return try JSONDecoder().decode(MacCases.self, from: Data(contentsOf: url))
    }

    func testMacFillerCases() throws {
        assertCases(try macCases().removeFillers, count: 26) { ForkTranscriptRules.removeFillers($0) }
    }

    func testMacSpacingCases() throws {
        assertCases(try macCases().spaceCjk, count: 6, applying: ForkTranscriptRules.spaceCjk)
    }

    private func assertCases(_ cases: [String: String], count: Int, applying rule: (String) -> String) {
        XCTAssertEqual(cases.count, count)
        for (input, expected) in cases {
            let actual = rule(input)
            XCTAssertTrue(
                actual.utf8.elementsEqual(expected.utf8),
                "\(input.debugDescription) → \(expected.debugDescription); got \(actual.debugDescription)"
            )
        }
    }

    func testSpacingKeepsLineBreaksAndSeparatesOnlyTheSpecifiedBoundaries() {
        XCTAssertEqual(ForkTranscriptRules.spaceCjk("說 “ 好 ” 吧"), "說“好”吧")
        XCTAssertEqual(ForkTranscriptRules.spaceCjk("𠀀A9𠀁😀用“SwiftUI”吧"), "𠀀 A9 𠀁😀用 “SwiftUI” 吧")
        XCTAssertEqual(ForkTranscriptRules.spaceCjk("改‘API’吧"), "改 ‘API’ 吧")
        XCTAssertEqual(ForkTranscriptRules.spaceCjk("한글APIかな"), "한글APIかな")
        XCTAssertEqual(
            ForkTranscriptRules.spaceCjk("你\u{00A0}好\r\n請用API\u{2028}說 好\u{2029}改 字"),
            "你好\r\n請用 API\u{2028}說好\u{2029}改字"
        )
    }

    func testFillersUseUTF16OffsetsAndJavaScriptBoundaries() {
        XCTAssertEqual(
            ForkTranscriptRules.removeFillers("😀𠀀。啊，𠀁\r\n啊，𠀂\u{2028}啊，𠀃\u{2029}啊，𠀄"),
            "😀𠀀。𠀁\r\n𠀂\u{2028}𠀃\u{2029}𠀄"
        )
        XCTAssertEqual(ForkTranscriptRules.removeFillers("Um, can你測試"), "Can你測試")
        XCTAssertEqual(ForkTranscriptRules.removeFillers("😀 ٣ um wide; 5 um wide"), "😀 ٣ wide; 5 um wide")
    }

    func testFillersLeaveQuotedCodeAndEmptyQuotesInPlace() {
        let input = "啊，請留下 ```swift\nUm, can you\n``` 和 `uh, code`。「」啊，明天再說。"
        XCTAssertEqual(
            ForkTranscriptRules.removeFillers(input),
            "請留下 ```swift\nUm, can you\n``` 和 `uh, code`。「」啊，明天再說。"
        )
        XCTAssertEqual(ForkTranscriptRules.removeFillers("中文'um, can you'結尾"), "中文'um, can you'結尾")
    }

    func testPolishedFormatsAfterStyleAndKeepsWhatTheModelHeard() async throws {
        let restore = try configurePipeline()
        defer { restore() }
        let input = "，這個請用Hex打字"
        let plain = await DictationPipeline(style: .polished, language: "zh-TW").run(input)
        XCTAssertEqual(plain.heard, input)
        XCTAssertEqual(plain.formatted, "這個請用 Hex 打字。")

        let replacement = DictationCorrection(heard: "product", meant: "Hex")
        let withReplacement = await DictationPipeline(
            style: .polished, language: "zh-TW", replacements: [replacement], lowercase: true
        ).run("，這個請用 product 打字")
        XCTAssertEqual(withReplacement.heard, "，這個請用 product 打字")
        XCTAssertEqual(withReplacement.formatted, "這個請用 hex 打字。")
    }

    func testTranslationFormatsOnlyTheFinalTextAndFailureUsesSpokenText() async throws {
        let restore = try configurePipeline(translationTarget: "zh-Hant")
        defer { restore() }
        let stub = StubTranslator()
        let translation = "呃，請用Hex打字"
        stub.replies = [.success(translation)]
        let pipeline = DictationPipeline(style: .polished, language: "en-US", translationEngine: stub.engine)
        let input = "Um, can you type in Hex?"
        let success = await pipeline.run(input)
        XCTAssertEqual(stub.inputs, [input])
        XCTAssertEqual(success.heard, input)
        XCTAssertEqual(success.translated, translation)
        XCTAssertEqual(success.formatted, "請用 Hex 打字。")

        stub.status = .supported
        let failure = await pipeline.run(input)
        XCTAssertNil(failure.translated)
        XCTAssertEqual(failure.translationFailure?.reason, .notDownloaded)
        XCTAssertEqual(failure.formatted, "Can you type in Hex?")
    }

    func testVerbatimKeepsFillersAndCasualAndNotesKeepTheirStyles() {
        let input = "啊，請用Hex打字。"
        XCTAssertEqual(DictationPipeline(style: .verbatim, language: "zh-TW").format(input, language: "zh-TW"), input)
        XCTAssertEqual(
            DictationPipeline(style: .casual, language: "zh-TW").format(input, language: "zh-TW"),
            "請用 Hex 打字"
        )
        XCTAssertEqual(
            DictationPipeline(style: .notes, language: "zh-TW").format("請用Hex打字。請用API測試。", language: "zh-TW"),
            "- 請用 Hex 打字\n- 請用 API 測試"
        )
        XCTAssertEqual(
            DictationPipeline(style: .polished, language: "en-US").format("Er, 我用Hex打字", language: "en-US"),
            "我用 Hex 打字。"
        )
    }

    func testFillerOnlyRecognitionCanProduceAnEmptyFinalTranscript() async throws {
        let restore = try configurePipeline()
        defer { restore() }
        let input = "啊，啊。呃 um"
        XCTAssertEqual(ForkTranscriptRules.removeFillers(input), "")
        let stages = await DictationPipeline(style: .polished, language: "zh-TW").run(input)
        XCTAssertEqual(stages.heard, input)
        XCTAssertEqual(stages.formatted, "")
    }

    func testPortugueseDictationAndTranslationKeepMeaningfulUm() async throws {
        let portuguese = DictationPipeline(style: .polished, language: "pt-BR")
        XCTAssertEqual(portuguese.format("Compre um livro.", language: "pt-BR"), "Compre um livro.")
        XCTAssertEqual(portuguese.format("Um", language: "pt-BR"), "Um.")

        let restore = try configurePipeline(translationTarget: "pt-PT")
        defer { restore() }
        let stub = StubTranslator()
        let translated = "Um guia para每一個人, uh, funciona."
        stub.replies = [.success(translated)]
        let stages = await DictationPipeline(style: .polished, language: "zh-TW", translationEngine: stub.engine)
            .run("這本手冊對大家都有幫助。")
        XCTAssertEqual(stages.translated, translated)
        XCTAssertEqual(stages.formatted, "Um guia para 每一個人, uh, funciona.")
    }

    func testGermanKeepsUmAndChineseStillRemovesEnglishFillers() {
        let german = DictationPipeline(style: .polished, language: "de-DE")
        for input in ["Es geht um das Buch.", "Um acht Uhr treffen wir uns."] {
            XCTAssertEqual(german.format(input, language: "de-DE"), input)
        }
        for language in ["zh-Hant-TW", "yue-Hant-HK", "und"] {
            XCTAssertEqual(
                ForkTranscriptRules.apply("Um, can you check?", style: .polished, language: language),
                "Can you check?"
            )
        }
    }

    func testNotesCleanItemBodiesDropOnlyEmptyItemsAndKeepNumbering() {
        let notes = DictationPipeline(style: .notes, language: "zh-TW")
        XCTAssertEqual(notes.format("呃。呃。", language: "zh-TW"), "")
        XCTAssertEqual(notes.format("1. 呃\n2. 呃", language: "zh-TW"), "")
        XCTAssertEqual(notes.format("呃。請用Hex打字。", language: "zh-TW"), "- 請用 Hex 打字")
        XCTAssertEqual(
            notes.format("呃，請買牛奶。呃，請買麵包。", language: "zh-TW"),
            "- 請買牛奶\n- 請買麵包"
        )
        XCTAssertEqual(
            notes.format("1. 呃\n2. 呃，請買牛奶\n3. 呃\n4. 呃，請買麵包", language: "zh-TW"),
            "1. 請買牛奶\n2. 請買麵包"
        )
        XCTAssertEqual(
            ForkTranscriptRules.apply("- ```text\n- 呃，請保留\n```\n- 呃，請買牛奶", style: .notes, language: "zh-TW"),
            "- ```text\n- 呃，請保留\n```\n- 請買牛奶"
        )
    }

    func testNotesKeepLineSeparatorsWhileCleaningItems() {
        let notes = DictationPipeline(style: .notes, language: "zh-TW")
        for separator in ["\n", "\r\n", "\r", "\u{2028}", "\u{2029}"] {
            let fillers = ["1. 呃", "2. 呃"].joined(separator: separator)
            XCTAssertEqual(ForkTranscriptRules.apply(fillers, style: .notes, language: "zh-TW"), "")
            XCTAssertEqual(notes.format(fillers, language: "zh-TW"), "")

            let mixed = ["1. 呃", "2. 呃，請買牛奶", "3. 呃", "4. 呃，請買麵包", "5. 呃"]
                .joined(separator: separator)
            let actual = ForkTranscriptRules.apply(mixed, style: .notes, language: "zh-TW")
            let expected = ["1. 請買牛奶", "2. 請買麵包"].joined(separator: separator)
            XCTAssertTrue(actual.utf8.elementsEqual(expected.utf8), "\(separator.debugDescription): \(actual.debugDescription)")
        }
    }

    private func configurePipeline(translationTarget: String? = nil) throws -> () -> Void {
        let group = KeyboardBridge.appGroup
        let defaults = try XCTUnwrap(UserDefaults(suiteName: group))
        let keys = [
            "experiments.cleanupTagger",
            "experiments.translateDictation",
            "experiments.translateDictation.target",
            "experiments.translateDictation.pastesTranslation",
            "experiments.translateDictation.lastFailure",
        ]
        let original = defaults.persistentDomain(forName: group) ?? [:]
        CleanupTaggerSettings(defaults: defaults).isEnabled = false
        let translation = DictationTranslationSettings(defaults: defaults)
        translation.isEnabled = translationTarget != nil
        if let translationTarget { translation.targetLanguage = translationTarget }
        return {
            for key in keys {
                defaults.set(original[key], forKey: key)
            }
        }
    }
}
