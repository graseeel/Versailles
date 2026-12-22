import SwiftUI
import VersaillesRuntime

struct ParakeetCard: View {
    enum Status: Equatable, Sendable {
        case unavailable
        case missing
        case downloading(Double?)
        case ready
        case failed(String)
    }
    let status: Status
    let attribution: String
    let size: Int64
    let preparing: Bool
    let settings: Bool
    let selected: Bool
    let download: () -> Void
    let cancel: () -> Void
    let use: () -> Void
    let remove: () -> Void
    @State private var confirming = false

    var body: some View {
        HStack(spacing: 12) {
            DobraIcon(systemName: selected ? "checkmark.circle.fill" : "waveform")
                .font(.system(size: 17)).foregroundStyle(Color.setupAccent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("Parakeet Ultra").font(.headline)
                if preparing {
                    Text(appText("Preparando o modelo…", "Preparing the model…")).font(.callout)
                        .onAppear { AccessibilityNotification.Announcement(appText("Preparando o modelo…", "Preparing the model…")).post() }
                    firstLoad
                } else {
                    detail
                }
                if !attribution.isEmpty {
                    Text(credit).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            if preparing {
                MareProgress()
                Button(appText("Cancelar", "Cancel"), action: cancel).accessibilityLabel(appText("Cancelar preparação do Parakeet", "Cancel Parakeet preparation"))
            } else {
                controls.fixedSize()
            }
        }
        .dobraSurface().accessibilityElement(children: .contain)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// Portuguese and English are the ones the app speaks; the model also writes the others down.
    static var languages: String {
        let others = ParakeetSpeechToTextProvider.locales.count - 2
        return appText("Transcrição no Mac · português, inglês e mais \(others) idiomas",
                       "Transcription on your Mac · English, Portuguese, and \(others) more languages")
    }

    private var firstLoad: some View {
        Text(appText("A primeira carga leva cerca de 20 s. Usa até ~1,3 GB de memória enquanto ativo; libera sozinho depois de cerca de 1 minuto sem falar.", "The first load takes about 20 seconds. Uses up to ~1.3 GB of memory while active, and frees it after about 1 minute without speech."))
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private var credit: AttributedString {
        var text = AttributedString(attribution)
        if let range = text.range(of: "CC BY 4.0") {
            text[range].link = ParakeetModelAttribution.licenseURL
            text[range].underlineStyle = .single
        }
        return text
    }

    @ViewBuilder private var detail: some View {
        switch status {
        case .unavailable:
            Text(appText("Verificando o modelo…", "Checking the model…")).font(.callout)
        case .missing:
            Text(Self.languages).font(.callout).foregroundStyle(.secondary)
        case .downloading(let fraction):
            if let fraction, fraction.isFinite {
                let value = min(1, max(0, fraction))
                Text(appText("Baixando · \(Int(value * 100))%", "Downloading · \(Int(value * 100))%")).font(.callout).monospacedDigit()
                GeometryReader { proxy in
                    Capsule().fill(.primary.opacity(0.12))
                        .overlay(alignment: .leading) {
                            Capsule().fill(Color.setupAccent).frame(width: proxy.size.width * value)
                        }
                }.frame(height: 5).accessibilityHidden(true)
            } else {
                Text(appText("Preparando o download…", "Preparing the download…")).font(.callout)
            }
        case .ready:
            Text(selected ? appText("Em uso neste Mac", "In use on this Mac") : appText("Pronto para usar", "Ready to use")).font(.callout).foregroundStyle(.secondary)
            if !selected { firstLoad }
            if settings && selected { Text(appText("Selecione outra voz antes de remover.", "Select another voice before removing it.")).font(.caption) }
        case .failed(let reason):
            Text(verbatim: reason).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var controls: some View {
        switch status {
        case .unavailable, .missing, .failed:
            Button(appText("Baixar", "Download") + " (\(((size + 5_000_000) / 10_000_000) * 10) MB)", action: download)
                .disabled(status == .unavailable)
                .help(appText("Baixar ou retomar o download do Parakeet Ultra", "Download Parakeet Ultra or resume the download"))
        case .downloading:
            Button(appText("Cancelar", "Cancel"), action: cancel).accessibilityLabel(appText("Cancelar download do Parakeet", "Cancel Parakeet download"))
        case .ready:
            if !selected {
                Button(appText("Usar", "Use"), action: use).accessibilityLabel(appText("Usar Parakeet local", "Use Parakeet on this Mac"))
            }
            if settings {
                Button(appText("Remover", "Remove")) { confirming = true }
                    .disabled(selected)
                    .popover(isPresented: $confirming) {
                        VStack(alignment: .leading, spacing: 14) {
                            Text(appText("Remover o modelo Parakeet deste Mac?", "Remove the Parakeet model from this Mac?")).font(.headline)
                            HStack {
                                Button(appText("Cancelar", "Cancel")) { confirming = false }
                                Button(appText("Remover modelo", "Remove Model")) { confirming = false; remove() }
                            }
                        }.buttonStyle(SetupButtonStyle()).padding()
                    }
            }
        }
    }
}
