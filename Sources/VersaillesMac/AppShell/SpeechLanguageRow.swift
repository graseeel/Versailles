import SwiftUI
import VersaillesRuntime

/// Settings › Voice: the language the person speaks, and the one the app speaks back in.
struct SpeechLanguageRow: View {
    let model: ShellModel

    var body: some View {
        let title = SpeechLanguage.settingTitle()
        ViewThatFits(in: .horizontal) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                tabs.fixedSize()
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                tabs
            }
        }
        .accessibilityElement(children: .contain).accessibilityLabel(title)
        .padding(.top, 8).disabled(model.busy)
    }

    private var tabs: some View {
        SetupTabs(options: SpeechLanguage.allCases.map { ($0, $0.title()) }, selection: Binding(
            get: { model.speechLanguage },
            set: { language in model.perform { await model.setSpeechLanguage(language) } }
        ))
    }
}
