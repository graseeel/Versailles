import SwiftUI
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime

/// Opens the page where the key of this provider is created. Nothing for a provider with no known page.
struct ProviderKeyLink: View {
    let entry: ConfiguredProvider
    var title = appText("Conseguir uma chave", "Get a key")
    var spokenTitle: String?
    @Environment(\.openURL) private var openURL

    var body: some View {
        if let page = ProviderKeyPage.url(for: entry) {
            Button(title) { openURL(page) }
                .buttonStyle(.plain).font(.callout.weight(.medium)).foregroundStyle(Color.setupAccent)
                .help(page.absoluteString)
                .accessibilityLabel(Text(spokenTitle ?? title))
                .accessibilityHint(Text(appText("Abre o navegador", "Opens the browser")))
        }
    }
}

struct DecisionKeyNote: View {
    let model: ShellModel
    let selection: ProviderSelection

    var body: some View {
        if !selection.isEditing, let missing = DecisionKeyHelp.missing(
            in: selection.group, keyPresent: model.state.configuredDecisionKeyPresent,
            keyUnreadable: model.decisionKeyUnreadable) {
            VStack(alignment: .leading, spacing: 6) {
                Text(DecisionKeyHelp.text(missing)).font(.callout.weight(.medium))
                if let service = model.writerThatCanDecide {
                    Button(appText("Usar a chave do \(service.displayName) para decidir", "Use the \(service.displayName) key for deciding")) {
                        model.perform { try await model.turnOn(.decision, of: service) }
                    }.buttonStyle(SetupButtonStyle(prominent: true))
                } else if missing == .key {
                    HStack(spacing: 14) {
                        Text(appText("Conseguir uma chave:", "Get a key:")).font(.callout).foregroundStyle(Color.setupSecondary)
                        ForEach(DecisionKeyHelp.sources, id: \.name) { source in
                            ProviderKeyLink(entry: source.entry, title: source.name,
                                            spokenTitle: appText("Conseguir uma chave do \(source.name)", "Get a \(source.name) key"))
                        }
                    }
                    Text(DecisionKeyHelp.geminiFreeTier()).font(.caption).foregroundStyle(Color.setupSecondary)
                } else {
                    Button(appText("Ver provedores de decisão", "See decision providers")) { selection.group = .decision }
                }
            }.fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The free tier, and the same key for writing: both Gemini entries read one saved key.
struct GeminiKeyNotes: View {
    let model: ShellModel
    let entry: ConfiguredProvider

    var body: some View {
        if entry.type == .geminiDecision || entry.type == .gemini {
            Text(DecisionKeyHelp.geminiFreeTier()).font(.caption).foregroundStyle(Color.setupSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if entry.type == .geminiDecision {
            if model.geminiAlsoWrites {
                Text(appText("A mesma chave também serve para escrever.", "The same key also works for writing."))
                    .font(.caption).foregroundStyle(Color.setupSecondary)
            } else {
                Button(appText("Usar esta chave também para escrever", "Use this key for writing too")) {
                    model.perform { try await model.useGeminiForWriting() }
                }
            }
        }
    }
}

extension ShellModel {
    var decisionKeyUnreadable: Bool { editing.decisionKeyUnreadable }
    var geminiAlsoWrites: Bool { editing.geminiAlsoWrites }

    func useGeminiForWriting() async throws { try await save(editing.geminiForWriting) }
}
