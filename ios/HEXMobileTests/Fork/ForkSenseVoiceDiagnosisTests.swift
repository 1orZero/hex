import XCTest
@testable import HEX

/// Labs › SenseVoice（中文） (fork): what the log keeps of a failed read or load, so a record
/// read off an iPhone says why (`ForkSenseVoice.failure`, `ErrorLink`, `Record.addCompute`).
final class ForkSenseVoiceDiagnosisTests: XCTestCase {
    private func error(_ domain: String, _ code: Int, _ description: String, under: NSError? = nil) -> NSError {
        var info: [String: Any] = [NSLocalizedDescriptionKey: description]
        if let under { info[NSUnderlyingErrorKey] = under }
        return NSError(domain: domain, code: code, userInfo: info)
    }

    @MainActor
    func testAReadErrorKeepsItsChainAndThePieceThatThrew() throws {
        let engine = error("com.apple.appleneuralengine", 8, "ANEProgramProcessRequestDirect() failed")
        let coreML = error("com.apple.CoreML", 0, "Unable to compute the prediction using ML Program.", under: engine)
        let failure = ForkSenseVoiceEngine.ReadFailure(piece: 2, pieces: 3, frames: 112, bucket: 128, language: "yue", underlying: coreML)

        let record = ForkSenseVoice.failure(failure, audio: 21.75, seconds: 0.42, memory: 1391)

        XCTAssertEqual(record.event, "fallback")
        XCTAssertEqual(record.detail, "error com.apple.CoreML 0")
        XCTAssertEqual(record.error, [
            ForkSenseVoice.ErrorLink(domain: "com.apple.CoreML", code: 0, description: "Unable to compute the prediction using ML Program."),
            ForkSenseVoice.ErrorLink(domain: "com.apple.appleneuralengine", code: 8, description: "ANEProgramProcessRequestDirect() failed"),
        ])
        XCTAssertEqual(record.piece, "2/3")
        XCTAssertEqual(record.frames, 112)
        XCTAssertEqual(record.bucket, 128)
        XCTAssertEqual(record.language, "yue")
        XCTAssertEqual(record.audio, 21.75)
        XCTAssertEqual(record.seconds, 0.42)
        XCTAssertEqual(record.memory, 1391)
        XCTAssertEqual(record.units, "cpuAndNeuralEngine")
        XCTAssertEqual(record.devices?.isEmpty, false)
        XCTAssertNotNil(record.neural)
        let version = ProcessInfo.processInfo.operatingSystemVersion
        XCTAssertEqual(record.os, "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)")
        XCTAssertEqual(ForkSenseVoiceRecentDictations.engine(record), "Apple · Error")
    }

    func testAnErrorOutsideAReadHasNoPiece() {
        let record = ForkSenseVoice.failure(error(NSCocoaErrorDomain, 260, "The file doesn't exist."), audio: nil, seconds: 0.01, memory: 40)
        XCTAssertEqual(record.detail, "error \(NSCocoaErrorDomain) 260")
        XCTAssertEqual(record.error?.count, 1)
        XCTAssertNil(record.piece)
        XCTAssertNil(record.bucket)
        XCTAssertNil(record.language)
    }

    func testTheChainFollowsMultipleUnderlyingErrorsAndStopsAtFiveCutDescriptions() {
        var chain = error("deepest", 7, String(repeating: "x", count: 1_000))
        for depth in (1 ... 6).reversed() {
            chain = error("level\(depth)", depth, String(repeating: "y", count: 1_000), under: chain)
        }
        let multiple = NSError(domain: "top", code: 1, userInfo: [NSLocalizedDescriptionKey: "top", NSMultipleUnderlyingErrorsKey: [chain]])

        let links = ForkSenseVoice.ErrorLink.chain(multiple)

        XCTAssertEqual(links.map(\.domain), ["top", "level1", "level2", "level3", "level4"])
        XCTAssertEqual(links.map(\.description.count), [3, 200, 200, 200, 200])
    }

    func testARecordWithoutAnErrorWritesNoNewKeysAndAnOldRecordStillReads() throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let json = try XCTUnwrap(String(data: encoder.encode(ForkSenseVoice.Record(event: "transcribed", detail: "SenseVoice-Small", audio: 4.9)), encoding: .utf8))
        for key in ["error", "piece", "frames", "bucket", "units", "devices", "neural", "os", "state"] {
            XCTAssertFalse(json.contains("\"\(key)\""), key)
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let old = #"[{"at":"2026-11-29T02:29:33Z","audio":21.75,"detail":"error com.apple.CoreML 0","event":"fallback","memory":1391,"process":"app"}]"#
        let records = try decoder.decode([ForkSenseVoice.Record].self, from: Data(old.utf8))
        XCTAssertEqual(records.first?.detail, "error com.apple.CoreML 0")
        XCTAssertNil(records.first?.error)
        XCTAssertNil(records.first?.state)
    }

    /// The longest log `Record.append` keeps, 50 errors with every field and the longest chain in
    /// three-byte characters, still fits the Labs card's `byteLimit`.
    @MainActor
    func testFiftyLongestErrorsStillFitTheCard() throws {
        var chain = error("com.apple.appleneuralengine", -1, String(repeating: "錯", count: 500))
        for depth in 1 ... 5 {
            chain = error("com.apple.CoreML", depth, String(repeating: "誤", count: 500), under: chain)
        }
        let failure = ForkSenseVoiceEngine.ReadFailure(piece: 10, pieces: 10, frames: 1_800, bucket: 1_800, language: "yue", underlying: chain)
        let records = (0 ..< ForkSenseVoice.Record.limit).map { _ in
            var record = ForkSenseVoice.failure(failure, audio: 119.99, seconds: 123.45, memory: 1_391)
            record.state = "background"
            return record
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(records)

        XCTAssertLessThanOrEqual(data.count, ForkSenseVoiceRecentDictations.byteLimit)
        XCTAssertEqual(ForkSenseVoiceRecentDictations.rows(data, now: .now).count, ForkSenseVoiceRecentDictations.limit)
    }

    func testTheAppReadsItsOwnState() async {
        let state = await ForkSenseVoice.applicationState()
        XCTAssertTrue(["active", "inactive", "background"].contains(state ?? "none"), state ?? "none")
    }
}
