import Foundation

enum Output {
    static func printTable(_ cells: [Cell]) {
        print("NoiseBench — VoiceEndpointingDetector, PCM16 mono 16 kHz")
        print("Fala sintética a −24,08 dBFS RMS; 800 ms antes da fala; 24 falas + 24 controles por célula")
        print("início = fala qualificada; antec. = início antes da fala; falso = início no controle")
        print("corte = endpoint carimbado antes do fim real; atraso = mediana do carimbo menos o fim real (ms)")
        print("clip = máximo de amostras acima do fundo de escala em uma execução (deve ser 0)")
        print("")
        let header = "ruído    SNR  bloco  início antec.  falso  fim   corte  clip  atraso_ms"
        print(header)
        print(String(repeating: "-", count: header.count))
        for cell in cells {
            let delay = cell.endpointMedianMS.map { String(format: "%.0f", $0) } ?? "—"
            print(String(
                format: "%-7@ %5.0f  %5d  %3d/%d  %3d/%d  %3d/%d  %3d/%d  %3d/%d  %5d  %@",
                cell.noise.label,
                cell.requestedSNRDB,
                cell.chunkMS,
                cell.started,
                cell.runs,
                cell.earlyStart,
                cell.runs,
                cell.falseStart,
                cell.controlRuns,
                cell.ended,
                cell.runs,
                cell.cutSpeech,
                cell.runs,
                cell.clippedSamples,
                delay
            ))
        }
    }

    static func csv(_ cells: [Cell]) -> String {
        var lines = [
            "noise,requested_snr_db,measured_snr_db,chunk_ms,runs,control_runs,started,early_start,false_start_controls,ended,cut_speech,clipped_samples_max,endpoint_median_after_speech_ms"
        ]
        for cell in cells {
            let delay = cell.endpointMedianMS.map { String(format: "%.3f", $0) } ?? ""
            lines.append([
                cell.noise.rawValue,
                format(cell.requestedSNRDB),
                format(cell.measuredSNRDB),
                String(cell.chunkMS),
                String(cell.runs),
                String(cell.controlRuns),
                String(cell.started),
                String(cell.earlyStart),
                String(cell.falseStart),
                String(cell.ended),
                String(cell.cutSpeech),
                String(cell.clippedSamples),
                delay,
            ].joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func format(_ value: Double) -> String {
        String(format: "%.3f", value)
    }
}
