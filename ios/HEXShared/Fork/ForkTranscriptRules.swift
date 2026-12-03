import Foundation

nonisolated enum ForkTranscriptRules {
    private static let han = #"\p{Script=Han}"#
    private static let asciiAlnum = #"[A-Za-z0-9]"#
    private static let asciiWord = #"[A-Za-z0-9_]"#
    private static let jsWhitespace = #"\u0009-\u000D\u0020\u00A0\u1680\u2000-\u200A\u2028\u2029\u202F\u205F\u3000\uFEFF"#
    private static let lineStart = #"(?:\A|(?<=[\r\n\u2028\u2029]))"#
    private static let cjk = #"[\#(han)\u3001-\u303f\uff01-\uff0f\uff1a-\uff20\uff3b-\uff40\uff5b-\uff65]"#
    private static let dots = #"[…‥⋯·・]"#
    private static let cjkLeft = #"(?:\#(cjk)|\#(cjk)[”’]|[“‘])"#
    private static let cjkRight = #"(?:\#(cjk)|[“‘]\#(cjk)|[”’])"#
    private static let horizontalBlank = #"[\#(jsWhitespace)&&[^\r\n\u2028\u2029]]+"#

    private static let mixedBoundary = try! NSRegularExpression(pattern:
        #"(?<=\#(han))(?=(?:[“‘])?\#(asciiAlnum))|(?<=\#(asciiAlnum)(?:[”’])?)(?=\#(han))"#
    )
    private static let spacedCjk = try! NSRegularExpression(pattern:
        #"(\#(cjkLeft))\#(horizontalBlank)(?=\#(cjkRight)|\#(dots))|(\#(dots))\#(horizontalBlank)(?=\#(cjkRight))"#
    )
    private static let quoted = try! NSRegularExpression(pattern:
        #"(\x60{3}(?s:.*?)\x60{3}|\x60[^\x60\n]*\x60|「[^」]*」|『[^』]*』|“[^”]*”|"[^"\n]*"|‘[^’]*’|(?<!\#(asciiWord))'[^'\n]+'(?!\#(asciiWord)))"#
    )
    private static let requestStart = try! NSRegularExpression(pattern:
        #"(?:[請请幫帮]|我(?:想|[覺觉]得|需要|[們们])|你(?:可以|可不可以|可唔可以|能|有|知)|所以|但是|可是|另外|然[後后]|[現现]在|其[實实]|[為为]什[麼么]|能不能|可不可以|[這这][個个])"#
    )
    private static let chinesePause = try! NSRegularExpression(pattern:
        #"(\#(lineStart)|[，,。！？!?；;][ \t]*)((?:[啊嗯哎欸誒诶呃][，,。][ \t]*)+)(?=[\p{L}\p{N}])"#
    )
    private static let englishSounds = #"[Uu]m+|[Uu]h+"#
    private static let chineseSounds = #"啊[，,][\#(jsWhitespace)]*啊|呃"#
    private static let englishPause = try! NSRegularExpression(pattern:
        #"(\#(lineStart)|[，,。！？!?；;][ \t]*|\.[ \t]+|[ \t]+)(?:(?:\#(englishSounds))(?:[，,][ \t]*|[.?][ \t]+|[ \t]+))+(?=[\p{L}\p{N}])([a-z]+(?!\#(asciiWord)))?"#
    )
    private static let onlyChineseFillers = try! NSRegularExpression(pattern:
        #"^[\#(jsWhitespace)]*(?:(?:\#(chineseSounds))[，,。. \t\n]*)+\z"#
    )
    private static let onlyMixedFillers = try! NSRegularExpression(pattern:
        #"^[\#(jsWhitespace)]*(?:(?:\#(chineseSounds)|\#(englishSounds))[，,。. \t\n]*)+\z"#
    )
    private static let sentenceStarters: Set<String> = [
        "a", "actually", "after", "are", "can", "could", "do", "how", "is", "it", "let",
        "not", "please", "so", "that", "the", "there", "this", "we", "what", "when",
        "which", "why", "would", "you",
    ]
    private static let orphanedStart = try! NSRegularExpression(pattern:
        #"^(?:[，,、。；;：:\#(jsWhitespace)]|\.(?=[\#(jsWhitespace)])|呃(?=[，,][ \t]*[，,]))+"#
    )
    private static let startingAh = try! NSRegularExpression(pattern: #"^(?:啊[，,][ \t]*)+"#)
    private static let noteMarker = try! NSRegularExpression(pattern: #"^(?:[-•]|([0-9]+)\.)(?: |(?=\#(cjk)))"#)
    private static let noteBreak = try! NSRegularExpression(pattern: #"\#(quoted.pattern)|(\r\n|[\r\n\u2028\u2029])"#)

    static func apply(_ text: String, style: DictationStyle, language: String?) -> String {
        guard style != .verbatim else { return text }
        let languageCode = language.flatMap { Locale(identifier: $0).language.languageCode?.identifier }
        let includeEnglish = switch languageCode {
        case nil, "und", "en", "zh", "yue": true
        default: false
        }
        let spaced = spaceCjk(text)
        let styled = style == .notes ? cleanNoteItems(spaced, includeEnglish: includeEnglish) : spaced
        return removeFillers(styled, includeEnglish: includeEnglish)
    }

    static func spaceCjk(_ text: String) -> String {
        let spaced = replacing(mixedBoundary, in: text, with: " ")
        let closed = replacing(spacedCjk, in: spaced, with: "$1$2")
        return replacing(spacedCjk, in: closed, with: "$1$2")
    }

    private static func cleanNoteItems(_ text: String, includeEnglish: Bool) -> String {
        let input = text as NSString
        let breaks = noteBreak.matches(in: text, range: NSRange(location: 0, length: input.length))
            .compactMap { match in match.range(at: 2).location == NSNotFound ? nil : match.range }
        var start = 0
        var previousNumber: Int?
        var dropped = 0
        var result = ""
        var separator = ""
        for lineBreak in breaks + [NSRange(location: input.length, length: 0)] {
            var line = input.substring(with: NSRange(location: start, length: lineBreak.location - start))
            defer { start = NSMaxRange(lineBreak) }
            let source = line as NSString
            if let marker = noteMarker.firstMatch(in: line, range: NSRange(location: 0, length: source.length)) {
                let body = removeFillers(source.substring(from: NSMaxRange(marker.range)), includeEnglish: includeEnglish)
                let numberRange = marker.range(at: 1)
                let numbered = numberRange.location != NSNotFound
                let label = numbered ? source.substring(with: numberRange) : String(line.prefix(1))
                if numbered, let number = Int(label) {
                    if previousNumber != number - 1 { dropped = 0 }
                    previousNumber = number
                    if body.isEmpty {
                        dropped += 1
                        continue
                    }
                    line = (dropped == 0 ? label : String(number - dropped)) + ". " + body
                } else {
                    previousNumber = nil
                    dropped = 0
                    guard !body.isEmpty else { continue }
                    line = label + (numbered ? ". " : " ") + body
                }
            } else {
                previousNumber = nil
                dropped = 0
            }
            result += separator + line
            separator = input.substring(with: lineBreak)
        }
        return result
    }

    static func removeFillers(_ text: String, includeEnglish: Bool = true) -> String {
        let stripped = replacing(orphanedStart, in: text, with: "")
        let input = stripped as NSString
        let range = NSRange(location: 0, length: input.length)
        let onlyFillers = includeEnglish ? onlyMixedFillers : onlyChineseFillers
        if onlyFillers.firstMatch(in: stripped, range: range) != nil { return "" }

        var result = ""
        var start = 0
        for quote in quoted.matches(in: stripped, range: range) {
            let part = input.substring(with: NSRange(location: start, length: quote.range.location - start))
            result += cleanUnquoted(part, first: start == 0, includeEnglish: includeEnglish)
            result += input.substring(with: quote.range)
            start = NSMaxRange(quote.range)
        }
        result += cleanUnquoted(input.substring(from: start), first: start == 0, includeEnglish: includeEnglish)
        return replacing(orphanedStart, in: result, with: "")
    }

    private static func cleanUnquoted(_ text: String, first: Bool, includeEnglish: Bool) -> String {
        let chinese = replacing(chinesePause, in: text) { match, input in
            let prefix = input.substring(with: match.range(at: 1))
            let sounds = input.substring(with: match.range(at: 2))
            let end = NSMaxRange(match.range)
            let following = NSRange(location: end, length: input.length - end)
            if sounds.hasPrefix("呃，") || sounds.hasPrefix("呃,")
                || requestStart.firstMatch(in: text, options: .anchored, range: following) != nil {
                return prefix
            }
            let startsSentence = prefix.isEmpty ? first || match.range.location > 0
                : prefix.contains(where: { "。！？!?".contains($0) })
            return startsSentence ? prefix + replacing(startingAh, in: sounds, with: "")
                : input.substring(with: match.range)
        }
        guard includeEnglish else { return chinese }
        return replacing(englishPause, in: chinese) { match, input in
            let offset = match.range.location
            let prefix = input.substring(with: match.range(at: 1))
            let previous = offset > 0 ? input.character(at: offset - 1) : nil
            if let previous, (0x30...0x39).contains(previous), !prefix.isEmpty,
               prefix.utf8.allSatisfy({ $0 == 0x20 || $0 == 0x09 }) {
                return input.substring(with: match.range)
            }
            let startsSentence = offset == 0 || previous == 0x0A
                || prefix.contains(where: { "。！？.!?".contains($0) })
            let wordRange = match.range(at: 2)
            let word = wordRange.location == NSNotFound ? "" : input.substring(with: wordRange)
            let next = startsSentence && sentenceStarters.contains(word)
                ? word.prefix(1).uppercased() + word.dropFirst() : word
            return prefix + ([";", ",", "!", "?"].contains(prefix) && !word.isEmpty ? " " : "") + next
        }
    }

    private static func replacing(_ regex: NSRegularExpression, in text: String, with template: String) -> String {
        regex.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: text.utf16.count), withTemplate: template)
    }

    private static func replacing(
        _ regex: NSRegularExpression,
        in text: String,
        with replacement: (NSTextCheckingResult, NSString) -> String
    ) -> String {
        let input = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: input.length))
        guard !matches.isEmpty else { return text }

        var result = ""
        var start = 0
        for match in matches {
            result += input.substring(with: NSRange(location: start, length: match.range.location - start))
            result += replacement(match, input)
            start = NSMaxRange(match.range)
        }
        result += input.substring(from: start)
        return result
    }
}
