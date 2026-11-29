import FluidAudio
import os
import XCTest
@testable import HEX

@MainActor
final class ForkSenseVoiceLifecycleTests: XCTestCase {
    func testLoadDuringDownload() async throws {
        let fixture = try fixture(omitVocabulary: true)
        let downloadStarted = expectation(description: "The vocabulary download started")
        let engineStarted = expectation(description: "The completed download prewarmed")
        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        let attempts = OSAllocatedUnfairLock(initialState: 0)
        let transfers = OSAllocatedUnfairLock(initialState: 0)
        let loader = ForkSenseVoiceLoader(buildEngine: { directory in
            attempts.withLock { $0 += 1 }
            engineStarted.fulfill()
            return try ForkSenseVoiceEngine(directory: directory)
        })
        let download = ForkSenseVoiceDownload(loader: loader, prewarm: Self.prewarm) { _ in
            let count = transfers.withLock { $0 += 1; return $0 }
            if count == 1 {
                downloadStarted.fulfill()
                for await _ in gate.stream {}
                try fixture.restoreVocabulary()
            }
        }

        let install = download.start(source: .labsAppear)
        await waitFor(downloadStarted)
        let admitted = await loader.isChangingFiles
        XCTAssertTrue(admitted)
        await assertNotLoaded(loader)
        XCTAssertEqual(attempts.withLock { $0 }, 0)
        let during = try records()
        XCTAssertFalse(during.contains { $0.event == "load-failed" })
        XCTAssertEqual(during.filter { $0.event == "download-started" }.map(\.detail), ["labs-appear missing=vocab.json"])

        gate.continuation.finish()
        await install.value
        await waitFor(engineStarted)
        let engine = try await loader.engine()
        XCTAssertTrue(ForkSenseVoice.isInstalled)
        XCTAssertEqual(attempts.withLock { $0 }, 1)
        try fixture.removeEncoderCopy()
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.encoderCopy.path))

        let after = try records().filter { $0.event == "downloaded" }.count
        XCTAssertEqual(after, 1)
        await download.start(source: .labsAppear).value
        await download.start(source: .toggleOn).value
        XCTAssertEqual(transfers.withLock { $0 }, 1)
        let events = try records()
        XCTAssertEqual(events.filter { $0.event == "download-started" }.count, 1)
        XCTAssertEqual(events.filter { $0.event == "downloaded" }.count, after)
        let ready = await loader.current()
        XCTAssertTrue(ready === engine)
    }

    func testRemoveWaitsForLoad() async throws {
        let fixture = try fixture()
        let loadStarted = expectation(description: "The first load reached the vocabulary gate")
        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        let attempts = OSAllocatedUnfairLock(initialState: 0)
        let vocabularyOpened = OSAllocatedUnfairLock(initialState: false)
        let loader = ForkSenseVoiceLoader(buildEngine: { directory in
            let count = attempts.withLock { $0 += 1; return $0 }
            if count == 1 {
                loadStarted.fulfill()
                for await _ in gate.stream {}
            }
            let engine = try ForkSenseVoiceEngine(directory: directory)
            vocabularyOpened.withLock { $0 = true }
            return engine
        })
        let download = ForkSenseVoiceDownload(loader: loader)

        let first = Task { try await loader.engine() }
        await waitFor(loadStarted)
        let removal = download.remove()
        XCTAssertFalse(ForkSenseVoice.isEnabled)
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !(await loader.isChangingFiles), ContinuousClock.now < deadline { await Task.yield() }
        let admitted = await loader.isChangingFiles
        XCTAssertTrue(admitted)
        let returned = expectation(description: "A load during removal returns without waiting")
        let second: Task<Void, Never>?
        if admitted {
            XCTAssertTrue(FileManager.default.isReadableFile(atPath: fixture.vocabulary.path))
            XCTAssertTrue(ForkSenseVoice.isInstalled)
            XCTAssertEqual(loader.loadState, .notLoaded)
            second = Task {
                await assertNotLoaded(loader)
                returned.fulfill()
            }
            await waitFor(returned)
            XCTAssertEqual(attempts.withLock { $0 }, 1)
        } else {
            second = nil
        }

        gate.continuation.finish()
        await removal.value
        await second?.value
        switch await first.result {
        case .failure(is ForkSenseVoiceLoader.NotLoaded): break
        default: XCTFail("The retired load must not hand out an engine or report a load failure")
        }
        XCTAssertTrue(vocabularyOpened.withLock { $0 })
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.directory.path))
        let events = try records()
        XCTAssertEqual(events.filter { $0.event == "removed" }.map(\.detail), ["explicit"])
        let ready = await loader.current()
        XCTAssertNil(ready)
        XCTAssertEqual(loader.loadState, .notLoaded)
    }

    func testLoadFailureRecovers() async throws {
        let fixture = try fixture()
        let tick = OSAllocatedUnfairLock(initialState: ContinuousClock.now)
        let attempts = OSAllocatedUnfairLock(initialState: 0)
        let retryStarted = expectation(description: "The retry began at the cooldown boundary")
        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        let loader = ForkSenseVoiceLoader(buildEngine: { directory in
            let count = attempts.withLock { $0 += 1; return $0 }
            if count == 1 { throw CocoaError(.fileReadNoSuchFile) }
            if count == 2 { retryStarted.fulfill() }
            for await _ in gate.stream {}
            return try ForkSenseVoiceEngine(directory: directory)
        }, now: { tick.withLock { $0 } })
        let installedTransfers = OSAllocatedUnfairLock(initialState: 0)
        let installed = ForkSenseVoiceDownload(loader: loader, prewarm: Self.prewarm) { _ in
            installedTransfers.withLock { $0 += 1 }
        }

        await assertCocoa260(loader)
        tick.withLock { $0 = $0.advanced(by: .seconds(29)) }
        XCTAssertEqual(loader.loadState, .failed)
        await installed.start(source: .labsAppear).value
        await assertCocoa260(loader)
        XCTAssertEqual(attempts.withLock { $0 }, 1)
        tick.withLock { $0 = $0.advanced(by: .seconds(1)) }
        XCTAssertEqual(loader.loadState, .notLoaded)
        XCTAssertEqual(attempts.withLock { $0 }, 1)
        XCTAssertEqual(ForkSenseVoice.fallbackReason(audio: 1, footprint: 0, available: 0, model: loader.loadState, loadsHere: true), "loading")
        await installed.start(source: .toggleOn).value
        await waitFor(retryStarted)
        do {
            let first = Task { try await loader.engine() }
            let second = Task { try await loader.engine() }
            gate.continuation.finish()
            let engines = try await (first.value, second.value)
            XCTAssertTrue(engines.0 === engines.1)
        }
        XCTAssertEqual(attempts.withLock { $0 }, 2)
        XCTAssertEqual(loader.loadState, .loaded)
        XCTAssertEqual(installedTransfers.withLock { $0 }, 0)
        XCTAssertFalse(try records().contains { $0.event == "download-started" || $0.event == "downloaded" })

        _ = await loader.release()
        try FileManager.default.removeItem(at: fixture.vocabulary)
        let repairTick = ContinuousClock.now
        let repairAttempts = OSAllocatedUnfairLock(initialState: 0)
        let repairTransfers = OSAllocatedUnfairLock(initialState: 0)
        let prewarmed = expectation(description: "A new installation prewarmed before cooldown expired")
        let repaired = ForkSenseVoiceLoader(buildEngine: { directory in
            let count = repairAttempts.withLock { $0 += 1; return $0 }
            if count == 1 { throw CocoaError(.fileReadNoSuchFile) }
            prewarmed.fulfill()
            return try ForkSenseVoiceEngine(directory: directory)
        }, now: { repairTick })
        let download = ForkSenseVoiceDownload(loader: repaired, prewarm: Self.prewarm) { _ in
            repairTransfers.withLock { $0 += 1 }
            try fixture.restoreVocabulary()
        }
        await assertCocoa260(repaired)
        XCTAssertEqual(repaired.loadState, .failed)
        await download.start(source: .toggleOn).value
        await waitFor(prewarmed)
        _ = try await repaired.engine()
        XCTAssertEqual(repairTransfers.withLock { $0 }, 1)
        XCTAssertEqual(repairAttempts.withLock { $0 }, 2)
        XCTAssertEqual(repaired.loadState, .loaded)
        let events = try records()
        XCTAssertEqual(events.filter { $0.event == "download-started" }.map(\.detail), ["toggle-on missing=vocab.json"])
        XCTAssertEqual(events.filter { $0.event == "downloaded" }.count, 1)
    }

    private static func prewarm(_ loader: ForkSenseVoiceLoader) {
        ForkSenseVoice.prewarm(loader: loader, language: "en-US", available: 0)
    }

    private func assertNotLoaded(_ loader: ForkSenseVoiceLoader, file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await loader.engine()
            XCTFail("A file change must reject a load", file: file, line: line)
        } catch is ForkSenseVoiceLoader.NotLoaded {
        } catch {
            XCTFail("Unexpected error code \((error as NSError).code)", file: file, line: line)
        }
    }

    private func assertCocoa260(_ loader: ForkSenseVoiceLoader, file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await loader.engine()
            XCTFail("Expected a missing file load error", file: file, line: line)
        } catch {
            let error = error as NSError
            XCTAssertEqual(error.domain, NSCocoaErrorDomain, file: file, line: line)
            XCTAssertEqual(error.code, 260, file: file, line: line)
        }
    }

    private func waitFor(_ event: XCTestExpectation, file: StaticString = #filePath, line: UInt = #line) async {
        let result = await XCTWaiter.fulfillment(of: [event], timeout: 10)
        XCTAssertEqual(result, .completed, event.expectationDescription, file: file, line: line)
    }

    private func records() throws -> [ForkSenseVoice.Record] {
        let url = try XCTUnwrap(ForkSenseVoice.Record.url)
        return try ForkSenseVoice.Record.writes.sync {
            guard FileManager.default.fileExists(atPath: url.path) else { return [] }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode([ForkSenseVoice.Record].self, from: Data(contentsOf: url))
        }
    }

    private func fixture(omitVocabulary: Bool = false) throws -> Fixture {
        guard let model = ProcessInfo.processInfo.environment["HEX_SENSEVOICE_MODEL"] else {
            throw XCTSkip("Set TEST_RUNNER_HEX_SENSEVOICE_MODEL")
        }
        let fixture = Fixture(source: URL(fileURLWithPath: model, isDirectory: true))
        let files = FileManager.default
        guard !files.fileExists(atPath: fixture.directory.path) else {
            throw XCTSkip("Use a clean QA simulator without an installed SenseVoice model")
        }
        let log = try XCTUnwrap(ForkSenseVoice.Record.url)
        try ForkSenseVoice.Record.writes.sync {
            if files.fileExists(atPath: log.path) { try files.removeItem(at: log) }
        }
        SpeechModelStore.prepareRoot()
        try files.createDirectory(at: fixture.directory, withIntermediateDirectories: false)
        let wasEnabled = ForkSenseVoice.isEnabled
        addTeardownBlock {
            ForkSenseVoice.isEnabled = wasEnabled
            if FileManager.default.fileExists(atPath: fixture.directory.path) {
                try FileManager.default.removeItem(at: fixture.directory)
            }
        }
        for name in [ModelNames.SenseVoice.preprocessorFile, ModelNames.SenseVoice.encoderInt8File] {
            try files.copyItem(at: fixture.source.appendingPathComponent(name), to: fixture.directory.appendingPathComponent(name))
        }
        if !omitVocabulary { try fixture.restoreVocabulary() }
        SpeechModelStore.markComplete(fixture.directory)
        ForkSenseVoice.isEnabled = true
        return fixture
    }

    private struct Fixture: Sendable {
        let source: URL
        let directory = ForkSenseVoice.directory

        var vocabulary: URL { directory.appendingPathComponent(ModelNames.SenseVoice.vocabularyFile) }
        var encoderCopy: URL { directory.appendingPathComponent("\(ModelNames.SenseVoice.encoderInt8)-256.mlmodelc") }

        func restoreVocabulary() throws {
            try FileManager.default.copyItem(at: source.appendingPathComponent(vocabulary.lastPathComponent), to: vocabulary)
        }

        func removeEncoderCopy() throws {
            if FileManager.default.fileExists(atPath: encoderCopy.path) {
                try FileManager.default.removeItem(at: encoderCopy)
            }
        }
    }
}
