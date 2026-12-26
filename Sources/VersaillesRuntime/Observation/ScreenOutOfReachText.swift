import Foundation
import VersaillesCore
import VersaillesPlatform

extension ScreenOutOfReach {
    /// What the person is told in the place of what was asked.
    public func message(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        switch self {
        case .locked:
            appText("A tela está bloqueada. Desbloqueie e peça de novo.",
                    "The screen is locked. Unlock it and ask again.", preferredLanguages: preferredLanguages)
        case .systemWindow:
            appText("O \(SystemNames.system) está pedindo a sua permissão, e só você pode responder. Depois, se faltar algo, peça de novo.",
                    "\(SystemNames.system) is asking for your permission, and only you can answer. After that, if something is missing, ask again.",
                    preferredLanguages: preferredLanguages)
        }
    }
}
