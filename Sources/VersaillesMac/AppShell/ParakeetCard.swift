import SwiftUI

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
                    Text("Preparando o modelo…").font(.callout)
                        .onAppear { AccessibilityNotification.Announcement("Preparando o modelo…").post() }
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
                Button("Cancelar", action: cancel).accessibilityLabel("Cancelar preparação do Parakeet")
            } else {
                controls.fixedSize()
            }
        }
        .dobraSurface().accessibilityElement(children: .contain)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var firstLoad: some View {
        Text("A primeira carga leva cerca de 20 s. Usa até ~1,3 GB de memória enquanto ativo; libera sozinho depois de cerca de 1 minuto sem falar.")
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
            Text("Verificando o modelo…").font(.callout)
        case .missing:
            Text("Transcrição no Mac · português").font(.callout).foregroundStyle(.secondary)
        case .downloading(let fraction):
            if let fraction, fraction.isFinite {
                let value = min(1, max(0, fraction))
                Text("Baixando · \(Int(value * 100))%").font(.callout).monospacedDigit()
                GeometryReader { proxy in
                    Capsule().fill(.primary.opacity(0.12))
                        .overlay(alignment: .leading) {
                            Capsule().fill(Color.setupAccent).frame(width: proxy.size.width * value)
                        }
                }.frame(height: 5).accessibilityHidden(true)
            } else {
                Text("Preparando o download…").font(.callout)
            }
        case .ready:
            Text(selected ? "Em uso neste Mac" : "Pronto para usar").font(.callout).foregroundStyle(.secondary)
            if !selected { firstLoad }
            if settings && selected { Text("Selecione outra voz antes de remover.").font(.caption) }
        case .failed(let reason):
            Text(verbatim: reason).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var controls: some View {
        switch status {
        case .unavailable, .missing, .failed:
            Button("Baixar (\(((size + 5_000_000) / 10_000_000) * 10) MB)", action: download)
                .disabled(status == .unavailable)
                .help("Baixar ou retomar o download do Parakeet Ultra")
        case .downloading:
            Button("Cancelar", action: cancel).accessibilityLabel("Cancelar download do Parakeet")
        case .ready:
            if !selected {
                Button("Usar", action: use).accessibilityLabel("Usar Parakeet local")
            }
            if settings {
                Button("Remover") { confirming = true }
                    .disabled(selected)
                    .popover(isPresented: $confirming) {
                        VStack(alignment: .leading, spacing: 14) {
                            Text("Remover o modelo Parakeet deste Mac?").font(.headline)
                            HStack {
                                Button("Cancelar") { confirming = false }
                                Button("Remover modelo") { confirming = false; remove() }
                            }
                        }.buttonStyle(SetupButtonStyle()).padding()
                    }
            }
        }
    }
}
