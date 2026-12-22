import Foundation
import VersaillesRuntime

// NoiseBench — generated-audio measurements for the real endpointing detector.
//
// Usage:
//   swift run --package-path bench/NoiseBench --scratch-path ~/.versailles-build/noise-bench noise-bench
//   swift run --package-path bench/NoiseBench --scratch-path ~/.versailles-build/noise-bench noise-bench --csv /tmp/noise.csv
//
// Options:
//   --csv PATH       also write the aggregated table as CSV (outside the repository)
//   --fixed-noise-floor   disable adaptive floor for A/B measurement
//   --help           show this help

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.contains("voice-issues") {
    guard arguments.count == 1 else {
        FileHandle.standardError.write(Data("voice-issues não aceita outras opções\n".utf8))
        exit(2)
    }
    print(VoiceIssues.run(), terminator: "")
    exit(0)
}
if arguments.contains("--help") || arguments.contains("-h") {
    print("""
    Uso: noise-bench [--csv CAMINHO] [--fixed-noise-floor]
           noise-bench voice-issues

    Mede o VoiceEndpointingDetector real com fala e ruído sintéticos, sem arquivos
    de áudio nem microfone. A tabela sai no terminal; --csv também grava o resumo.
    --fixed-noise-floor desliga o piso adaptativo para comparação A/B; voice-issues mede #28/#30.
    """
    )
    exit(0)
}

var csvPath: String?
var configuration = VoiceEndpointingConfiguration()
var index = 0
while index < arguments.count {
    switch arguments[index] {
    case "--fixed-noise-floor":
        configuration.adaptiveNoiseFloorEnabled = false
        index += 1
    case "--csv":
        guard index + 1 < arguments.count else {
            FileHandle.standardError.write(Data("--csv exige um caminho\n".utf8))
            exit(2)
        }
        csvPath = arguments[index + 1]
        index += 2
    default:
        FileHandle.standardError.write(Data("Argumento desconhecido: \(arguments[index])\n".utf8))
        exit(2)
    }
}

let cells = BenchRunner.cells(from: BenchRunner.run(configuration: configuration))
Output.printTable(cells)

if let csvPath {
    let url = URL(fileURLWithPath: (csvPath as NSString).expandingTildeInPath).standardizedFileURL
    do {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Output.csv(cells).write(to: url, atomically: true, encoding: .utf8)
        print("\nCSV: \(url.path)")
    } catch {
        FileHandle.standardError.write(Data("Falha ao gravar CSV: \(error.localizedDescription)\n".utf8))
        exit(1)
    }
}
