import XCTest
@testable import HEX

/// Labs › SenseVoice（中文） (fork): the copy of the encoder that declares only the input lengths
/// Hex reads (`ForkSenseVoiceShapes`), so its first load on a new build compiles two, not five.
final class ForkSenseVoiceShapesTests: XCTestCase {
    /// The line of FluidAudio's `SenseVoiceSmall_int8.mlmodelc/model.mil` (and the fp16 one's) that
    /// declares the encoder's input lengths.
    private let declared = #"[FlexibleShapeInformation = tuple<tuple<tensor<string, []>, dict<tensor<string, []>, tensor<int32, [?]>>>, tuple<tensor<string, []>, dict<tensor<string, []>, dict<tensor<string, []>, tensor<int32, [?]>>>>>((("DefaultShapes", {{"speech", [1, 1800, 560]}}), ("EnumeratedShapes", {{"language_1_1_1_1_1_speech_1_1_1_1024_560_speech_lengths_1_1_1_1_1_textnorm_1_1_1_1_1_", {{"language", [1]}, {"speech", [1, 1024, 560]}, {"speech_lengths", [1]}, {"textnorm", [1]}}}, {"language_1_1_1_1_1_speech_1_1_1_128_560_speech_lengths_1_1_1_1_1_textnorm_1_1_1_1_1_", {{"language", [1]}, {"speech", [1, 128, 560]}, {"speech_lengths", [1]}, {"textnorm", [1]}}}, {"language_1_1_1_1_1_speech_1_1_1_1800_560_speech_lengths_1_1_1_1_1_textnorm_1_1_1_1_1_", {{"language", [1]}, {"speech", [1, 1800, 560]}, {"speech_lengths", [1]}, {"textnorm", [1]}}}, {"language_1_1_1_1_1_speech_1_1_1_256_560_speech_lengths_1_1_1_1_1_textnorm_1_1_1_1_1_", {{"language", [1]}, {"speech", [1, 256, 560]}, {"speech_lengths", [1]}, {"textnorm", [1]}}}, {"language_1_1_1_1_1_speech_1_1_1_512_560_speech_lengths_1_1_1_1_1_textnorm_1_1_1_1_1_", {{"language", [1]}, {"speech", [1, 512, 560]}, {"speech_lengths", [1]}, {"textnorm", [1]}}}})))] {"#
    private let longest: [UInt8] = [0x0A, 0x05, 0x01, 0x88, 0x0E, 0xB0, 0x04]

    func testTheCopyDeclaresOnly128And256FramesWith256AsTheDefault() throws {
        let program = "program(1.0)\n{\n    func main<ios17>(tensor<fp32, [1, ?, 560]> speech) \(declared)\n    }\n}\n"

        let patched = try XCTUnwrap(ForkSenseVoiceShapes.patchedProgram(program))

        XCTAssertEqual(patched, "program(1.0)\n{\n    func main<ios17>(tensor<fp32, [1, ?, 560]> speech) " + #"[FlexibleShapeInformation = tuple<tuple<tensor<string, []>, dict<tensor<string, []>, tensor<int32, [?]>>>, tuple<tensor<string, []>, dict<tensor<string, []>, dict<tensor<string, []>, tensor<int32, [?]>>>>>((("DefaultShapes", {{"speech", [1, 256, 560]}}), ("EnumeratedShapes", {{"language_1_1_1_1_1_speech_1_1_1_128_560_speech_lengths_1_1_1_1_1_textnorm_1_1_1_1_1_", {{"language", [1]}, {"speech", [1, 128, 560]}, {"speech_lengths", [1]}, {"textnorm", [1]}}}, {"language_1_1_1_1_1_speech_1_1_1_256_560_speech_lengths_1_1_1_1_1_textnorm_1_1_1_1_1_", {{"language", [1]}, {"speech", [1, 256, 560]}, {"speech_lengths", [1]}, {"textnorm", [1]}}}})))] {"# + "\n    }\n}\n")
        XCTAssertNil(ForkSenseVoiceShapes.patchedProgram(patched), "a copy isn't patched again")
    }

    func testTheDescriptionsDefaultShapeBecomes256FramesInAsManyBytes() throws {
        let description = Data([0xF6, 0x01] + longest + [0x10, 0x41] + longest + [0x12, 0x00])

        let patched = try XCTUnwrap(ForkSenseVoiceShapes.patchedDescription(description))

        XCTAssertEqual(patched, Data([0xF6, 0x01, 0x0A, 0x05, 0x01, 0x80, 0x02, 0xB0, 0x04, 0x10, 0x41] + longest + [0x12, 0x00]))
        XCTAssertNil(ForkSenseVoiceShapes.patchedDescription(patched))
    }

    func testTheCopyIsMadeOnceBesideTheEncoderWhichStaysAsItWas() throws {
        let folder = try temporaryFolder()
        let original = try encoder(in: folder, program: "{\n\(declared)\n}\n")

        let copy = ForkSenseVoiceShapes.encoder(original)

        XCTAssertEqual(copy.lastPathComponent, "SenseVoiceSmall_int8-256.mlmodelc")
        XCTAssertEqual(copy.deletingLastPathComponent().standardizedFileURL, folder.standardizedFileURL)
        XCTAssertEqual(try String(contentsOf: copy.appendingPathComponent("model.mil"), encoding: .utf8), "{\n" + #"[FlexibleShapeInformation = tuple<tuple<tensor<string, []>, dict<tensor<string, []>, tensor<int32, [?]>>>, tuple<tensor<string, []>, dict<tensor<string, []>, dict<tensor<string, []>, tensor<int32, [?]>>>>>((("DefaultShapes", {{"speech", [1, 256, 560]}}), ("EnumeratedShapes", {{"language_1_1_1_1_1_speech_1_1_1_128_560_speech_lengths_1_1_1_1_1_textnorm_1_1_1_1_1_", {{"language", [1]}, {"speech", [1, 128, 560]}, {"speech_lengths", [1]}, {"textnorm", [1]}}}, {"language_1_1_1_1_1_speech_1_1_1_256_560_speech_lengths_1_1_1_1_1_textnorm_1_1_1_1_1_", {{"language", [1]}, {"speech", [1, 256, 560]}, {"speech_lengths", [1]}, {"textnorm", [1]}}}})))] {"# + "\n}\n")
        XCTAssertEqual(try Data(contentsOf: copy.appendingPathComponent("coremldata.bin")).prefix(5), Data([0xF6, 0x0A, 0x05, 0x01, 0x80]))
        XCTAssertEqual(try Data(contentsOf: copy.appendingPathComponent("weights/weight.bin")), Data("qa-weights".utf8))
        XCTAssertEqual(try String(contentsOf: original.appendingPathComponent("model.mil"), encoding: .utf8), "{\n\(declared)\n}\n")

        try Data("qa-kept".utf8).write(to: copy.appendingPathComponent("model.mil"))
        XCTAssertEqual(ForkSenseVoiceShapes.encoder(original), copy)
        XCTAssertEqual(try String(contentsOf: copy.appendingPathComponent("model.mil"), encoding: .utf8), "qa-kept")
    }

    func testAnEncoderThatIsntFluidAudiosIsLoadedAsItIs() throws {
        let folder = try temporaryFolder()
        let original = try encoder(in: folder, program: "{\n    func main<ios17>(tensor<fp32, [1, 256, 560]> speech) {\n}\n")

        XCTAssertEqual(ForkSenseVoiceShapes.encoder(original), original)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("SenseVoiceSmall_int8-256.mlmodelc").path))
    }

    /// The longest piece SenseVoice reads at once fits the longest length the copy declares.
    func testFifteenSecondsFitTheLongestLength() {
        let samples = [Float](repeating: 0, count: Int(ForkSenseVoiceSegments.longestPiece) * ForkSenseVoiceSegments.sampleRate)
        XCTAssertLessThanOrEqual(ForkSenseVoiceFeatures.rows(samples).count, ForkSenseVoiceShapes.buckets.last ?? 0)
    }

    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("qa-shapes-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    private func encoder(in folder: URL, program: String) throws -> URL {
        let encoder = folder.appendingPathComponent("SenseVoiceSmall_int8.mlmodelc", isDirectory: true)
        try FileManager.default.createDirectory(at: encoder.appendingPathComponent("weights"), withIntermediateDirectories: true)
        try Data(program.utf8).write(to: encoder.appendingPathComponent("model.mil"))
        try Data([0xF6] + longest + [0x10] + longest).write(to: encoder.appendingPathComponent("coremldata.bin"))
        try Data("qa-weights".utf8).write(to: encoder.appendingPathComponent("weights/weight.bin"))
        return encoder
    }
}
