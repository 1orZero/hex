// The fork's DashScope WebSocket (FORK.md, "Qwen (DashScope)"): one
// URLSessionWebSocketTask per streaming dictation, driven from Rust threads.
// The session is ephemeral, so the key never reaches a disk cache. Error
// descriptions never leave this file: they can carry the URL.
import Foundation

/// Failed with no reason to give: the connection broke or never opened.
private let brokenConnection: Int32 = -1
/// Nothing happened within the wait; the connection is still usable.
private let waitElapsed: Int32 = -2

private final class SendResult: @unchecked Sendable {
    var code: Int32 = 0
}

private final class Socket: @unchecked Sendable {
    private static let session = URLSession(configuration: .ephemeral)

    private let task: URLSessionWebSocketTask
    private let inbox = NSCondition()
    private var messages: [String] = []
    private var failure: Int32?

    init(url: URL, key: String) {
        var request = URLRequest(url: url)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        task = Socket.session.webSocketTask(with: request)
        task.resume()
        listen()
    }

    /// A rejected handshake answers with its HTTP status; anything else is a broken connection.
    private func failureCode() -> Int32 {
        if let status = (task.response as? HTTPURLResponse)?.statusCode, status >= 400 {
            return Int32(status)
        }
        return brokenConnection
    }

    private func listen() {
        task.receive { [self] result in
            switch result {
            case .success(let message):
                if case .string(let text) = message {
                    inbox.lock()
                    messages.append(text)
                    inbox.broadcast()
                    inbox.unlock()
                }
                listen()
            case .failure:
                inbox.lock()
                failure = failureCode()
                inbox.broadcast()
                inbox.unlock()
            }
        }
    }

    func send(_ message: URLSessionWebSocketTask.Message, timeoutMs: UInt32) -> Int32 {
        let done = DispatchSemaphore(value: 0)
        let result = SendResult()
        task.send(message) { [self] error in
            if error != nil { result.code = failureCode() }
            done.signal()
        }
        guard done.wait(timeout: .now() + .milliseconds(Int(timeoutMs))) == .success else { return waitElapsed }
        return result.code
    }

    /// The next text frame; queued frames are delivered before a failure.
    func receive(timeoutMs: UInt32, status: UnsafeMutablePointer<Int32>) -> String? {
        let deadline = Date(timeIntervalSinceNow: Double(timeoutMs) / 1000)
        inbox.lock()
        defer { inbox.unlock() }
        while messages.isEmpty && failure == nil {
            if !inbox.wait(until: deadline) {
                status.pointee = waitElapsed
                return nil
            }
        }
        if !messages.isEmpty {
            status.pointee = 0
            return messages.removeFirst()
        }
        status.pointee = failure ?? brokenConnection
        return nil
    }

    func close() {
        task.cancel(with: .normalClosure, reason: nil)
    }
}

@_cdecl("hex_fork_dashscope_socket_open")
public func hexForkDashScopeSocketOpen(
    _ url: UnsafePointer<CChar>,
    _ key: UnsafePointer<CChar>
) -> UnsafeMutableRawPointer {
    let address = URL(string: String(cString: url)) ?? URL(string: "wss://invalid.invalid")!
    return Unmanaged.passRetained(Socket(url: address, key: String(cString: key))).toOpaque()
}

/// 0 when sent, an HTTP status or -1 when the connection failed, -2 when it took too long.
@_cdecl("hex_fork_dashscope_socket_send")
public func hexForkDashScopeSocketSend(
    _ socket: UnsafeMutableRawPointer,
    _ bytes: UnsafePointer<UInt8>,
    _ count: Int,
    _ binary: Bool,
    _ timeoutMs: UInt32
) -> Int32 {
    let socket = Unmanaged<Socket>.fromOpaque(socket).takeUnretainedValue()
    let message: URLSessionWebSocketTask.Message = binary
        ? .data(Data(bytes: bytes, count: count))
        : .string(String(decoding: UnsafeBufferPointer(start: bytes, count: count), as: UTF8.self))
    return socket.send(message, timeoutMs: timeoutMs)
}

/// The next text frame (free it with `hex_fork_dashscope_socket_free`), or nil
/// with `status`: -2 when none came in time, otherwise why the connection failed.
@_cdecl("hex_fork_dashscope_socket_receive")
public func hexForkDashScopeSocketReceive(
    _ socket: UnsafeMutableRawPointer,
    _ timeoutMs: UInt32,
    _ status: UnsafeMutablePointer<Int32>
) -> UnsafeMutablePointer<CChar>? {
    let socket = Unmanaged<Socket>.fromOpaque(socket).takeUnretainedValue()
    guard let text = socket.receive(timeoutMs: timeoutMs, status: status) else { return nil }
    return strdup(text)
}

@_cdecl("hex_fork_dashscope_socket_close")
public func hexForkDashScopeSocketClose(_ socket: UnsafeMutableRawPointer) {
    let unmanaged = Unmanaged<Socket>.fromOpaque(socket)
    unmanaged.takeUnretainedValue().close()
    unmanaged.release()
}

@_cdecl("hex_fork_dashscope_socket_free")
public func hexForkDashScopeSocketFree(_ text: UnsafeMutablePointer<CChar>?) {
    free(text)
}
