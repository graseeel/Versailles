import Foundation

/// The app's own Parakeet code over the model in a folder.
struct Recognizer {
    private let inference: ParakeetCoreMLInference

    init(model: URL) { inference = ParakeetCoreMLInference(directory: model, idleTimeout: .seconds(600)) }

    func text(_ samples: ArraySlice<Float>) async throws -> String {
        try await inference.transcribe(Array(samples)).text
    }
}

/// Words without case, accents or punctuation, numbers from 0 to 10 as words.
func words(_ text: String) -> [String] {
    let digits = ["0": "zero", "1": "um", "2": "dois", "3": "tres", "4": "quatro", "5": "cinco", "6": "seis",
                  "7": "sete", "8": "oito", "9": "nove", "10": "dez"]
    return text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "pt_BR"))
        .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        .map { digits[$0] ?? $0 }
}

/// Word edits from what was said to what was heard.
func wordErrors(said: String, heard: String) -> Int {
    let a = words(said), b = words(heard)
    var row = Array(0...b.count)
    for i in 0..<a.count {
        var diagonal = row[0]
        row[0] = i + 1
        for j in 0..<b.count {
            let cost = min(row[j] + 1, row[j + 1] + 1, diagonal + (a[i] == b[j] ? 0 : 1))
            diagonal = row[j + 1]
            row[j + 1] = cost
        }
    }
    return row[b.count]
}
