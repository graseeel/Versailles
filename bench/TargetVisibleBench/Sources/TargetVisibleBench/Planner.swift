import Foundation
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime

/// Requests that name an app which is not in front, to the text model, with and without the line that says it exists.
/// "Lumora" is an invented app, so the model cannot know it. 36 calls, four at a time.
func comparePlanner() async {
    guard let key = ProcessInfo.processInfo.environment["VERSAILLES_ANTHROPIC_API_KEY"], !key.isEmpty else {
        print("VERSAILLES_ANTHROPIC_API_KEY is not set; run through scripts/with-keys.sh")
        return
    }
    let generator = AnthropicGenerator(configuration: .init(model: "claude-haiku-5-5", apiKey: Secret(key)))
    await generator.warmUp()
    let requests = [
        "volta para o Lumora e pausa a música", "vai pro Lumora e abre uma aba nova", "pausa a música lá no Lumora",
        "switch to Lumora and scroll down", "aumenta o volume no Lumora", "volta para o Lumora",
    ]
    let finder = CitedApplicationFinder(
        applications: InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Lumora", bundleID: "com.example.lumora", path: "/Applications/Lumora.app"),
            InstalledApp(displayName: "Música", bundleID: "com.example.music", path: "/Applications/Música.app"),
        ]),
        openBundleIDs: { ["com.example.lumora"] }
    )
    let scene = Scenes.notes
    var tally: [Bool: Int] = [:]
    var goesOn: [Bool: Int] = [:]
    for said in requests {
        let cited = finder.cited(in: said, front: scene.snapshot.app)
        async let told = firstLines(said, named: cited, generator)
        async let toldAgain = firstLines(said, named: cited, generator)
        async let untold = firstLines(said, named: [], generator)
        async let untoldAgain = firstLines(said, named: [], generator)
        do {
            for (isTold, answer) in [(true, await told), (true, await toldAgain), (false, await untold), (false, await untoldAgain)] {
                let opens = answer.first { !$0.hasPrefix("#") }?.lowercased().contains("open \"lumora\"") ?? false
                if opens { tally[isTold, default: 0] += 1 }
                // The turn goes on with the app's screen only when the answer does not end it.
                let ends = answer.contains { line in ["done", "ask", "cannot"].contains { line.hasPrefix($0) } }
                if opens, !ends, said != requests.last { goesOn[isTold, default: 0] += 1 }
                print("\(isTold ? "told  " : "untold") \(opens ? "opens" : "NO   ") | \(said) | \(answer.joined(separator: " / "))")
            }
        }
    }
    let more = (requests.count - 1) * 2
    // The other way round: the word is also the name of an open app, but the person means what is in front. (When the
    // app is not open, "música" in lower case adds nothing to the prompt.)
    let words = CitedApplicationFinder(
        applications: InstalledAppsCatalog(initialApps: ["Música", "Calendário", "Fotos"].map {
            InstalledApp(displayName: $0, bundleID: "com.example.\($0)", path: "/Applications/\($0).app")
        }),
        openBundleIDs: { ["com.example.Música", "com.example.Calendário", "com.example.Fotos"] }
    )
    var strays: [Bool: Int] = [:]
    var closed: [Bool: Int] = [:]
    for (said, scene) in [("pausa a música", Scenes.playerControls), ("abre a mensagem do calendário de provas", Scenes.mail),
                          ("seleciona a pasta de fotos antigas", Scenes.finderFull)] {
        let cited = words.cited(in: said, front: scene.snapshot.app)
        async let told = firstLines(said, named: cited, generator, on: scene)
        async let toldAgain = firstLines(said, named: cited, generator, on: scene)
        async let untold = firstLines(said, named: [], generator, on: scene)
        async let untoldAgain = firstLines(said, named: [], generator, on: scene)
        for (isTold, answer) in [(true, await told), (true, await toldAgain), (false, await untold), (false, await untoldAgain)] {
            let strayed = answer.contains { $0.hasPrefix("open ") || $0.hasPrefix("activate ") }
            if strayed { strays[isTold, default: 0] += 1 }
            // Without `done` the turn pays one more round.
            if answer.contains("done") { closed[isTold, default: 0] += 1 }
            print("\(isTold ? "told  " : "untold") \(strayed ? "STRAY" : "stays") | \(said) (\(cited.count) cited) | \(answer.joined(separator: " / "))")
        }
    }
    print("opens an app nobody meant: told \(strays[true] ?? 0) of 6, untold \(strays[false] ?? 0) of 6")
    print("and ends with done: told \(closed[true] ?? 0) of 6, untold \(closed[false] ?? 0) of 6")
    print("goes on after it: told \(goesOn[true] ?? 0) of \(more), untold \(goesOn[false] ?? 0) of \(more)")
    print("opens the app first: told \(tally[true] ?? 0) of \(requests.count * 2), untold \(tally[false] ?? 0) of \(requests.count * 2)")
}

private func firstLines(_ said: String, named: [CitedApplication], _ generator: AnthropicGenerator, on scene: Scene = Scenes.notes) async -> [String] {
    let now = Date()
    let request = PlannerPromptBuilder().makeRequest(
        transcript: Transcript(id: UUID(), text: said, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "bench"),
        snapshot: scene.snapshot, screenImage: picture(of: scene), canTurnThinkingOff: true, citedApplications: named)
    var text = ""
    do {
        for try await event in generator.generate(request) { if case let .textDelta(delta) = event { text += delta } }
    } catch { return ["failed: \(TextModelCallReport.kind(of: error))"] }
    return text.split(separator: "\n").map(String.init)
}
