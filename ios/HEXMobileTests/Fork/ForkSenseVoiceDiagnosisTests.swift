import XCTest
@testable import HEX

/// Labs › SenseVoice（中文） (fork): what the log keeps of a failed read or load, so a record
/// read off an iPhone says why (`ForkSenseVoice.failure`, `ErrorLink`, `Record.addCompute`), and
/// what `Record.write` keeps.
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
        XCTAssertEqual(record.backing, false)
        XCTAssertNil(record.retry)
        XCTAssertEqual(record.audio, 21.75)
        XCTAssertEqual(record.seconds, 0.42)
        XCTAssertEqual(record.memory, 1391)
        XCTAssertEqual(record.units, "cpuAndNeuralEngine")
        XCTAssertEqual(record.devices?.isEmpty, false)
        XCTAssertNotNil(record.neural)
        XCTAssertNotNil(record.neuralFootprint)
        XCTAssertNotNil(record.available)
        let version = ProcessInfo.processInfo.operatingSystemVersion
        XCTAssertEqual(record.os, "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)")
        XCTAssertEqual(ForkSenseVoiceRecentDictations.engine(record), "Apple · Error")
    }

    @MainActor
    func testAReadThatThrewIntoABackingSaysHowTheReadWithoutItWent() {
        let backed = error("com.apple.CoreML", 0, "Unable to compute the prediction using ML Program.")
        let failure = ForkSenseVoiceEngine.ReadFailure(
            piece: 1, pieces: 1, frames: 362, bucket: 512, language: nil, underlying: backed,
            backing: true, retry: error("com.apple.appleneuralengine", 3, "ANE refused")
        )

        let record = ForkSenseVoice.failure(failure, event: "live", audio: 21.75, seconds: 0.2, memory: 90)

        XCTAssertEqual(record.event, "live")
        XCTAssertEqual(record.detail, "error com.apple.CoreML 0")
        XCTAssertEqual(record.backing, true)
        XCTAssertEqual(record.retry, "failed com.apple.appleneuralengine 3")
        XCTAssertEqual(record.error?.map(\.domain), ["com.apple.CoreML"])
        XCTAssertEqual(ForkSenseVoiceRecentDictations.rows(try? JSONEncoder.log.encode([record]), now: .now), [])
    }

    func testAnErrorOutsideAReadHasNoPiece() {
        let record = ForkSenseVoice.failure(error(NSCocoaErrorDomain, 260, "The file doesn't exist."), audio: nil, seconds: 0.01, memory: 40)
        XCTAssertEqual(record.detail, "error \(NSCocoaErrorDomain) 260")
        XCTAssertEqual(record.error?.count, 1)
        XCTAssertNil(record.piece)
        XCTAssertNil(record.bucket)
        XCTAssertNil(record.backing)
        XCTAssertNil(record.language)
    }

    func testTheChainFollowsMultipleUnderlyingErrorsAndStopsAtFiveCutDescriptions() {
        let long = "start" + String(repeating: "y", count: 990) + "end"
        var chain = error("deepest", 7, long)
        for depth in (1 ... 6).reversed() {
            chain = error("level\(depth)", depth, long, under: chain)
        }
        let multiple = NSError(domain: "top", code: 1, userInfo: [NSLocalizedDescriptionKey: "top", NSMultipleUnderlyingErrorsKey: [chain]])

        let links = ForkSenseVoice.ErrorLink.chain(multiple)

        XCTAssertEqual(links.map(\.domain), ["top", "level1", "level2", "level3", "level4"])
        XCTAssertEqual(links.map(\.description.count), [3, 500, 500, 500, 500])
        XCTAssertTrue(links[1].description.hasPrefix("start"))
        XCTAssertTrue(links[1].description.hasSuffix(String(repeating: "y", count: 147) + "end"))
        XCTAssertTrue(links[1].description.contains("…"))
    }

    func testTheChainKeepsTheDebugDescriptionAndFailureReasonTheDescriptionLacks() {
        let both = NSError(domain: "com.apple.CoreML", code: 0, userInfo: [
            NSLocalizedDescriptionKey: "Unable to compute the prediction using ML Program.",
            NSDebugDescriptionErrorKey: "E5RT: Submit Async failed for ANE: 0x11",
            NSLocalizedFailureReasonErrorKey: "Neural Engine access denied in the background",
        ])
        let said = NSError(domain: "com.apple.CoreML", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "Model failed: out of memory",
            NSDebugDescriptionErrorKey: "out of memory",
            NSLocalizedFailureReasonErrorKey: "",
        ])

        XCTAssertEqual(ForkSenseVoice.ErrorLink.chain(both), [ForkSenseVoice.ErrorLink(
            domain: "com.apple.CoreML", code: 0, description: "Unable to compute the prediction using ML Program.",
            debug: "E5RT: Submit Async failed for ANE: 0x11", reason: "Neural Engine access denied in the background"
        )])
        XCTAssertEqual(ForkSenseVoice.ErrorLink.chain(said).first?.debug, nil)
        XCTAssertEqual(ForkSenseVoice.ErrorLink.chain(said).first?.reason, nil)
    }

    func testARecordWithoutAnErrorWritesNoNewKeysAndAnOldRecordStillReads() throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let json = try XCTUnwrap(String(data: encoder.encode(ForkSenseVoice.Record(event: "transcribed", detail: "SenseVoice-Small", audio: 4.9)), encoding: .utf8))
        for key in ["error", "piece", "frames", "bucket", "backing", "retry", "units", "devices", "neural", "neuralFootprint", "available", "os", "state"] {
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

    /// The longest log `Record.write` keeps, 50 errors with every field and the longest chain in
    /// three-byte characters, still fits the Labs card's `byteLimit`.
    @MainActor
    func testFiftyLongestErrorsStillFitTheCard() throws {
        func longest(_ domain: String, _ code: Int, under: NSError? = nil) -> NSError {
            var info: [String: Any] = [
                NSLocalizedDescriptionKey: String(repeating: "誤", count: 600),
                NSDebugDescriptionErrorKey: String(repeating: "錯", count: 600),
                NSLocalizedFailureReasonErrorKey: String(repeating: "訊", count: 600),
            ]
            if let under { info[NSUnderlyingErrorKey] = under }
            return NSError(domain: domain, code: code, userInfo: info)
        }
        var chain = longest("com.apple.appleneuralengine", -1)
        for depth in 1 ... 5 {
            chain = longest("com.apple.CoreML", depth, under: chain)
        }
        let failure = ForkSenseVoiceEngine.ReadFailure(
            piece: 10, pieces: 10, frames: 1_800, bucket: 1_800, language: "yue", underlying: chain,
            backing: true, retry: longest("com.apple.appleneuralengine", -2_147_483_648)
        )
        let records = (0 ..< ForkSenseVoice.Record.limit).map { _ in
            var record = ForkSenseVoice.failure(failure, audio: 119.99, seconds: 123.45, memory: 1_391)
            record.state = "background"
            return record
        }
        XCTAssertEqual(records[0].error?.count, ForkSenseVoice.ErrorLink.deepest)
        XCTAssertEqual(records[0].error?.first?.reason?.count, ForkSenseVoice.ErrorLink.longestText)
        let data = try JSONEncoder.log.encode(records)

        XCTAssertLessThanOrEqual(data.count, ForkSenseVoiceRecentDictations.byteLimit)
        XCTAssertEqual(ForkSenseVoiceRecentDictations.rows(data, now: .now).count, ForkSenseVoiceRecentDictations.limit)
    }

    /// The app and the keyboard write the log at once: no record is lost.
    func testRecordsWrittenAtOnceAreAllKept() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("qa-fork-sensevoice-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Library/fork-sensevoice.json")

        DispatchQueue.concurrentPerform(iterations: 40) { index in
            ForkSenseVoice.Record.write(ForkSenseVoice.Record(event: "transcribed", detail: "qa-\(index)"), to: url)
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let records = try decoder.decode([ForkSenseVoice.Record].self, from: Data(contentsOf: url))
        XCTAssertEqual(Set(records.map(\.detail)), Set((0 ..< 40).map { "qa-\($0)" }))
    }

    func testTheLogKeepsTheNewestFifty() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("qa-fork-sensevoice-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Library/fork-sensevoice.json")

        for index in 0 ..< 60 {
            ForkSenseVoice.Record.write(ForkSenseVoice.Record(event: "skipped", detail: "qa-\(index)"), to: url)
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let records = try decoder.decode([ForkSenseVoice.Record].self, from: Data(contentsOf: url))
        XCTAssertEqual(records.map(\.detail), (10 ..< 60).map { "qa-\($0)" })
    }

    func testTheAppReadsItsOwnState() async {
        let state = await ForkSenseVoice.applicationState()
        XCTAssertTrue(["active", "inactive", "background"].contains(state ?? "none"), state ?? "none")
    }
}

private extension JSONEncoder {
    /// As `ForkSenseVoice.Record.write` encodes the log.
    static var log: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
}
