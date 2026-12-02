import Foundation

/// The streaming model's wire format (`wss://<host>/api-ws/v1/inference`), as pure functions.
nonisolated enum ForkDashScopeRequests {
    static let model = ForkDashScopeModel.stream.rawValue
    static let engine = "Qwen-Audio 3.1 串流 (keyboard)"

    /// The run-task frame. `format` is `pcm` for audio sent while recording and `opus` for a
    /// whole recording. `keep_dialect` is always on, so Cantonese stays Cantonese; `input`
    /// is always empty (no text before the cursor is sent).
    static func runTask(
        taskID: String,
        format: String,
        words: ForkDashScopeWords,
        settings: ForkDashScopeSettings
    ) -> String {
        var parameters: [String: Any] = [
            "format": format,
            "sample_rate": 16_000,
            "intermediate_result_enabled": true,
            "heartbeat": true,
            "keep_dialect": true,
            "disfluency_removal_enabled": settings.disfluencyRemoval,
        ]
        let hotwords = words.hotwords
        if !hotwords.isEmpty { parameters["vocabulary"] = hotwords }
        if !settings.vocabularyID.isEmpty { parameters["vocabulary_id"] = settings.vocabularyID }
        if let hint = settings.language.streamHint { parameters["language_hints"] = [hint] }
        return json([
            "header": ["action": "run-task", "task_id": taskID, "streaming": "duplex"],
            "payload": [
                "task_group": "audio", "task": "asr", "function": "recognition",
                "model": model, "parameters": parameters, "input": [String: Any](),
            ],
        ])
    }

    static func finishTask(taskID: String) -> String {
        json([
            "header": ["action": "finish-task", "task_id": taskID, "streaming": "duplex"],
            "payload": ["input": [String: Any]()],
        ])
    }

    /// What a text frame from DashScope says.
    enum Event: Equatable {
        case started
        case sentence(id: Int, text: String, end: Bool, heartbeat: Bool)
        case finished
        case failed(code: String)
        case other
    }

    static func event(_ frame: String) -> Event {
        guard let body = (try? JSONSerialization.jsonObject(with: Data(frame.utf8))) as? [String: Any],
              let header = body["header"] as? [String: Any],
              let name = header["event"] as? String else { return .other }
        switch name {
        case "task-started":
            return .started
        case "task-finished":
            return .finished
        case "task-failed":
            return .failed(code: header["error_code"] as? String ?? "unknown")
        case "result-generated":
            let sentence = ((body["payload"] as? [String: Any])?["output"] as? [String: Any])?["sentence"] as? [String: Any]
            guard let sentence, let id = (sentence["sentence_id"] as? NSNumber)?.intValue,
                  let text = sentence["text"] as? String else { return .other }
            return .sentence(
                id: id,
                text: text,
                end: sentence["sentence_end"] as? Bool ?? false,
                heartbeat: sentence["heartbeat"] as? Bool ?? false
            )
        default:
            return .other
        }
    }

    /// `a` then `b`, with a space between them when a Latin word or number meets another.
    static func join(_ parts: [String]) -> String {
        var result = ""
        for part in parts where !part.isEmpty {
            if let last = result.last, last.isASCII, last.isLetter || last.isNumber || last.isPunctuation,
               let first = part.first, first.isASCII, first.isLetter || first.isNumber {
                result += " "
            }
            result += part
        }
        return result
    }

    private static func json(_ object: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}

/// The sentences of one task: those DashScope ended, by `sentence_id`, and the one still being
/// said.
nonisolated struct ForkDashScopeSentences: Equatable, Sendable {
    private var ended: [Int: String] = [:]
    private var current: (id: Int, text: String)?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.ended == rhs.ended && lhs.current?.id == rhs.current?.id && lhs.current?.text == rhs.current?.text
    }

    /// False for a heartbeat, which changes nothing.
    @discardableResult
    mutating func apply(id: Int, text: String, end: Bool, heartbeat: Bool) -> Bool {
        guard !heartbeat else { return false }
        if end {
            ended[id] = text
            if current?.id == id { current = nil }
        } else {
            current = (id, text)
        }
        return true
    }

    var settled: String {
        ForkDashScopeRequests.join(ended.sorted { $0.key < $1.key }.map(\.value))
    }

    var tentative: String { current?.text ?? "" }
}
