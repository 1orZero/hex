import Foundation

/// Dropline dictate requests this process sent in the last `span`. Dropline allows 30 dictations
/// a minute per account, shared with the account's Dropline apps, so live drafts stop short of
/// it and a final text always has room. The count lives in memory, one per process.
nonisolated final class ForkDroplineRequestWindow: @unchecked Sendable {
    static let shared = ForkDroplineRequestWindow()
    static let span: TimeInterval = 60
    static let draftLimit = 25

    private let clock: any ForkDroplineClock
    private let draftLimit: Int
    private let lock = NSLock()
    private var sent: [Date] = []

    init(clock: any ForkDroplineClock = ForkDroplineSystemClock(), draftLimit: Int = ForkDroplineRequestWindow.draftLimit) {
        self.clock = clock
        self.draftLimit = draftLimit
    }

    /// A final text's request: it always goes, and it counts.
    func record() {
        lock.withLock {
            let now = prune()
            sent.append(now)
        }
    }

    /// Counts a live draft's request and returns true while fewer than `draftLimit` went out in
    /// the last `span`.
    func takeDraft() -> Bool {
        lock.withLock {
            let now = prune()
            guard sent.count < draftLimit else { return false }
            sent.append(now)
            return true
        }
    }

    /// Requests in the last `span`.
    var count: Int {
        lock.withLock {
            prune()
            return sent.count
        }
    }

    @discardableResult
    private func prune() -> Date {
        let now = clock.now()
        sent.removeAll { now.timeIntervalSince($0) >= Self.span }
        return now
    }
}
