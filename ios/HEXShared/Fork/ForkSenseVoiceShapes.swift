import Foundation

/// The encoder SenseVoice loads (fork): a copy of FluidAudio's that declares only the input lengths
/// Hex reads. FluidAudio's declares five, 128 to 1800 frames (108 s), and Core ML compiles every one
/// for the Neural Engine on a build's first load, since an app update clears its cache: 86–102 s on
/// a Mac, 112 s at background priority. SenseVoice reads at most 15 s (251 frames) at a time
/// (`ForkSenseVoiceEngine.read`), so the copy keeps 128 and 256 frames: 23–25 s on a Mac, 31 s at
/// background priority, and 84 MB less Neural Engine memory once it has read. The copy is made once
/// beside the downloaded encoder, its weights an APFS clone; an encoder whose files aren't the ones
/// expected here is loaded as it is. The copy's description still lists the five lengths, and Core ML
/// raises an Objective-C exception for an input of a length it removed, so nothing longer than
/// `buckets.last` may reach it.
nonisolated enum ForkSenseVoiceShapes {
    /// The input lengths the copy declares, in frames.
    static let buckets = [128, 256]
    /// The lengths FluidAudio's encoder declares besides `buckets`.
    static let removed = [512, 1024, 1800]

    /// `original`'s copy (`SenseVoiceSmall_int8-256.mlmodelc` beside it), made now if it isn't there,
    /// or `original` when its files aren't FluidAudio's or the copy can't be made.
    static func encoder(_ original: URL) -> URL {
        let files = FileManager.default
        let copy = original.deletingLastPathComponent().appendingPathComponent(original.deletingPathExtension().lastPathComponent + "-256.mlmodelc", isDirectory: true)
        if files.fileExists(atPath: copy.path) { return copy }
        guard let program = (try? String(contentsOf: original.appendingPathComponent("model.mil"), encoding: .utf8)).flatMap(Self.patchedProgram),
              let description = (try? Data(contentsOf: original.appendingPathComponent("coremldata.bin"))).flatMap(Self.patchedDescription),
              let staging = try? files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: original, create: true) else { return original }
        defer { try? files.removeItem(at: staging) }
        let staged = staging.appendingPathComponent(copy.lastPathComponent, isDirectory: true)
        do {
            try files.copyItem(at: original, to: staged)
            try Data(program.utf8).write(to: staged.appendingPathComponent("model.mil"))
            try description.write(to: staged.appendingPathComponent("coremldata.bin"))
            try files.moveItem(at: staged, to: copy)
            return copy
        } catch {
            return files.fileExists(atPath: copy.path) ? copy : original
        }
    }

    /// The encoder's `model.mil` without the `removed` lengths, its default length 256 frames; nil
    /// when it doesn't declare FluidAudio's five with 1800 as the default.
    static func patchedProgram(_ program: String) -> String? {
        var program = program
        for frames in removed {
            let entry = "{\"language_1_1_1_1_1_speech_1_1_1_\(frames)_560_speech_lengths_1_1_1_1_1_textnorm_1_1_1_1_1_\", {{\"language\", [1]}, {\"speech\", [1, \(frames), 560]}, {\"speech_lengths\", [1]}, {\"textnorm\", [1]}}}"
            guard let range = program.range(of: ", " + entry) ?? program.range(of: entry + ", ") else { return nil }
            program.removeSubrange(range)
        }
        guard let range = program.range(of: "(\"DefaultShapes\", {{\"speech\", [1, 1800, 560]}})") else { return nil }
        program.replaceSubrange(range, with: "(\"DefaultShapes\", {{\"speech\", [1, 256, 560]}})")
        return program
    }

    /// The encoder's `coremldata.bin` with its default `speech` shape [1, 1800, 560] made [1, 256, 560]
    /// (the first of its two encodings; the second is one of the five lengths it lists), in as many
    /// bytes; nil without the two.
    static func patchedDescription(_ description: Data) -> Data? {
        let longest = Data([0x0A, 0x05, 0x01, 0x88, 0x0E, 0xB0, 0x04])
        guard let first = description.range(of: longest),
              description.range(of: longest, in: first.upperBound..<description.endIndex) != nil else { return nil }
        var description = description
        description.replaceSubrange(first, with: [0x0A, 0x05, 0x01, 0x80, 0x02, 0xB0, 0x04])
        return description
    }
}
