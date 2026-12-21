import Foundation

/// Portuguese instructions for each final-demo failure cause.
enum DemoFailurePresentation: Sendable {
    static let missingShortcut = "Salve o atalho antes de testar. Aplique a combinação e volte ao teste."
    static let missingPermissions = "Libere Acessibilidade, Gravação de Tela e Monitoramento de Entrada em Ajustes do Sistema e tente de novo."

    static func message(for result: CalculatorDemoResult) -> String? {
        switch result {
        case .succeeded:
            return nil
        case .actionDidNotRun:
            return "A ação não rodou. Tente de novo ou use Pular teste para continuar e refazer depois nos Ajustes."
        case .actionFailed:
            return "A ação rodou, mas a Calculadora não abriu. Confira se ela está instalada e tente de novo."
        }
    }
}
