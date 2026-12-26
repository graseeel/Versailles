import Foundation
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime

extension SecretAccessProblem {
    /// Any answer of the keyring that is not one.
    static func of(_ error: any Error) -> SecretAccessProblem { SecretAccessProblem(error: error) ?? .other(code: 0) }
}

// To stay on this computer, without any service.
extension WindowsSettings {
    enum LocalOnly { case off, on, unreadable }

    func readLocalOnly() -> LocalOnly {
        do { return try LocalOnlyChoice.isOn(in: OnboardingStateStore(beside: store)) ? .on : .off } catch { return .unreadable }
    }

    /// What went wrong. A file that cannot be read says so by itself, and stays: it holds the rest of the welcome too.
    func setLocalOnly(_ on: Bool) -> SettingsLine? {
        defer { localOnly = readLocalOnly() }
        do { try LocalOnlyChoice.set(on, in: OnboardingStateStore(beside: store)) } catch {
            return localOnly == .unreadable ? nil : .status(.bad, notSaved)
        }
        if on { stopTest() }
        _ = outside.sessionPartsChanged()
        return nil
    }

    /// A text model works, and still nothing is asked of it until somebody decides.
    func tested(_ report: ProviderConnectionReport) -> SettingsLine {
        guard report.isSuccess else { return .status(.bad, report.messagePtBR) }
        let decides = (try? store.load())?.providers.contains { $0.enabled && $0.effectiveKind == .decision } == true
        return decides ? .status(.ok, report.messagePtBR)
            : .status(.plain, report.messagePtBR + " " + SpokenMessages.needsDecisionKey(preferredLanguages: languages))
    }

    var savedWithoutATest: String {
        text("Salvo. O modo local está ligado, então nada foi testado.", "Saved. Local mode is on, so nothing was tested.")
    }

    /// On the Mac the voice over the internet is chosen apart. Here it is off too: the choice is that nothing goes out.
    var localOnlyLines: [SettingsLine] {
        let lines: [SettingsLine] = [
            .row(text("Usar só o modo local, sem internet", "Use only local mode, no internet"),
                 text("Comandos simples, como abrir um app ou rolar a página, funcionam. Pedidos que precisam de um modelo, não. A voz pela internet também fica desligada.",
                      "Simple commands, like opening an app or scrolling the page, work. Requests that need a model don't. Voice over the internet is off too.")),
            .toggle("provider.localOnly", localOnly != .off),
        ]
        guard localOnly == .unreadable else { return lines }
        let file = OnboardingStateStore(beside: store).fileURL.path
        return lines + [.status(.bad, text("Não deu para ler a sua escolha, então nada sai deste computador. Para escolher de novo, apague o arquivo \(file)",
                                           "Your choice could not be read, so nothing leaves this computer. To choose again, delete the file \(file)"))]
    }
}
