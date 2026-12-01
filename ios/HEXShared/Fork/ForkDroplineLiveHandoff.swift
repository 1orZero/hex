import AVFAudio
import Foundation

/// The live text a recording showed last, parked when its live words stop, for the final text
/// of the same recording to fall back on when Dropline's final request fails.
nonisolated final class ForkDroplineLiveHandoff: @unchecked Sendable {
    struct Parked: Equatable {
        let text: String
        /// Seconds of the recording, as captured (before pauses are shortened), its request held.
        let coveredSeconds: Double
        let recording: ForkDashScopeRecordingID
        let at: ContinuousClock.Instant
    }

    static let shared = ForkDroplineLiveHandoff()
    /// A parked text older than this belongs to another recording.
    static let maxAge: Duration = .seconds(5)
    /// The most audio the live text may miss at the end of the recording and still stand in.
    static let coverageSlack: Double = 2

    private let lock = NSLock()
    private var parked: Parked?

    /// Replaces whatever was parked.
    func park(_ new: Parked) {
        lock.withLock { parked = new }
    }

    func clear() {
        lock.withLock { parked = nil }
    }

    /// Empties the slot and returns what it held only when that text belongs to the recording
    /// at `url` (same `ForkDashScopeRecordingID(fileAt:)`), was parked within `maxAge` of `now`,
    /// and covers the file's length to within `coverageSlack`.
    func take(for url: URL, now: ContinuousClock.Instant = .now) -> Parked? {
        guard let taken = lock.withLock({ () -> Parked? in
            defer { parked = nil }
            return parked
        }) else { return nil }
        guard taken.at.duration(to: now) <= Self.maxAge,
              ForkDashScopeRecordingID(fileAt: url) == taken.recording,
              let file = try? AVAudioFile(forReading: url) else { return nil }
        let length = Double(file.length) / file.fileFormat.sampleRate
        guard length - taken.coveredSeconds <= Self.coverageSlack else { return nil }
        return taken
    }
}

extension ForkDroplineFailure {
    /// Whether a failed final text may fall back on the live text of the same recording.
    /// `notConfigured` may not: without a bearer no live request went out.
    var liveTextCanStandIn: Bool {
        switch self {
        case .timeout, .network, .http, .unauthorized, .tokenEndpoint, .invalidResponse, .encoding, .tooLong: true
        case .notConfigured: false
        }
    }
}
