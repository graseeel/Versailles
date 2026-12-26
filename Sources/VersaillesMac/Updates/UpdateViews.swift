import SwiftUI
import VersaillesRuntime

/// Settings › General.
struct GeneralSettingsView: View {
    let updates: UpdateModel
    var preferredLanguages = Locale.preferredLanguages

    var body: some View {
        let text = UpdateText(preferredLanguages: preferredLanguages)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: "Versailles \(AppVersion.shown(updates.current))").font(.headline)
                    Text(text.status(updates.phase, restartsWhenFree: updates.restartsWhenFree, lastCheck: updates.lastCheck))
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
                action(text).fixedSize()
            }
            .dobraSurface()
            SettingSwitchRow(title: text.automatic, detail: text.automaticDetail, isOn: updates.automatic,
                             disabled: false, onChange: updates.setAutomatic)
        }
    }

    @ViewBuilder private func action(_ text: UpdateText) -> some View {
        switch updates.phase {
        case .checking, .downloading: MareProgress()
        case .ready:
            Button(updates.restartsWhenFree ? text.cancel : text.restartNow, action: updates.restart)
        case let .available(version): Button(text.openPage) { updates.openChanges(of: version) }
        case .idle, .upToDate, .failed, .waiting: Button(text.lookNow, action: updates.check)
        }
    }
}
