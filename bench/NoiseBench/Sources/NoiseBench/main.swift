import Foundation

// NoiseBench — generated-audio measurements for the real endpointing detector.
//
// Usage:
//   swift run --package-path bench/NoiseBench --scratch-path ~/.versailles-build/lemaire noise-bench
//   swift run --package-path bench/NoiseBench --scratch-path ~/.versailles-build/lemaire noise-bench --csv /tmp/noise.csv
//
// Options:
//   --csv PATH       also write the aggregated table as CSV (outside the repository)
//   --help           show this help

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.contains("--help") || arguments.contains("-h") {
    print("""
    Uso: noise-bench [--csv CAMINHO]

    Mede o VoiceEndpointingDetector real com fala e ruído sintéticos, sem arquivos
    de áudio nem microfone. A tabela sai no terminal; --csv também grava o resumo.
    """
    )
    exit(0)
}

var csvPath: String?
var index = 0
while index < arguments.count {
    switch arguments[index] {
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

let cells = BenchRunner.cells(from: BenchRunner.run())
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
