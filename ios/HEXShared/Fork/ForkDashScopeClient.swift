import Foundation

/// Why a dictation didn't go through Qwen; `reason` is what Settings and the typing log show.
nonisolated enum ForkDashScopeFailure: Error, Equatable {
    case notConfigured
    case keyRefused(status: Int)
    case rateLimited
    case taskFailed(code: String)
    case http(status: Int)
    case timeout
    case network
    case invalidResponse
    case tooLong
    case encoding

    var reason: String {
        switch self {
        case .notConfigured: "找不到 API 金鑰"
        case .keyRefused(let status): "金鑰被拒（HTTP \(status)）"
        case .rateLimited: "請求太頻繁（HTTP 429）"
        case .taskFailed(let code): "DashScope 錯誤（\(code)）"
        case .http(let status): "HTTP \(status)"
        case .timeout: "逾時"
        case .network: "網路錯誤"
        case .invalidResponse: "回應格式錯誤"
        case .tooLong: "錄音超過上限"
        case .encoding: "編碼失敗"
        }
    }

    /// A whole-recording resend can't fix these: the key, the limit, the task or the length.
    var resendCannotHelp: Bool {
        switch self {
        case .keyRefused, .rateLimited, .taskFailed, .tooLong, .encoding, .notConfigured: true
        case .http, .timeout, .network, .invalidResponse: false
        }
    }

    static func httpStatus(_ status: Int, handshake: Bool) -> Self {
        switch status {
        case 401, 403: .keyRefused(status: status)
        case 429: .rateLimited
        default: handshake ? .network : .http(status: status)
        }
    }
}

/// What DashScope heard: `text` in Traditional Chinese, empty when it heard no speech.
nonisolated struct ForkDashScopeAnswer: Equatable, Sendable {
    let text: String
}

/// Runs `operation` for at most `limit`, else throws `.timeout`.
nonisolated func forkDashScope<T: Sendable>(
    within limit: Duration,
    clock: any ForkDroplineClock,
    _ operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try await clock.sleep(for: limit)
            throw ForkDashScopeFailure.timeout
        }
        defer { group.cancelAll() }
        guard let result = try await group.next() else { throw ForkDashScopeFailure.network }
        return result
    }
}

/// `GET /compatible-mode/v1/models`: 200 for a key DashScope accepts. It costs nothing.
nonisolated enum ForkDashScopeKeyCheck {
    static let timeout: Duration = .seconds(10)

    static func check(
        host: String,
        key: String,
        http: any ForkDroplineHTTP,
        clock: any ForkDroplineClock
    ) async throws {
        guard let url = URL(string: "https://\(host)/compatible-mode/v1/models") else {
            throw ForkDashScopeSetupError.invalidHost
        }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let status: Int
        let checked = request
        do {
            status = try await forkDashScope(within: timeout, clock: clock) { try await http.send(checked).1.statusCode }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ForkDashScopeSetupError.unavailable
        }
        switch status {
        case 200: return
        case 401, 403: throw ForkDashScopeSetupError.invalidKey
        default: throw ForkDashScopeSetupError.unavailable
        }
    }
}

/// One WebSocket to DashScope. Frames are text; a failed connection throws the
/// `ForkDashScopeFailure` it means.
nonisolated protocol ForkDashScopeSocket: Sendable {
    func send(text: String) async throws
    func send(binary: Data) async throws
    func receive() async throws -> String
    func close()
}

nonisolated protocol ForkDashScopeConnecting: Sendable {
    func connect(host: String, key: String) throws -> any ForkDashScopeSocket
}

nonisolated struct ForkDashScopeURLSessionConnector: ForkDashScopeConnecting {
    func connect(host: String, key: String) throws -> any ForkDashScopeSocket {
        guard let url = URL(string: "wss://\(host)/api-ws/v1/inference") else { throw ForkDashScopeFailure.notConfigured }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        return ForkDashScopeURLSocket(request: request)
    }
}

/// An ephemeral session, so the key reaches no disk cache. A refused handshake only shows as a
/// failed read or write; the task's response says why.
nonisolated final class ForkDashScopeURLSocket: ForkDashScopeSocket, @unchecked Sendable {
    private static let session = URLSession(configuration: .ephemeral)
    private let task: URLSessionWebSocketTask

    init(request: URLRequest) {
        task = Self.session.webSocketTask(with: request)
        task.resume()
    }

    func send(text: String) async throws {
        do { try await task.send(.string(text)) } catch { throw mapped(error) }
    }

    func send(binary: Data) async throws {
        do { try await task.send(.data(binary)) } catch { throw mapped(error) }
    }

    func receive() async throws -> String {
        while true {
            let message: URLSessionWebSocketTask.Message
            do { message = try await task.receive() } catch { throw mapped(error) }
            if case .string(let text) = message { return text }
        }
    }

    func close() {
        task.cancel(with: .normalClosure, reason: nil)
    }

    private func mapped(_ error: Error) -> Error {
        if error is CancellationError { return error }
        if let status = (task.response as? HTTPURLResponse)?.statusCode {
            return ForkDashScopeFailure.httpStatus(status, handshake: true)
        }
        return ForkDashScopeFailure.network
    }
}

/// One run-task: audio goes in through `send` and `finish` (in order, from any thread),
/// the sentences DashScope hears come out of `updates`, and `result` is the final text once
/// it says the task finished. A task that fails, or isn't started within `startTimeout`,
/// fails `result` and ends `updates`.
actor ForkDashScopeRun {
    static let startTimeout: Duration = .seconds(10)

    private enum Command: Sendable {
        case audio(Data)
        case finish
    }

    nonisolated let updates: AsyncStream<LiveTranscript>
    private nonisolated let commands: AsyncStream<Command>.Continuation
    private let commandStream: AsyncStream<Command>
    private let updateSink: AsyncStream<LiveTranscript>.Continuation
    private let socket: any ForkDashScopeSocket
    private let clock: any ForkDroplineClock
    private let taskID = UUID().uuidString.lowercased()
    private let runTask: @Sendable (String) -> String
    private var sentences = ForkDashScopeSentences()
    private var started = false
    private var outcome: Result<ForkDashScopeAnswer, any Error>?
    private var waiters: [UUID: CheckedContinuation<ForkDashScopeAnswer, Error>] = [:]
    private var startWaiters: [CheckedContinuation<Bool, Never>] = []
    private var tasks: [Task<Void, Never>] = []

    /// `runTask` makes the run-task frame from this task's id.
    init(socket: any ForkDashScopeSocket, clock: any ForkDroplineClock, runTask: @escaping @Sendable (String) -> String) {
        self.socket = socket
        self.clock = clock
        self.runTask = runTask
        (commandStream, commands) = AsyncStream.makeStream(bufferingPolicy: .unbounded)
        (updates, updateSink) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    nonisolated func send(_ audio: Data) {
        commands.yield(.audio(audio))
    }

    /// Asks DashScope to end the task, once the audio before it has gone.
    nonisolated func finish() {
        commands.yield(.finish)
    }

    func start() {
        guard tasks.isEmpty else { return }
        let socket = socket
        tasks = [
            Task { await self.receiveLoop(socket) },
            Task { await self.sendLoop(socket) },
            Task {
                try? await self.clock.sleep(for: Self.startTimeout)
                await self.timeOutIfNotStarted()
            },
        ]
    }

    /// The final text: the sentences DashScope ended, in order, in Traditional Chinese.
    func result() async throws -> ForkDashScopeAnswer {
        if let outcome { return try outcome.get() }
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if let outcome {
                    continuation.resume(with: outcome)
                } else if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    waiters[id] = continuation
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    /// Ends the run without a result, for a caller that no longer wants it.
    func cancel() {
        finish(.failure(CancellationError()))
    }

    private func cancelWaiter(_ id: UUID) {
        waiters.removeValue(forKey: id)?.resume(throwing: CancellationError())
    }

    private func timeOutIfNotStarted() {
        if !started { complete(.failure(.timeout)) }
    }

    private func sendLoop(_ socket: any ForkDashScopeSocket) async {
        do {
            try await socket.send(text: runTask(taskID))
            guard await waitForStart() else { return }
            for await command in commandStream {
                switch command {
                case .audio(let data):
                    try await socket.send(binary: data)
                case .finish:
                    try await socket.send(text: ForkDashScopeRequests.finishTask(taskID: taskID))
                }
            }
        } catch {
            complete(.failure(error as? ForkDashScopeFailure ?? .network))
        }
    }

    private func waitForStart() async -> Bool {
        if started { return true }
        if outcome != nil { return false }
        return await withCheckedContinuation { startWaiters.append($0) }
    }

    private func receiveLoop(_ socket: any ForkDashScopeSocket) async {
        do {
            while outcome == nil {
                handle(ForkDashScopeRequests.event(try await socket.receive()))
            }
        } catch {
            complete(.failure(error as? ForkDashScopeFailure ?? .network))
        }
    }

    private func handle(_ event: ForkDashScopeRequests.Event) {
        switch event {
        case .started:
            started = true
            startWaiters.forEach { $0.resume(returning: true) }
            startWaiters = []
        case .sentence(let id, let text, let end, let heartbeat):
            guard sentences.apply(id: id, text: text, end: end, heartbeat: heartbeat) else { return }
            updateSink.yield(LiveTranscript(
                settled: ForkDroplineClient.traditionalChinese(sentences.settled),
                tentative: ForkDroplineClient.traditionalChinese(sentences.tentative)
            ))
        case .finished:
            complete(.success(ForkDashScopeAnswer(text: ForkDroplineClient.traditionalChinese(sentences.settled))))
        case .failed(let code):
            complete(.failure(.taskFailed(code: code)))
        case .other:
            break
        }
    }

    private func complete(_ result: Result<ForkDashScopeAnswer, ForkDashScopeFailure>) {
        finish(result.mapError { $0 })
    }

    private func finish(_ result: Result<ForkDashScopeAnswer, any Error>) {
        guard outcome == nil else { return }
        outcome = result
        updateSink.finish()
        commands.finish()
        startWaiters.forEach { $0.resume(returning: false) }
        startWaiters = []
        let waiting = waiters
        waiters = [:]
        waiting.values.forEach { $0.resume(with: result) }
        tasks.forEach { $0.cancel() }
        socket.close()
    }
}
