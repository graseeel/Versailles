import Foundation
@testable import VersaillesWindows
import WinSDK

/// A P-256 key that Windows makes for one test and that is never written anywhere. It signs in the form of `openssl dgst -sign`.
final class PassingKey {
    private typealias Handle = UnsafeMutableRawPointer
    private typealias Open = @convention(c) (UnsafeMutablePointer<Handle?>, UnsafePointer<WCHAR>, UnsafePointer<WCHAR>?, ULONG) -> Int32
    private typealias Generate = @convention(c) (Handle?, UnsafeMutablePointer<Handle?>, ULONG, ULONG) -> Int32
    private typealias Finish = @convention(c) (Handle?, ULONG) -> Int32
    private typealias Export = @convention(c) (Handle?, Handle?, UnsafePointer<WCHAR>, UnsafeMutablePointer<UInt8>, ULONG,
                                               UnsafeMutablePointer<ULONG>, ULONG) -> Int32
    private typealias Digest = @convention(c) (Handle?, UnsafePointer<UInt8>?, ULONG, UnsafePointer<UInt8>, ULONG,
                                               UnsafeMutablePointer<UInt8>, ULONG) -> Int32
    private typealias Sign = @convention(c) (Handle?, UnsafeRawPointer?, UnsafePointer<UInt8>, ULONG, UnsafeMutablePointer<UInt8>, ULONG,
                                             UnsafeMutablePointer<ULONG>, ULONG) -> Int32
    private typealias Destroy = @convention(c) (Handle?) -> Int32

    struct Failed: Error { let status: Int32 }

    private var algorithm: Handle?, key: Handle?
    /// X||Y, as the app keeps it.
    let publicKey: [UInt8]

    init() throws {
        try Self.check(Self.function("BCryptOpenAlgorithmProvider", Open.self)(&algorithm, wideString("ECDSA_P256"), nil, 0))
        try Self.check(Self.function("BCryptGenerateKeyPair", Generate.self)(algorithm, &key, 256, 0))
        try Self.check(Self.function("BCryptFinalizeKeyPair", Finish.self)(key, 0))
        var blob = [UInt8](repeating: 0, count: 72), size = ULONG(0)
        try Self.check(Self.function("BCryptExportKey", Export.self)(key, nil, wideString("ECCPUBLICBLOB"), &blob, 72, &size, 0))
        publicKey = Array(blob[8...])
    }

    deinit {
        _ = try? Self.function("BCryptDestroyKey", Destroy.self)(key)
        _ = try? Self.function("BCryptCloseAlgorithmProvider", Finish.self)(algorithm, 0)
    }

    func sign(_ message: Data) throws -> Data {
        var digest = [UInt8](repeating: 0, count: 32), raw = [UInt8](repeating: 0, count: 64), size = ULONG(0)
        // BCRYPT_SHA256_ALG_HANDLE, a number that stands for the algorithm.
        try Self.check(Self.function("BCryptHash", Digest.self)(Handle(bitPattern: 0x41), nil, 0, Array(message), ULONG(message.count), &digest, 32))
        try Self.check(Self.function("BCryptSignHash", Sign.self)(key, nil, digest, 32, &raw, 64, &size, 0))
        let numbers = Self.der(raw[..<32]) + Self.der(raw[32...])
        return Data([0x30, UInt8(numbers.count)] + numbers)
    }

    /// An INTEGER: no zeros in front, except one when the first bit would make it negative.
    private static func der(_ number: ArraySlice<UInt8>) -> [UInt8] {
        var bytes = Array(number.drop { $0 == 0 })
        if bytes.first.map({ $0 >= 0x80 }) ?? true { bytes.insert(0, at: 0) }
        return [0x02, UInt8(bytes.count)] + bytes
    }

    private static func check(_ status: Int32) throws {
        guard status == 0 else { throw Failed(status: status) }
    }

    /// The module of Windows that Swift brings leaves this library out.
    private static func function<Function>(_ name: String, _ type: Function.Type) throws -> Function {
        guard let library = LoadLibraryW(wideString("bcrypt.dll")), let found = GetProcAddress(library, name) else { throw Failed(status: -1) }
        return unsafeBitCast(found, to: type)
    }
}
