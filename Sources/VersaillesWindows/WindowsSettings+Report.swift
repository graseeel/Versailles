import Foundation
import VersaillesCore
import VersaillesRuntime

/// What the Report a problem page remembers: matches `FailureReportView` in `FailureReportingViews.swift`.
struct ReportPageState {
    var open = false
    var createdAt = Date()
    var environment: FailureReportEnvironment?
    var comment = ""
    var includeLog = false
    var snapshot: FailureReportPackage?
    var voice: FailureReportVoice?
    var loadedRevision = -1
    var logFailed = false
    var sending = false
    var task: Task<Void, Never>?
    var status = ""
    var statusTone: SettingsLine.Tone = .plain
}

/// Report a problem: same order, texts and buttons as `FailureReportView` on the Mac.
extension WindowsSettings {
    func loadReport() async {
        if report.environment == nil { report.environment = await outside.reportEnvironment() }
        if report.voice == nil { report.voice = await outside.reportVoice() }
        guard privacy.logEnabled, let log = outside.failureLog, let environment = report.environment else {
            report.includeLog = false
            report.snapshot = nil
            report.logFailed = false
            return
        }
        if report.snapshot != nil && report.loadedRevision == privacy.revision { return }
        report.snapshot = nil
        report.logFailed = false
        let revision = privacy.revision
        let voice = report.voice
        do {
            let builder = FailureReportBuilder(store: log, environment: environment, voice: { voice })
            let snapshot = try await builder.makePackage()
            guard revision == privacy.revision else { return }
            report.snapshot = snapshot
            report.loadedRevision = revision
        } catch {
            report.logFailed = true
        }
    }

    func preparedReport() -> PreparedFailureReport? {
        guard let environment = report.environment else { return nil }
        let log = report.includeLog && report.loadedRevision == privacy.revision ? report.snapshot : nil
        let package = FailureReportPackage(
            createdAt: report.createdAt,
            environment: environment,
            errors: log?.errors ?? [],
            comment: report.comment.isEmpty ? nil : report.comment,
            logAttachment: log?.logAttachment,
            voice: report.voice
        )
        return try? PreparedFailureReport(package: package)
    }

    func takeReport(_ id: String, _ value: String) async -> Taken {
        switch id {
        case "report.back":
            report.open = false
            return .shown
        case "report.comment":
            report.comment = String(value.prefix(FailureReportRedaction.maximumCommentCharacters))
            report.status = ""
            report.statusTone = .plain
            return .shown
        case "report.includeLog":
            report.includeLog = value == "1"
            report.status = ""
            report.statusTone = .plain
            return .shown
        case "report.copy":
            guard let prepared = preparedReport() else { return .quiet }
            let ok = outside.copyToClipboard(prepared.preview())
            report.status = ok ? text("Copiado.", "Copied.") : reportError
            report.statusTone = ok ? .ok : .bad
            return .shown
        case "report.save":
            guard let prepared = preparedReport() else { return .quiet }
            switch outside.saveReportFile(prepared.body) {
            case true?:
                report.status = text("Arquivo salvo.", "File saved.")
                report.statusTone = .ok
            case false?:
                report.status = reportError
                report.statusTone = .bad
            case nil:
                break
            }
            return .shown
        case "report.send":
            guard let sender = outside.reportSender, let prepared = preparedReport(), !report.sending else { return .quiet }
            let createdAt = report.createdAt, languages = self.languages
            report.sending = true
            report.status = text("Enviando…", "Sending…")
            report.statusTone = .plain
            report.task = Task { [weak self] in
                guard let self, !Task.isCancelled else { return }
                do {
                    let receipt = try await sender.send(prepared)
                    let status = FailureReportStrings.sentConfirmation(preferredLanguages: languages) + " " + receipt.reference
                    await self.finishSend(createdAt, status: status, tone: .ok)
                } catch {
                    let status = FailureReportStrings.sendFailure(error, preferredLanguages: languages)
                    await self.finishSend(createdAt, status: status, tone: .bad)
                }
            }
            return .shown
        default:
            return .elsewhere
        }
    }

    private func finishSend(_ createdAt: Date, status: String, tone: SettingsLine.Tone) {
        guard !Task.isCancelled, report.createdAt == createdAt else { return }
        report.task = nil
        report.sending = false
        report.status = status
        report.statusTone = tone
        showChanges()
    }

    private var reportError: String {
        text("Não foi possível concluir a operação. Tente novamente.", "Could not complete the operation. Try again.")
    }

    var reportPage: [SettingsLine] {
        let prepared = preparedReport()
        let canAct = prepared != nil && !privacy.busy && !report.sending && (!report.includeLog || report.loadedRevision == privacy.revision)
        var lines: [SettingsLine] = [
            .page(.privacy, title: FailureReportStrings.reportAction(preferredLanguages: languages)),
            .row(text("O que aconteceu?", "What happened?")),
            .paragraph("report.comment", value: report.comment, lines: 3,
                       hint: text("Opcional. Evite dados pessoais.", "Optional. Avoid personal information.")),
        ]
        if report.snapshot?.logAttachment != nil && report.loadedRevision == privacy.revision {
            lines += [
                .row(text("Incluir registro", "Include log")),
                .toggle("report.includeLog", report.includeLog, enabled: !report.sending),
            ]
        } else if report.logFailed {
            lines.append(.note(text("Não foi possível ler o registro.", "Could not read the log.")))
        }
        lines += [
            .group(text("Prévia do relatório", "Report preview")),
            .row(outside.reportSender == nil
                 ? text("Confira o conteúdo antes de copiar ou salvar.", "Review the contents before copying or saving.")
                 : text("Ao enviar, você cria uma issue pública no GitHub.", "Sending creates a public GitHub issue.")),
            .preview(prepared?.preview() ?? reportError, lines: 10),
        ]
        if !report.status.isEmpty {
            lines.append(.status(report.statusTone, report.status))
        }
        lines += [
            .row(""),
            .button("report.copy", text("Copiar relatório", "Copy report"), enabled: canAct),
            .button("report.save", text("Salvar como arquivo…", "Save as file…"), enabled: canAct),
        ]
        if outside.reportSender != nil {
            lines.append(.button("report.send", text("Enviar", "Send"), .main, enabled: canAct))
        }
        lines.append(.button("report.back", text("Voltar", "Back"), .link, enabled: !report.sending))
        return lines
    }
}
