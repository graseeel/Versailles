import SwiftUI
import VersaillesCore
import VersaillesRuntime

struct ConfirmationSettingsModel {
    enum Line: Hashable {
        case category(ConfirmationCategory)
        case withoutShortcut
    }

    /// In the order shown. The one about the shortcut narrows "Enviar ou publicar", so it comes right below it.
    static let lines = ConfirmationCategory.allCases.flatMap { $0 == .sendOrPublish ? [Line.category($0), .withoutShortcut] : [.category($0)] }

    let store: any ConfirmationPreferencesStore
    private(set) var preferences = ConfirmationPreferences.default

    /// "Enviar ou publicar" already asks every time: the line below it shows as on and waits.
    var coversWithoutShortcut: Bool { preferences.asks(before: .sendOrPublish) }

    mutating func load() {
        preferences = store.load()
    }

    mutating func set(_ enabled: Bool, for category: ConfirmationCategory) {
        if enabled {
            preferences.asksBefore.insert(category)
        } else {
            preferences.asksBefore.remove(category)
        }
        store.save(preferences)
    }

    mutating func setAsksWithoutShortcut(_ enabled: Bool) {
        guard !coversWithoutShortcut else { return }
        preferences.asksWithoutShortcut = enabled
        store.save(preferences)
    }

    mutating func restore() {
        preferences = .default
        store.save(preferences)
    }
}

struct ConfirmationSettingsView: View {
    private typealias Strings = ConfirmationPreferencesStrings
    let locale: OnboardingLocale
    @State private var model: ConfirmationSettingsModel
    @Environment(\.colorSchemeContrast) private var contrast

    init(locale: OnboardingLocale, store: any ConfirmationPreferencesStore = UserDefaultsConfirmationPreferencesStore()) {
        self.locale = locale
        _model = State(initialValue: ConfirmationSettingsModel(store: store))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(Strings.sectionTitle(locale: locale)).font(.headline)
                    Spacer()
                    Button(Strings.restore(locale: locale)) { model.restore() }
                        .buttonStyle(SetupButtonStyle())
                        .disabled(model.preferences == .default)
                }
                ForEach(ConfirmationSettingsModel.lines, id: \.self) { line in
                    switch line {
                    case let .category(category):
                        row(Strings.title(category, locale: locale), Strings.example(category, locale: locale), Binding(
                            get: { model.preferences.asks(before: category) },
                            set: { model.set($0, for: category) }
                        ))
                    case .withoutShortcut:
                        let isCovered = model.coversWithoutShortcut
                        row(Strings.withoutShortcutTitle(locale: locale), Strings.withoutShortcutDetails(isCovered: isCovered, locale: locale), Binding(
                            get: { model.preferences.asksWhenSaidWithoutShortcut },
                            set: { model.setAsksWithoutShortcut($0) }
                        ), isLocked: isCovered)
                    }
                }
                Text(Strings.sectionFooter(locale: locale)).font(.caption).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 8) {
                Label(Strings.blockedTitle(locale: locale), systemImage: "lock.fill").font(.headline)
                Text(Strings.blockedDetails(locale: locale)).font(.callout)
                Text(Strings.blockedFooter(locale: locale)).font(.caption).foregroundStyle(.secondary)
            }
        }
        .onAppear { model.load() }
    }

    private func row(_ title: String, _ example: String, _ isOn: Binding<Bool>, isLocked: Bool = false) -> some View {
        let selected = isOn.wrappedValue
        let ask = Strings.ask(locale: locale)
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13.5, weight: .semibold))
                Text(example).font(.callout).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityHidden(true)
            Spacer(minLength: 10)
            Toggle(ask, isOn: isOn)
            .toggleStyle(SetupSwitch())
            .disabled(isLocked)
            .fixedSize()
            .accessibilityLabel("\(title), \(ask)")
            .accessibilityHint(Text(example))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(.primary.opacity(selected ? 0.075 : 0.04), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12).strokeBorder(
                selected ? Color.setupAccent : .primary.opacity(contrast == .increased ? 0.5 : 0.09),
                lineWidth: selected ? 2 : 1
            )
        )
    }
}
