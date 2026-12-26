// The types ParakeetCoreMLInference takes from the app's speech provider, which this bench does not link.
enum ParakeetListeningRelease: String, Sendable {
    case kept, released, nothing
}

/// Nobody else touches one here: each reading makes its own.
final class ParakeetProgress: @unchecked Sendable {
    var kept: (any Sendable)?
}
