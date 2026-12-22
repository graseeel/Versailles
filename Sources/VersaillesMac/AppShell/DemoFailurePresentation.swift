import Foundation
import VersaillesRuntime

/// Instructions for each final-demo failure cause.
enum DemoFailurePresentation: Sendable {
    static var missingShortcut: String {
        appText("Salve o atalho antes de testar. Aplique a combinação e volte ao teste.",
                "Save the shortcut before testing. Apply the combination, then return to the test.")
    }
    static var missingPermissions: String {
        let names = [OnboardingStrings.permissionName(.accessibility), OnboardingStrings.permissionName(.inputMonitoring)]
        return appText("Libere \(names[0]) e \(names[1]) em Ajustes do Sistema e tente de novo.",
                       "Allow \(names[0]) and \(names[1]) in System Settings, then try again.")
    }

    static func message(for result: CalculatorDemoResult) -> String? {
        switch result {
        case .succeeded:
            return nil
        case .actionDidNotRun:
            return appText("A ação não rodou. Tente de novo ou use Pular teste para continuar e refazer depois nos Ajustes.", "The action didn't run. Try again, or use Skip Test to continue and run it later in Settings.")
        case .actionFailed:
            return appText("A ação rodou, mas a Calculadora não abriu. Confira se ela está instalada e tente de novo.", "The action ran, but Calculator didn't open. Check that it's installed and try again.")
        }
    }
}
