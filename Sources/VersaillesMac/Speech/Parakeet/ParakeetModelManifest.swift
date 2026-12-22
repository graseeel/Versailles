import CryptoKit
import Foundation
import VersaillesCore

struct ParakeetModelFile: Hashable, Sendable, Codable {
    let path: String
    let size: Int64
    let sha256: String
}

/// Immutable file manifest for the published Ultra revision.
public enum ParakeetModelManifest {
    public static let repository = "FluidInference/parakeet-ultra-coreml"
    public static let revision = "5656a47892b4a1f6fa2d4234d1f08abc4900a23a"
    public static let modelName = "parakeet-ultra-coreml"
    static let files: [ParakeetModelFile] = [
        .init(path: "Decoder.mlmodelc/analytics/coremldata.bin", size: 243, sha256: "fe92b6cfaa012abd5248c0bc877832f19807015abffc60d87b8ccc8ccb48b3b5"),
        .init(path: "Decoder.mlmodelc/coremldata.bin", size: 560, sha256: "3b06e66768f0df7e21795f50e2b29300e33eeb1a2579dc42c695279c2d308497"),
        .init(path: "Decoder.mlmodelc/model.mil", size: 13110, sha256: "956f600207f88396017ca5c96cfa3acd5bfee60835a5b44b762e033a8fb28955"),
        .init(path: "Decoder.mlmodelc/weights/weight.bin", size: 23604992, sha256: "02a0d219f281b9665bc10c8768649403b2eebbbf4b44c627041d948e0de11bb4"),
        .init(path: "Encoder.mlmodelc/coremldata.bin", size: 514, sha256: "397a84a4062f563cbc5f56077c674f09a61d85be5090f61d2f1932afb92ac0fe"),
        .init(path: "Encoder.mlmodelc/model.mil", size: 1002653, sha256: "f5d601568a4171d99a314c0fe3f6bc67715da2623732a3fb566e050ea83e5848"),
        .init(path: "Encoder.mlmodelc/weights/weight.bin", size: 594211328, sha256: "315ba01f33cadbf601d43ac7f5c86208b7aa75fdaa34705c9869d5abe3521c9b"),
        .init(path: "Encoder.mlmodelc/analytics/coremldata.bin", size: 243, sha256: "d87101d824d6723cf95304da33755c3c60e762663b9ef2b0c4bd0aa166a09a0d"),
        .init(path: "JointDecisionv3.mlmodelc/analytics/coremldata.bin", size: 243, sha256: "68d38ca646aebafa7a9329e2efda50f5767c49e89fdb5f77f212072bb66f97c4"),
        .init(path: "JointDecisionv3.mlmodelc/coremldata.bin", size: 592, sha256: "5e3af5a4ce686f6c237cadbd9284e10d333bc0e1546633cd0e430e6194044bc4"),
        .init(path: "JointDecisionv3.mlmodelc/model.mil", size: 11777, sha256: "791b3c3cf3eb2079c84623fc880f6bba008d1366e5f8b03e9a8ed8bd4d7194a0"),
        .init(path: "JointDecisionv3.mlmodelc/weights/weight.bin", size: 12642764, sha256: "3f310b85b82341c53ec383025ab094a4e462ee1c592e1ad7c6bfe39cff66ca25"),
        .init(path: "Preprocessor.mlmodelc/coremldata.bin", size: 486, sha256: "dbde3f2300842c1fd51ef3ff948a0bcffe65ffd2dca10707f2509f32c1d65b1d"),
        .init(path: "Preprocessor.mlmodelc/metadata.json", size: 2841, sha256: "2a98699e22d279dd37fa1d238aeb1c6db1df0d6fad687775324157689d8f3acf"),
        .init(path: "Preprocessor.mlmodelc/model.mil", size: 28181, sha256: "4b8518a956450fec57f06c2a21bdffc26973f7f1fa6842fb38fe917f896b6b93"),
        .init(path: "Preprocessor.mlmodelc/weights/weight.bin", size: 491072, sha256: "129b76e3aeafa8afa3ea76d995b964b145fe83700d579f6ff42c4c38fa0968ea"),
        .init(path: "Preprocessor.mlmodelc/analytics/coremldata.bin", size: 243, sha256: "c9beeb989c8d66f8be11df59bc6df277ec76cee404f6865b46243835ef562f6d"),
        .init(path: "config.json", size: 414, sha256: "965c69bf500c7be18958df6438dc1ba897721690ae412937ca7c91e28cec1870"),
        .init(path: "parakeet_vocab.json", size: 151122, sha256: "7ec60e05f1b24480736ec0eed40900f4626bce1fa9a60fd700ec7e2a59198735"),
    ]
    public static let totalBytes = files.reduce(Int64(0)) { $0 + $1.size }

    static func remoteURL(for file: ParakeetModelFile, baseURL: URL) -> URL {
        baseURL.appendingPathComponent(repository)
            .appendingPathComponent("resolve")
            .appendingPathComponent(revision)
            .appendingPathComponent(file.path)
    }
}

/// Attribution to display wherever the model can be selected.
public enum ParakeetModelAttribution {
    public static let displayText = "Parakeet Ultra · FluidInference / Moondream / NVIDIA · CC BY 4.0"
    public static let licenseURL = URL(string: "https://creativecommons.org/licenses/by/4.0/")!
}

enum ParakeetIntegrity {
    /// Size of the one reusable buffer a verification reads through; no read is ever larger.
    static let blockSize = 1024 * 1024

    /// `onBlock` (tests) hears the byte count of every block read, so "reads in fixed-size blocks" can be
    /// checked directly instead of by measuring the whole process's memory.
    static func verify(
        file: ParakeetModelFile, at url: URL, fileManager: FileManager = .default,
        onBlock: ((Int) -> Void)? = nil
    ) throws {
        guard let attributes = try? fileManager.attributesOfItem(atPath: url.path),
            let size = attributes[.size] as? NSNumber, size.int64Value == file.size
        else {
            throw VersaillesError.providerUnavailable("Parakeet model file is missing or has the wrong size")
        }
        let descriptor = open(url.path, O_RDONLY)
        guard descriptor >= 0 else {
            throw VersaillesError.providerUnavailable("Parakeet model file is missing or has the wrong size")
        }
        defer { close(descriptor) }
        // One reusable 1 MiB buffer filled with read(2): no per-block Data allocation, so a full
        // pass over the 600 MB weights leaves the process footprint flat.
        let blockSize = Self.blockSize
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: blockSize, alignment: 16)
        defer { buffer.deallocate() }
        var hasher = SHA256()
        while true {
            try Task.checkCancellation()
            let count = read(descriptor, buffer, blockSize)
            if count < 0 {
                if errno == EINTR { continue }
                throw VersaillesError.providerUnavailable("Parakeet model file could not be read")
            }
            if count == 0 { break }
            onBlock?(count)
            hasher.update(bufferPointer: UnsafeRawBufferPointer(start: buffer, count: count))
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard digest == file.sha256 else {
            throw VersaillesError.providerUnavailable("Parakeet model SHA-256 mismatch")
        }
    }
}
