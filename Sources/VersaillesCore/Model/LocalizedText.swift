import Foundation

/// The rule of `appText`, for the targets below the runtime: Portuguese when it is this computer's first language,
/// English otherwise.
package func localizedText(_ portuguese: String, _ english: String,
                           _ preferredLanguages: [String] = Locale.preferredLanguages) -> String {
    (preferredLanguages.first?.lowercased().hasPrefix("pt") ?? false) ? portuguese : english
}

/// What the person calls the parts of their computer, for the texts every system shows: a sentence is written once and
/// takes these, so only what changes from one system to the other is said twice. A Portuguese word whose gender changes
/// with the system comes with its article.
package struct SystemNames: Sendable {
    package let system: String
    package let computer: String
    /// The browser and the note taker that come with the system, for the examples of what to ask.
    package let browser: String
    package let notes: String
    package let englishNotes: String
    /// The app's own settings in Portuguese ("Settings" in English on both), and "nos Ajustes" or "nas Configurações".
    package let settings: String
    package let inSettings: String
    /// The settings of the system, and "nos Ajustes do Sistema" or "nas Configurações do Windows".
    package let systemSettings: String
    package let englishSystemSettings: String
    package let inSystemSettings: String
    /// The key that ends a line, as it is written on the keyboard.
    package let returnKey: String
    /// Where deleted files wait: "o Lixo", "a Lixeira", "the Trash", "the Recycle Bin".
    package let theBin: String
    package let toTheBin: String
    package let englishTheBin: String

    package static func on(_ host: HostSystem) -> SystemNames {
        switch host {
        case .mac:
            SystemNames(system: "macOS", computer: "Mac", browser: "Safari", notes: "Notas", englishNotes: "Notes",
                        settings: "Ajustes", inSettings: "nos Ajustes", systemSettings: "Ajustes do Sistema",
                        englishSystemSettings: "System Settings", inSystemSettings: "nos Ajustes do Sistema", returnKey: "Return",
                        theBin: "o Lixo", toTheBin: "para o Lixo", englishTheBin: "the Trash")
        case .windows:
            SystemNames(system: "Windows", computer: "PC", browser: "Edge", notes: "Bloco de Notas", englishNotes: "Notepad",
                        settings: "Configurações", inSettings: "nas Configurações", systemSettings: "Configurações do Windows",
                        englishSystemSettings: "Windows Settings", inSystemSettings: "nas Configurações do Windows", returnKey: "Enter",
                        theBin: "a Lixeira", toTheBin: "para a Lixeira", englishTheBin: "the Recycle Bin")
        case .linux:
            SystemNames(system: "Linux", computer: "PC", browser: "Firefox", notes: "Editor de Texto", englishNotes: "Text Editor",
                        settings: "Configurações", inSettings: "nas Configurações", systemSettings: "Configurações do sistema",
                        englishSystemSettings: "System Settings", inSystemSettings: "nas Configurações do sistema", returnKey: "Enter",
                        theBin: "a Lixeira", toTheBin: "para a Lixeira", englishTheBin: "the Trash")
        }
    }

    /// What the system this runs on calls them, for a text that takes no system.
    package static var system: String { on(.current).system }
    package static var computer: String { on(.current).computer }
    package static var browser: String { on(.current).browser }
}
