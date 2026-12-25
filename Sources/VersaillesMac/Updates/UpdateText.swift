import Foundation
import VersaillesCore
import VersaillesRuntime

/// What the app says about updates, following the system language.
public struct UpdateText: Sendable {
    let languages: [String]

    public init(preferredLanguages: [String] = Locale.preferredLanguages) { languages = preferredLanguages }

    private func say(_ pt: String, _ en: String) -> String { appText(pt, en, preferredLanguages: languages) }

    public var look: String { say("Procurar atualização…", "Check for Updates…") }
    public func restart(_ version: AppVersionNumber) -> String {
        say("Versailles \(version) está pronto · Reiniciar e atualizar", "Versailles \(version) Is Ready · Restart and Update")
    }
    public var restartsSoon: String {
        say("Atualiza quando o pedido terminar · Cancelar", "Updates When the Request Ends · Cancel")
    }
    public func available(_ version: AppVersionNumber) -> String {
        say("Versailles \(version) disponível · Abrir a página", "Versailles \(version) Available · Open the Page")
    }
    public func updated(_ version: AppVersionNumber) -> String {
        say("Atualizado para \(version) · O que mudou", "Updated to \(version) · What Changed")
    }

    public var noticeTitle: String { say("Versão nova", "New version") }
    public func notice(_ phase: UpdateModel.Phase, on system: HostSystem = .current) -> String {
        switch (phase, system) {
        case let (.ready(version), .windows):
            say("Versailles \(version) está pronto. Atualize pelo menu do ícone perto do relógio", "Versailles \(version) is ready. Update from the icon menu near the clock")
        case let (.available(version), .windows):
            say("Versailles \(version) disponível. Veja no menu do ícone perto do relógio", "Versailles \(version) is available. See the icon menu near the clock")
        case let (.ready(version), _): say("Versailles \(version) está pronto. Atualize pelo menu", "Versailles \(version) is ready. Update from the menu")
        case let (.available(version), _): say("Versailles \(version) disponível. Veja no menu", "Versailles \(version) is available. See the menu")
        default: ""
        }
    }

    public var automatic: String { say("Atualizar sozinho", "Update automatically") }
    public var automaticDetail: String {
        say("Uma vez por dia, pergunta ao GitHub se há versão nova, sem enviar nada sobre você, e a baixa. Ela entra quando você sai do Versailles ou clica em reiniciar. Desligado, só procura quando você pede.",
            "Once a day, asks GitHub if there is a new version, without sending anything about you, and downloads it. It goes in when you quit Versailles or click restart. When off, it only checks when you ask.")
    }
    public var lookNow: String { say("Procurar agora", "Check Now") }
    public var restartNow: String { say("Reiniciar e atualizar", "Restart and Update") }
    public var openPage: String { say("Abrir a página", "Open the Page") }
    public var cancel: String { say("Cancelar", "Cancel") }

    /// Why a version did not get in, in one sentence: nothing was installed.
    public func refusal(_ refusal: UpdateRefusal) -> String {
        switch refusal {
        case .brokenSignature:
            say("A assinatura não confere. Nada foi instalado.", "The signature does not match. Nothing was installed.")
        case .wrongDigest:
            say("O arquivo baixado não é o prometido. Nada foi instalado.", "The downloaded file is not the one promised. Nothing was installed.")
        case .wrongSize:
            say("O download veio incompleto. Nada foi instalado.", "The download came incomplete. Nothing was installed.")
        case .wrongName:
            say("O arquivo não é o instalador desta versão. Nada foi instalado.", "The file is not this version's installer. Nothing was installed.")
        case .wrongVersion:
            say("A versão não é mais nova que a instalada. Nada foi instalado.", "The version is not newer than the installed one. Nothing was installed.")
        case .swappedFolder:
            say("A pasta da atualização foi trocada por um atalho. Nada foi instalado.", "The update folder was swapped for a shortcut. Nothing was installed.")
        case .installerDidNotStart:
            say("O instalador não abriu. Nada foi instalado.", "The installer did not open. Nothing was installed.")
        case .swapFailed:
            say("Não deu para voltar à versão anterior. Não tente esta versão de novo.", "Couldn't return to the previous version. Don't try this version again.")
        default:
            say("Não deu para conferir o arquivo. Nada foi instalado.", "Couldn't check the file. Nothing was installed.")
        }
    }

    public func status(_ phase: UpdateModel.Phase, restartsWhenFree: Bool, lastCheck: Date?, now: Date = .now) -> String {
        switch phase {
        case .checking: say("Procurando…", "Checking…")
        case let .downloading(version): say("Baixando a versão \(version)…", "Downloading version \(version)…")
        case let .waiting(version):
            say("Há a versão \(version). Ela será baixada numa rede sem limite de dados e com bateria.",
                "Version \(version) is out. It will download on an unmetered network with enough battery.")
        case let .ready(version):
            restartsWhenFree ? say("Reinicia assim que o pedido terminar.", "Restarts as soon as the request ends.")
                : say("A versão \(version) está pronta.", "Version \(version) is ready.")
        case let .available(version):
            say("Há a versão \(version). Baixe pela página.", "Version \(version) is out. Download it from the page.")
        case .failed: say("Não deu para procurar agora. Tente mais tarde.", "Couldn't check right now. Try again later.")
        case .upToDate: say("Você tem a versão mais nova. ", "You have the latest version. ") + checked(lastCheck, now: now)
        case .idle: checked(lastCheck, now: now)
        }
    }

    private func checked(_ date: Date?, now: Date) -> String {
        guard let date else { return say("Ainda não procurou.", "Hasn't checked yet.") }
        var format = Date.RelativeFormatStyle(presentation: .named)
        format.locale = Locale(identifier: languages.first ?? "en")
        let when = now.timeIntervalSince(date) < 60 ? say("agora", "just now") : format.format(date)
        return say("Procurou \(when).", "Checked \(when).")
    }
}
