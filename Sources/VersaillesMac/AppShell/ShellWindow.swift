import AppKit
import SwiftUI
import VersaillesCore
import VersaillesRuntime

/// A normal, focusable settings window, separate from the nonactivating HUD.
@MainActor
public final class ShellWindow: NSObject, NSWindowDelegate {
    public let window: NSWindow
    private let model: ShellModel
    private let onboarding: Bool

    public init(model: ShellModel, onboarding: Bool) {
        self.model = model
        self.onboarding = onboarding
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 668, height: 592),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        super.init()
        window.delegate = self
        window.appearance = NSAppearance(named: .darkAqua)
        window.title = onboarding ? "Configurar Versailles" : "Ajustes do Versailles"
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 596, height: 445)
        window.center()
    }

    public func show() {
        if window.contentView as? NSHostingView<ShellView> == nil {
            window.contentView = NSHostingView(rootView: ShellView(model: model, onboarding: onboarding,
                close: { [weak self] in self?.window.close() }))
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    public func windowWillClose(_ notification: Notification) {
        // Drop all drafts, including the secure field, when the user closes this window.
        window.contentView = nil
    }
}

struct ShellView: View {
    let model: ShellModel
    let onboarding: Bool
    let close: () -> Void
    @State private var tab = OnboardingStep.providers

    private var step: OnboardingStep { onboarding ? model.state.currentStep : tab }
    private var title: String {
        onboarding ? model.descriptor?.title ?? "Versailles" : "Ajustes"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                DobraRibbon().scaleEffect(1.42).frame(width: 50, height: 50).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text("VERSAILLES").font(.caption.bold()).tracking(2.1).foregroundStyle(Color.action)
                    Text(title).font(.system(size: 24, weight: .semibold, design: .rounded))
                }
                Spacer()
                if onboarding && step != .completed {
                    HStack(spacing: 5) {
                        ForEach(0..<5) { index in
                            Capsule().fill(index <= step.order ? Color.reflection : .white.opacity(0.18))
                                .frame(width: index == step.order ? 22 : 8, height: 6)
                        }
                    }.accessibilityElement().accessibilityLabel("Etapa \(step.order + 1) de 5")
                }
            }.padding(24)
            if !onboarding {
                Picker("Ajustes", selection: $tab) {
                    Text("Provedores").tag(OnboardingStep.providers)
                    Text("Voz").tag(OnboardingStep.voice)
                    Text("Atalho").tag(OnboardingStep.shortcutAndDemo)
                    Text("Permissões").tag(OnboardingStep.permissions)
                }.labelsHidden().pickerStyle(.segmented).padding(.horizontal, 24).padding(.bottom, 16)
                    .onChange(of: tab) { model.notice = nil }
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if !model.ready {
                        Button("Tentar de novo") { Task { await model.load() } }
                    } else {
                        if onboarding, let descriptor = model.descriptor {
                            Text(descriptor.body).font(.body).lineSpacing(3).foregroundStyle(.white.opacity(0.88))
                        }
                        content
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(24)
            }.id(step)
            Divider()
            HStack(spacing: 12) {
                if model.busy { ProgressView().controlSize(.small) }
                if let notice = model.notice {
                    Text(notice).font(.callout).foregroundStyle(Color.action).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if onboarding && model.ready && step != .completed {
                    if step != .welcome {
                        Button("Voltar") { model.perform { try await model.back() } }
                    }
                    if let skip = model.descriptor?.skipActionLabel {
                        Button(skip) { model.perform { try await model.next(skip: true) } }
                    }
                    Button(model.descriptor?.primaryActionLabel ?? "Continuar") {
                        model.perform { try await model.next() }
                    }.buttonStyle(.borderedProminent).disabled(!model.canContinue)
                } else {
                    Button("Fechar", action: close).buttonStyle(.borderedProminent)
                }
            }.padding(20)
        }
        .disabled(model.busy)
        .background {
            ZStack {
                Color(dobra: 0x0b1020)
                RadialGradient(colors: [Color(dobra: 0x144792).opacity(0.66), .clear],
                               center: .topLeading, startRadius: 0, endRadius: 450)
                RadialGradient(colors: [Color(dobra: 0x372c77).opacity(0.34), .clear],
                               center: .bottomTrailing, startRadius: 0, endRadius: 340)
            }
        }
        .environment(\.colorScheme, .dark)
        .tint(Color(dobra: 0x2366ef))
    }

    @ViewBuilder private var content: some View {
        switch step {
        case .welcome:
            VStack(spacing: 20) {
                DobraRibbon().scaleEffect(3.2).frame(height: 126).shadow(color: .blue.opacity(0.5), radius: 24)
                Text("“Abre a Calculadora”").font(.title2.weight(.medium))
                Label("Diga um comando ou digite na barra de menus.", systemImage: "keyboard")
                Label("Pressione Esc duas vezes para interromper.", systemImage: "escape")
            }.frame(maxWidth: .infinity).dobraSurface()
        case .permissions:
            ForEach(model.rows, id: \.permission) { item in
                HStack(spacing: 12) {
                    let granted = item.status == .granted
                    Image(systemName: granted ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(granted ? Color.reflection : .secondary)
                        .accessibilityLabel(granted ? "Concedida" : "Pendente")
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.title + (item.isRequired ? "" : " · opcional")).bold()
                        Text(item.reason).foregroundStyle(.secondary)
                        if !granted && item.title != item.panelName {
                            Text(item.panelName).font(.caption).foregroundStyle(Color.action)
                        }
                    }
                    Spacer()
                    if !granted {
                        VStack {
                            Button(item.openSettingsLabel) { Task { await model.flow.openSystemSettings(for: item.permission) } }
                            if item.status == .notDetermined || item.status == .unknown {
                                Button("Solicitar") { model.perform { await model.request(item.permission) } }
                            }
                        }
                    }
                }.dobraSurface()
            }
            Button("Verificar novamente") { Task { await model.refreshPermissions() } }
        case .voice:
            if let recommendation = model.recommendation {
                Text(recommendation.hardwareSummary).font(.callout).foregroundStyle(Color.action)
                ForEach(recommendation.options, id: \.option) { option in
                    Button {
                        model.perform { try await model.choose(option.option) }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: model.state.selectedSpeechEngine == option.option
                                  && !model.state.skippedSteps.contains(.voice) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(Color.reflection)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(option.title).bold()
                                Text(option.summary).foregroundStyle(.secondary)
                                if let note = option.note { Text(note).font(.caption) }
                            }
                            Spacer()
                            if let badge = option.badge { Text(badge).font(.caption.bold()).foregroundStyle(Color.action) }
                        }.dobraSurface()
                    }.buttonStyle(.plain).disabled(!option.isAvailableNow)
                }
                if model.state.selectedSpeechEngine == .cloudBYOK {
                    Text("Seu áudio será enviado ao provedor. Adicione e ative OpenAI Speech-to-Text em Provedores.")
                }
            }
            Toggle("Modo silencioso · desativar respostas faladas",
                   isOn: Binding(get: { model.silent }, set: model.mute)).toggleStyle(.switch)
        case .providers:
            ProviderList(model: model)
        case .shortcutAndDemo:
            ShortcutEditor(model: model, onboarding: onboarding)
        case .completed:
            Label("O Versailles está na barra de menus.", systemImage: "checkmark.circle.fill")
                .foregroundStyle(Color.action).font(.headline)
        }
    }
}

extension View {
    func dobraSurface() -> some View {
        padding(13).background(.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(0.12)))
    }
}

private struct ShortcutEditor: View {
    @Bindable var model: ShellModel
    let onboarding: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Ativar ou parar a escuta").font(.headline)
            HStack {
                TextField("Option+Space", text: $model.shortcutDraft)
                    .textFieldStyle(.roundedBorder).accessibilityLabel("Atalho global")
                Button("Aplicar") { model.perform { try await model.applyShortcut() } }
            }
            Text("Use Option, Command ou Control e uma tecla. Exemplos incluem Option+Space (⌥Espaço) e Command+Shift+V.")
                .foregroundStyle(.secondary)
            if model.shortcutRegistered {
                Label("Ativo · " + model.state.globalShortcut, systemImage: "keyboard").foregroundStyle(Color.action)
            }
        }.dobraSurface()
        if onboarding {
            Text("O teste abre a Calculadora no Mac pelo FastPath, sem microfone nem rede.")
            Button("Testar “\(OnboardingStrings.demoCommand(locale: model.state.locale))”") {
                model.perform { try await model.testDemo() }
            }.disabled(!model.shortcutRegistered || model.shortcutDraft != model.state.globalShortcut)
        }
    }
}
