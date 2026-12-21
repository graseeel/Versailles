import Foundation
import Testing
@testable import VersaillesCore

private final class CallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func increment() { lock.lock(); value += 1; lock.unlock() }
    var count: Int { lock.lock(); defer { lock.unlock() }; return value }
}

@Test func deferredImagePayloadDoesNotEncodeUntilDataIsRead() {
    let counter = CallCounter()
    let payload = ImagePayload(mimeType: "image/jpeg", pixelWidth: 4, pixelHeight: 2) {
        counter.increment()
        return Data([1, 2, 3])
    }

    #expect(!payload.isEncoded)
    // Metadata, hashing and copying never encode.
    _ = payload.hashValue
    let copy = payload
    #expect(copy.pixelWidth == 4 && copy.mimeType == "image/jpeg")
    #expect(counter.count == 0)

    #expect(payload.data == Data([1, 2, 3]))
    #expect(copy.data == Data([1, 2, 3]))
    #expect(counter.count == 1)
    #expect(payload.isEncoded && copy.isEncoded)
}

@Test func deferredImagePayloadRoundTripsThroughCodableAndEquality() throws {
    let deferred = ImagePayload(mimeType: "image/png", pixelWidth: 1, pixelHeight: 1) { Data([9, 9]) }
    let eager = ImagePayload(data: Data([9, 9]), mimeType: "image/png", pixelWidth: 1, pixelHeight: 1)
    #expect(deferred == eager)
    #expect(deferred.hashValue == eager.hashValue)

    let decoded = try JSONDecoder().decode(ImagePayload.self, from: JSONEncoder().encode(deferred))
    #expect(decoded == eager)
}

@Test func settingDataReplacesADeferredEncoder() {
    var payload = ImagePayload(mimeType: "image/jpeg", pixelWidth: 1, pixelHeight: 1) { Data([1]) }
    payload.data = Data([7])
    #expect(payload.data == Data([7]))
}
