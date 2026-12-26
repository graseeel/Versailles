import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime

/// Per-row wake phrase editor for Windows, mirroring the Mac's `WakeSettingsEditor` rules.
struct WindowsWakePhrasesEditor: Equatable, Sendable {
    struct Row: Identifiable, Equatable, Sendable {
        let id: Int
        var text: String
        var saved: String?
    }

    private(set) var rows: [Row]
    private var nextID: Int

    init(phrases: [String]) {
        rows = phrases.enumerated().map { Row(id: $0.offset + 1, text: $0.element, saved: $0.element) }
        nextID = rows.count + 1
    }

    var savedPhrases: [String] { rows.compactMap(\.saved) }

    func problem(for id: Int) -> WakePhraseProblem? {
        guard let row = rows.first(where: { $0.id == id }) else { return nil }
        let others = rows.filter { $0.id != id }.compactMap(\.saved)
        return WakeSettings.problem(with: row.text, in: others)
    }

    mutating func edit(_ id: Int, text: String) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[index].text = text
    }

    @discardableResult
    mutating func commitPhrases() -> [String] {
        // Renaming or removing a phrase can also resolve a duplicate in another row.
        while let index = rows.firstIndex(where: { $0.text != $0.saved && problem(for: $0.id) == nil }),
              let cleaned = WakeSettings.sanitized([rows[index].text]).first {
            rows[index].text = cleaned
            rows[index].saved = cleaned
        }
        return savedPhrases
    }

    mutating func add() -> Int? {
        guard rows.count < WakeSettings.maximumPhrases else { return nil }
        let id = nextID
        nextID += 1
        rows.append(Row(id: id, text: "", saved: nil))
        return id
    }

    @discardableResult
    mutating func remove(_ id: Int) -> [String] {
        rows.removeAll { $0.id == id }
        return commitPhrases()
    }

    @discardableResult
    mutating func restore(preferredLanguages: [String]) -> [String] {
        let suggested = WakeSettings.suggestedPhrases(preferredLanguages: preferredLanguages)
        self = WindowsWakePhrasesEditor(phrases: suggested)
        return savedPhrases
    }

    mutating func sync(with saved: [String]) {
        guard savedPhrases != saved else { return }
        if saved.starts(with: savedPhrases) {
            for phrase in saved.dropFirst(savedPhrases.count) {
                if rows.count >= WakeSettings.maximumPhrases, let draft = rows.lastIndex(where: { $0.saved == nil }) {
                    rows.remove(at: draft)
                }
                let id = nextID
                nextID += 1
                rows.append(Row(id: id, text: phrase, saved: phrase))
            }
        } else {
            self = WindowsWakePhrasesEditor(phrases: saved)
        }
    }
}

struct WindowsPersonalWordsEditor: Equatable, Sendable {
    enum Problem: Equatable, Sendable { case tooLong, noLetter, full }

    struct Refusal: Equatable, Sendable {
        let problem: Problem
        let count: Int
    }

    static let shownAtFirst = 12

    var draft = ""
    private(set) var repeated: Set<String> = []
    private(set) var refusal: Refusal?
    var showsAll = false

    func shown(in list: PersonalWords) -> [String] {
        let newest = Array(list.words.reversed())
        guard newest.count > Self.shownAtFirst, !showsAll else { return newest }
        let first = newest.prefix(Self.shownAtFirst)
        return newest.dropFirst(Self.shownAtFirst).filter(repeated.contains) + first
    }

    mutating func add(_ typed: String, into list: PersonalWords) -> PersonalWords {
        draft = typed
        return add(into: list)
    }

    mutating func add(into list: PersonalWords) -> PersonalWords {
        var words = list.words
        var known = Dictionary(words.map { (PersonalWords.key($0), $0) }, uniquingKeysWith: { first, _ in first })
        var added: [String] = []
        var repeatedList: [String] = []
        var refused: [(word: String, problem: Problem)] = []

        for piece in draft.split(whereSeparator: { $0 == "," || $0.isNewline }) {
            let word = PersonalWords.cleaned(String(piece))
            if word.isEmpty { continue }
            let key = PersonalWords.key(word)
            if let problem = PersonalWords.problem(with: word) {
                refused.append((word, problem == .tooLong ? .tooLong : .noLetter))
            } else if let same = known[key] {
                if !added.contains(same), !repeatedList.contains(same) { repeatedList.append(same) }
            } else if words.count >= PersonalWords.maximumCount {
                refused.append((word, .full))
            } else {
                known[key] = word
                words.append(word)
                added.append(word)
            }
        }

        let updated = PersonalWords(words)
        let isFull = updated.words.count >= PersonalWords.maximumCount
        draft = isFull ? "" : refused.first?.word ?? ""
        repeated = Set(repeatedList)
        refusal = refused.first.map { Refusal(problem: isFull ? .full : $0.problem, count: refused.count) }
        return updated
    }

    mutating func remove(_ word: String, from list: PersonalWords) -> PersonalWords {
        let updated = PersonalWords(list.words.filter { $0 != word })
        repeated.remove(word)
        if refusal?.problem == .full { refusal = nil }
        return updated
    }
}

/// What the Voice page remembers.
struct VoicePageState {
    /// The download or removal of a voice, as last heard of.
    var phase = WindowsVoiceModels.Phase.idle
    /// Models that failed to load and should be downloaded again.
    var damaged: Set<String> = []
    /// The voice the person was asked about removing, until they answer or do something else here.
    var asked: String?
    /// The voice over the internet as it is saved, and what was refused about it.
    var online: ConfiguredProvider?, refused: (model: String?, why: String)?
    /// The spoken-reply provider over the internet as it is saved, and what was refused about it.
    var onlineReply: ConfiguredProvider?, refusedReply: (model: String?, voice: String?, why: String)?
    var words = WindowsPersonalWordsEditor()
    /// The last reason why the voice did not work that Settings opened at.
    var told: VoiceTrouble?
    /// Local wake-phrase rows, including unsaved drafts while Settings is open.
    var wakePhrases: WindowsWakePhrasesEditor?
    /// The test of whether the app hears its name, as last read from the wake controller.
    var wakeTest = WindowsWakeTestSnapshot()
    /// Follows the test and the listening for the name, only while the window is open.
    var wakeTestTask: Task<Void, Never>?
    enum MicrophoneTestNotice: Equatable, Sendable { case busy, failed }
    var micTesting = false
    var micTestNotice: MicrophoneTestNotice?
    var micTestGeneration: UInt64 = 0
}

/// If the replies are only written, never spoken. The Mac's name and the Mac's beginning.
enum SilentReplies {
    static let key = "Versailles.silent"
    /// From when they began spoken on Windows.
    static let olderKey = "Versailles.silentMode"

    static func isOn(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) as? Bool ?? defaults.object(forKey: olderKey) as? Bool ?? true
    }

    /// Who used the app while they began spoken goes on hearing them. Decided once: later, a saved provider says nothing of it.
    static func settle(in defaults: UserDefaults, alreadyUses: Bool) {
        guard defaults.object(forKey: key) == nil else { return }
        defaults.set(defaults.object(forKey: olderKey) as? Bool ?? !alreadyUses, forKey: key)
        defaults.synchronize()
    }
}

/// Voice: how it hears, and if it speaks.
extension WindowsSettings {
    /// Before the first session is put together.
    func startVoice() async {
        let before = SilentReplies.isOn(in: defaults)
        SilentReplies.settle(in: defaults, alreadyUses: (try? store.load())?.providers.contains(where: \.enabled) == true)
        if SilentReplies.isOn(in: defaults) != before { await outside.setSilent(!before) }
    }

    func takeVoice(_ id: String, _ value: String) async -> Taken {
        let on = value == "1"
        switch id {
        case "speech.enabled": await changeSpeech(on: on)
        case "speech.model": await changeSpeech(model: value)
        case "tts.enabled": await changeSpeechReply(on: on)
        case "tts.model": await changeSpeechReply(model: value)
        case "tts.voice": await changeSpeechReply(voice: value)
        case "speech.language":
            guard let language = SpeechLanguage(rawValue: value) else { return .quiet }
            defaults.set(language.rawValue, forKey: SpeechLanguage.defaultsKey)
            _ = outside.sessionPartsChanged()
        case "wake.enabled", "wake.sensitivity", "followUp.enabled", "followUp.seconds":
            await takeWake(id, value)
        case "wake.phrase.add":
            await mutateWakePhrases { editor in
                if let added = editor.add() { next = "wake.phrase:\(added)" }
            }
        case "wake.phrase.restore":
            await mutateWakePhrases { editor in
                editor.restore(preferredLanguages: languages)
            }
        case let id where id.hasPrefix("wake.phrase:"):
            guard let rowID = Int(id.dropFirst("wake.phrase:".count)) else { return .quiet }
            await mutateWakePhrases { editor in
                editor.edit(rowID, text: value)
                editor.commitPhrases()
            }
        case let id where id.hasPrefix("wake.phrase.remove:"):
            guard let rowID = Int(id.dropFirst("wake.phrase.remove:".count)) else { return .quiet }
            await mutateWakePhrases { editor in
                editor.remove(rowID)
            }
        case "wake.test":
            let starting = !hearing.wakeTest.isTesting
            if starting { await stopMicrophoneTest() }
            await outside.setWakeTesting(starting)
            hearing.wakeTest = await outside.wakeTest()
            outside.showLevel(hearing.wakeTest.isTesting ? Self.wakeLevelPercent(hearing.wakeTest.test.level) : 0)
            followWake()
        case "voice.micTest":
            if hearing.micTesting {
                await stopMicrophoneTest()
            } else {
                await startMicrophoneTest()
            }
        case "wake.retry":
            await outside.retryWake()
            hearing.wakeTest = await outside.wakeTest()
        case let id where id.hasPrefix("wake.test.accept:"):
            await outside.acceptWakeTestForm(String(id.dropFirst("wake.test.accept:".count)))
            hearing.wakeTest = await outside.wakeTest()
            syncWakePhrases()
        case "wake.test.sound":
            await outside.openSoundSettings()
            return .quiet
        case "sound.lowers": defaults.set(on, forKey: ListeningVolume.enabledKey)
        case "sound.reduceNoise": VoiceInputSettings(reduceNoise: on).save(to: defaults)
        case "words": addPersonalWords(value)
        case "words.add":
            guard !hearing.words.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .quiet }
            addPersonalWords(hearing.words.draft)
        case let id where id.hasPrefix("words.remove:"):
            removePersonalWord(String(id.dropFirst("words.remove:".count)))
        case "words.more":
            hearing.words.showsAll.toggle()
        case "replies.silent":
            defaults.set(on, forKey: SilentReplies.key)
            await outside.setSilent(on)
        case "voice.credit":
            await outside.openPage(Self.voiceLicense)
            return .quiet
        case "voice.alwaysReady":
            VoiceModelResidency.setKeepVoiceModelLoaded(on, in: defaults)
            outside.voiceResidencyChanged()
        case let id where id.hasPrefix("voice."): return await takeVoiceModel(String(id.dropFirst("voice.".count)))
        default: return .elsewhere
        }
        return .shown
    }

    private func currentWakePhrases(_ saved: [String]) -> WindowsWakePhrasesEditor {
        if var editor = hearing.wakePhrases {
            editor.sync(with: saved)
            return editor
        }
        return WindowsWakePhrasesEditor(phrases: saved)
    }

    private func syncWakePhrases() {
        let saved = WakeSettings.load(from: defaults, preferredLanguages: languages).phrases
        hearing.wakePhrases = currentWakePhrases(saved)
    }

    private func mutateWakePhrases(_ edit: (inout WindowsWakePhrasesEditor) -> Void) async {
        var wake = WakeSettings.load(from: defaults, preferredLanguages: languages)
        var editor = currentWakePhrases(wake.phrases)
        edit(&editor)
        hearing.wakePhrases = editor
        let updated = editor.savedPhrases
        guard updated != wake.phrases else { return }
        wake.setPhrases(updated)
        wake.save(to: defaults)
        outside.wakeChanged(wake)
        await settleWakeTest(for: wake)
    }

    private func takeWake(_ id: String, _ value: String) async {
        var wake = WakeSettings.load(from: defaults, preferredLanguages: languages)
        switch id {
        case "wake.enabled": wake.isEnabled = value == "1"
        case "wake.sensitivity":
            guard let sensitivity = WakeSensitivity(rawValue: value) else { return }
            wake.sensitivity = sensitivity
        case "followUp.enabled": wake.followUpEnabled = value == "1"
        case "followUp.seconds":
            guard let seconds = Int(value) else { return }
            wake.setFollowUpSeconds(seconds)
        default: return
        }
        wake.save(to: defaults)
        outside.wakeChanged(wake)
        await settleWakeTest(for: wake)
    }

    private func settleWakeTest(for wake: WakeSettings) async {
        if !wake.isActive, hearing.wakeTest.isTesting {
            hearing.wakeTestTask?.cancel()
            hearing.wakeTestTask = nil
            hearing.wakeTest.isTesting = false
            outside.showLevel(0)
            await outside.setWakeTesting(false)
            hearing.wakeTest = await outside.wakeTest()
        } else {
            followWake()
        }
    }

    private func startMicrophoneTest() async {
        guard permissions.microphone == .granted else { return }
        if hearing.wakeTest.isTesting {
            hearing.wakeTestTask?.cancel()
            hearing.wakeTestTask = nil
            hearing.wakeTest.isTesting = false
            outside.showLevel(0)
            await outside.setWakeTesting(false)
            hearing.wakeTest = await outside.wakeTest()
        }
        hearing.micTestGeneration &+= 1
        let generation = hearing.micTestGeneration
        hearing.micTestNotice = nil
        hearing.micTesting = true
        let showLevel = outside.showLevel
        let outcome = await outside.beginMicrophoneTest(
            { level in showLevel(level) },
            { [turns] failed in turns.yield { await $0.microphoneTestEnded(generation: generation, failed: failed) } }
        )
        guard hearing.micTestGeneration == generation else {
            if outcome == .started {
                await outside.stopMicrophoneTest()
                outside.showLevel(0)
            }
            return
        }
        switch outcome {
        case .started:
            break
        case .busy:
            hearing.micTesting = false
            hearing.micTestNotice = .busy
        case .failed:
            hearing.micTesting = false
            hearing.micTestNotice = .failed
            outside.showLevel(0)
        }
    }

    func stopMicrophoneTest() async {
        hearing.micTestGeneration &+= 1
        let wasTesting = hearing.micTesting
        hearing.micTesting = false
        if wasTesting {
            await outside.stopMicrophoneTest()
            outside.showLevel(0)
        }
    }

    private func microphoneTestEnded(generation: UInt64, failed: Bool) {
        guard hearing.micTestGeneration == generation, hearing.micTesting else { return }
        hearing.micTesting = false
        hearing.micTestNotice = failed ? .failed : nil
        outside.showLevel(0)
        showChanges()
    }

    @discardableResult
    func stopVoiceTests(refreshWake: Bool = true) async -> Bool {
        let hadMic = hearing.micTesting
        let hadWake = hearing.wakeTest.isTesting
        await stopMicrophoneTest()
        hearing.wakeTestTask?.cancel()
        hearing.wakeTestTask = nil
        if hadWake {
            hearing.wakeTest.isTesting = false
            outside.showLevel(0)
            await outside.setWakeTesting(false)
            if refreshWake { hearing.wakeTest = await outside.wakeTest() }
        }
        return hadMic || hadWake
    }

    func closeVoice() async {
        (hearing.asked, hearing.refused, hearing.refusedReply, hearing.words, hearing.wakePhrases, hearing.micTestNotice) = (nil, nil, nil, .init(), nil, nil)
        await stopVoiceTests(refreshWake: false)
    }

    private static func wakeLevelPercent(_ level: Double) -> Int {
        guard level.isFinite else { return 0 }
        return Int((min(1, max(0, level)) * 100).rounded())
    }

    /// While the test runs, the page follows the microphone and stops it at the common limit. With the name on, it follows
    /// what keeps it from being heard: a download on its way, or why it stopped.
    private func followWake() {
        hearing.wakeTestTask?.cancel()
        hearing.wakeTestTask = Task { [self] in
            while hearing.wakeTest.isTesting || WakeSettings.load(from: defaults, preferredLanguages: languages).isEnabled {
                let testing = hearing.wakeTest.isTesting
                do { try await Task.sleep(for: .milliseconds(testing ? 100 : 500)) } catch { return }
                let before = hearing.wakeTest
                hearing.wakeTest = await outside.wakeTest()
                if testing || hearing.wakeTest.isTesting {
                    outside.showLevel(hearing.wakeTest.isTesting ? Self.wakeLevelPercent(hearing.wakeTest.test.level) : 0)
                }
                // Drawn again only for something new: the person may be typing in the page.
                if hearing.wakeTest != before { showChanges() }
            }
        }
    }

    /// `ask` only asks. `remove` is the answer, and counts only for the voice that was asked about.
    private func takeVoiceModel(_ id: String) async -> Taken {
        let asked = hearing.asked
        hearing.asked = nil
        if id.hasPrefix("ask:"), case let model = String(id.dropFirst("ask:".count)), canRemove(model) { hearing.asked = model }
        guard let command = WindowsVoiceModels.Command(id) else { return .shown }
        if case let .remove(model) = command, model != asked || !canRemove(model) { return .shown }
        await voice.connect(changed: outside.sessionPartsChanged, moved: { [turns] in turns.yield { await $0.lookAtVoice() } })
        await voice.perform(command)
        (hearing.phase, hearing.damaged) = (await voice.phase, await voice.damaged)
        await refreshWelcomeAfterVoiceChange()
        return .shown
    }

    /// As on the Mac, never the one in use: it is put out of use first. One that does not load is in nobody's use.
    private func canRemove(_ id: String) -> Bool {
        hearing.phase.model == nil && voice.models.contains {
            $0.id == id && voice.isInstalled($0) && (voice.inUse != $0 || hearing.damaged.contains(id))
        }
    }

    func readVoice() async {
        await voice.connect(changed: outside.sessionPartsChanged, moved: { [turns] in turns.yield { await $0.lookAtVoice() } })
        hearing.phase = await voice.phase
        hearing.damaged = await voice.damaged
        hearing.wakeTest = await outside.wakeTest()
        if hearing.wakeTest.isTesting, hearing.wakeTest.test.level > 0 {
            outside.showLevel(Self.wakeLevelPercent(hearing.wakeTest.test.level))
        }
        syncWakePhrases()
        followWake()
    }

    private func lookAtVoice() async {
        hearing.phase = await voice.phase
        hearing.damaged = await voice.damaged
        await refreshWelcomeAfterVoiceChange()
        showChanges()
    }

    /// There is where to send the sound to.
    var canHearOnline: Bool { hearing.online?.baseURL != nil || lender.map(WindowsProviderForm.lends) ?? false }
    /// There is where to send reply text to synthesize speech.
    private var canSpeakOnline: Bool { hearing.onlineReply?.baseURL != nil || lender.map(WindowsProviderForm.lends) ?? false }

    private func changeSpeech(on: Bool? = nil, model: String? = nil) async {
        guard canHearOnline else { return }
        let before: ProvidersConfiguration
        do {
            before = try store.load()
        } catch {
            await recordSettingsFailure(code: "settings.load")
            return
        }
        do {
            try store.save(WindowsProviderForm.speech(on: on, model: model, in: before))
            hearing.refused = nil
            _ = outside.sessionPartsChanged()
        } catch {
            if !(error is WindowsProviderForm.Problem) { await recordSettingsFailure(code: "settings.save") }
            hearing.refused = (model, error is WindowsProviderForm.Problem ? badModel : notSaved)
        }
        await readProvider()
        await refreshWelcomeAfterVoiceChange()
    }

    private func changeSpeechReply(on: Bool? = nil, model: String? = nil, voice: String? = nil) async {
        guard canSpeakOnline else { return }
        let before: ProvidersConfiguration
        do {
            before = try store.load()
        } catch {
            await recordSettingsFailure(code: "settings.load")
            return
        }
        do {
            try store.save(WindowsProviderForm.speechReply(on: on, model: model, voice: voice, in: before))
            hearing.refusedReply = nil
            _ = outside.sessionPartsChanged()
        } catch let problem as WindowsProviderForm.Problem {
            let why = problem == .voice
                ? text("Esse nome de voz não é aceito. Use letras minúsculas, números e . _ -, sem espaços.",
                       "That voice name is not accepted. Use lowercase letters, numbers, and . _ -, with no spaces.")
                : badModel
            hearing.refusedReply = (model, voice, why)
        } catch {
            await recordSettingsFailure(code: "settings.save")
            hearing.refusedReply = (model, voice, notSaved)
        }
        await readProvider()
    }

    private func addPersonalWords(_ typed: String) {
        let before = PersonalWords.load(from: defaults)
        let after = hearing.words.add(typed, into: before)
        guard after != before else { return }
        after.save(in: defaults)
        _ = outside.sessionPartsChanged()
    }

    private func removePersonalWord(_ word: String) {
        let before = PersonalWords.load(from: defaults)
        let after = hearing.words.remove(word, from: before)
        guard after != before else { return }
        after.save(in: defaults)
        _ = outside.sessionPartsChanged()
    }

    var voicePage: [SettingsLine] {
        let wake = WakeSettings.load(from: defaults, preferredLanguages: languages)
        let wakePhrases = currentWakePhrases(wake.phrases)
        var lines: [SettingsLine] = [.page(.voice, title: text("Voz", "Voice"))]
        lines += troubleLines + [.group(text("Voz neste computador", "Voice on this computer"))]
        if let hardware = general.computer {
            let locale: OnboardingLocale = languages.first?.lowercased().hasPrefix("en") == true ? .en : .ptBR
            let recommendation = SpeechRecommendation.recommend(for: hardware, locale: locale)
            let detail = recommendation.recommended == .parakeetLocal
                ? text("\(recommendation.reason) Recomendamos a Parakeet v3: no teste, escreveu em 0,1–0,5 s (menos de meio segundo); a Fluid Speech Pro levou 1,8–3,9 s e demora mais.",
                       "\(recommendation.reason) We recommend Parakeet v3: in our test it transcribed in 0.1–0.5 s (under half a second); Fluid Speech Pro took 1.8–3.9 s and takes longer.")
                : recommendation.reason
            lines.append(.note(detail))
        }
        lines += modelLines(hearing.phase, damaged: hearing.damaged)
        lines += [
            .row(text("Manter a voz sempre pronta", "Keep voice always ready"),
                 text("Responde mais rápido ao apertar o atalho, mas a voz ocupa memória o tempo todo. Desligado, a memória volta após 60 segundos sem uso.",
                      "Responds faster when you press the shortcut, but the voice takes up memory all the time. When off, memory is freed after 60 seconds idle.")),
            .toggle("voice.alwaysReady", VoiceModelResidency.keepVoiceModelLoaded(in: defaults)),
            .row(text("Quem fez estas vozes", "Who made these voices"),
                 text("Parakeet v3: NVIDIA, convertida pelo projeto sherpa-onnx. Fluid Speech Pro: FluidVoice, feita sobre ela.",
                      "Parakeet v3: NVIDIA, converted by the sherpa-onnx project. Fluid Speech Pro: FluidVoice, built on it.")),
            .button("voice.credit", "CC BY 4.0", .link),
            .note(voiceMemoryNote),
            .group(text("Voz pela internet", "Voice over the internet")),
        ] + speechLines
        lines += [
            .group(WakeSettingsText.title(preferredLanguages: languages)),
            .row(WakeSettingsText.toggle(preferredLanguages: languages),
                 WakeSettingsText.explanation(preferredLanguages: languages, on: .windows)),
            .toggle("wake.enabled", wake.isEnabled),
        ] + (wake.isEnabled ? wakeTroubleLines : []) + wakePhraseLines(wakePhrases) + [
            .row(WakeSettingsText.sensitivityTitle(preferredLanguages: languages)),
            .list("wake.sensitivity", value: wake.sensitivity.rawValue, width: 320,
                  WakeSensitivity.allCases.map { .init(value: $0.rawValue, title: WakeSettingsText.sensitivity($0, preferredLanguages: languages)) }),
        ] + wakeTestLines(wake) + [
            .group(text("Enquanto você fala", "While you speak")),
        ] + microphoneTestLines + [
            .row(SpeechLanguage.settingTitle(preferredLanguages: languages)),
            .list("speech.language", value: SpeechLanguage.current(in: defaults).rawValue, width: 200,
                  SpeechLanguage.allCases.map { .init(value: $0.rawValue, title: $0.title(preferredLanguages: languages)) }),
            .row(text("Continuar ouvindo depois do pedido", "Keep listening after a request"),
                 text("Fale de novo sem usar o atalho. Só com a voz neste computador.",
                      "Speak again without using the shortcut. Only with the voice on this computer.")),
            .list("followUp.seconds", value: String(wake.followUpSeconds), width: 140,
                  Set([15, 30, 60, 120, 300, wake.followUpSeconds]).sorted().map { .init(value: String($0), title: time($0)) }),
            .toggle("followUp.enabled", wake.followUpEnabled),
            .row(text("Abaixar o som enquanto você fala", "Lower the sound while you speak"),
                 text("Ajuda o Versailles a ouvir você com música.", "Helps Versailles hear you over music.")),
            .toggle("sound.lowers", ListeningVolume.rule(defaults: defaults)()),
            .row(text("Reduzir ruído", "Reduce noise"),
                 text("Pede ao Windows o tratamento de voz do microfone. Ajuda em lugar barulhento, quando o aparelho oferece.",
                      "Asks Windows for the microphone's voice processing. Helps in noisy places, when the device offers it.")),
            .toggle("sound.reduceNoise", VoiceInputSettings.load(from: defaults).reduceNoise),
        ] + personalWordsLines
        return lines + [
            .group(text("Respostas", "Replies")),
            .row(text("Modo silencioso", "Silent mode"), text("Desativa as respostas faladas.", "Turns off spoken replies.")),
            .toggle("replies.silent", SilentReplies.isOn(in: defaults)),
        ] + speechReplyLines
    }

    private var personalWordsLines: [SettingsLine] {
        let list = PersonalWords.load(from: defaults)
        let isFull = list.words.count >= PersonalWords.maximumCount
        let placeholder = list.isEmpty
            ? text("Escreva a primeira palavra", "Type the first word")
            : text("Outra palavra", "Another word")
        var lines: [SettingsLine] = [
            .row(text("Palavras que você usa", "Words you use"),
                 text("Nomes que o Versailles costuma ouvir errado, como GitHub ou um sobrenome. Valem na voz deste computador e na pela internet.",
                      "Names Versailles tends to mishear, like GitHub or a surname. Used by voice on this computer and over the internet.")),
        ]
        if isFull {
            lines.append(.status(.plain, text("Lista cheia", "The list is full")))
        } else {
            lines.append(.text("words", value: hearing.words.draft, width: 200, hint: placeholder))
            lines.append(.button("words.add", text("Adicionar", "Add")))
        }
        if isFull {
            lines += [.row(""), .status(.plain, personalWordsFullMessage(refused: hearing.words.refusal?.count ?? 0))]
        } else if let refusal = hearing.words.refusal {
            lines += [.row(""), .status(.bad, personalWordsRefusalMessage(refusal))]
        }
        if !hearing.words.repeated.isEmpty {
            lines += [.row(""), .status(.plain, personalWordsRepeatedMessage(hearing.words.repeated))]
        }
        for word in hearing.words.shown(in: list) {
            let detail = hearing.words.repeated.contains(word) ? text("Já está na lista.", "Already on the list.") : ""
            lines += [
                .row(word, detail),
                .icon("words.remove:\(word)", text("Remover “\(word)”", "Remove “\(word)”"), .remove),
            ]
        }
        if list.words.count > WindowsPersonalWordsEditor.shownAtFirst {
            let title = hearing.words.showsAll
                ? text("Mostrar menos", "Show Fewer")
                : text("Mostrar todas as \(list.words.count)", "Show All \(list.words.count)")
            lines += [.row(""), .button("words.more", title)]
        }
        return lines
    }

    private func personalWordsLeftOut(_ count: Int) -> String {
        switch count {
        case 0: ""
        case 1: text("Uma não entrou. ", "One was left out. ")
        default: text("\(count) não entraram. ", "\(count) were left out. ")
        }
    }

    private func personalWordsFullMessage(refused: Int) -> String {
        personalWordsLeftOut(refused) + text(
            "São até \(PersonalWords.maximumCount) palavras. Tire uma para escrever outra.",
            "The limit is \(PersonalWords.maximumCount) words. Remove one to add another."
        )
    }

    private func personalWordsRefusalMessage(_ refusal: WindowsPersonalWordsEditor.Refusal) -> String {
        let others = refusal.count > 1 ? personalWordsLeftOut(refusal.count) : ""
        switch refusal.problem {
        case .full:
            return personalWordsFullMessage(refused: refusal.count)
        case .tooLong:
            return others + text(
                "Comprida demais: use até \(PersonalWords.maximumLength) letras.",
                "Too long: use up to \(PersonalWords.maximumLength) letters."
            )
        case .noLetter:
            return others + text("Falta uma letra ou um número.", "It needs a letter or a number.")
        }
    }

    private func personalWordsRepeatedMessage(_ repeated: Set<String>) -> String {
        if repeated.count == 1, let word = repeated.first {
            return text("\(word) já está na lista.", "\(word) is already in the list.")
        }
        return text("\(repeated.count) já estavam na lista.", "\(repeated.count) were already in the list.")
    }

    private func time(_ seconds: Int) -> String {
        switch seconds {
        case 60: text("1 minuto", "1 minute")
        case let seconds where seconds.isMultiple(of: 60): text("\(seconds / 60) minutos", "\(seconds / 60) minutes")
        default: text("\(seconds) segundos", "\(seconds) seconds")
        }
    }

    static let voiceLicense = URL(string: "https://creativecommons.org/licenses/by/4.0/")!

    /// Whoever opens Settings after the voice did not work comes to see why: at this page, the first time.
    func pageOfTheTrouble() -> SettingsSection? {
        let trouble = outside.voiceTrouble()
        defer { hearing.told = trouble }
        return trouble == nil || trouble == hearing.told ? nil : .voice
    }

    /// What the pill said when the voice did not work, and the way to the page of Windows when it is fixed there.
    private var troubleLines: [SettingsLine] {
        guard let trouble = outside.voiceTrouble() else { return [] }
        return [.group(text("Da última vez, a voz não funcionou", "Last time, the voice did not work")), .row(""), .status(.bad, trouble.why)]
            + (trouble.isTheMicrophone ? [microphoneButton] : [])
    }

    /// One download or removal at a time: until it ends, the other models only go in and out of use.
    func modelLines(_ phase: WindowsVoiceModels.Phase, damaged: Set<String> = []) -> [SettingsLine] {
        voice.models.flatMap { model -> [SettingsLine] in
            let speed = model == .fluidPro ? text("Mais preciso, mais lento.", "More accurate, slower.") : text("Rápido.", "Fast.")
            let size = "\(model.downloadBytes / 1_000_000) MB"
            if case .downloading(model.id, let percent) = phase {
                return [.row(model.name, "\(speed) \(text("Baixando \(percent)% de \(size).", "Downloading \(percent)% of \(size)."))"), .progress(percent),
                        .button("voice.cancel", text("Cancelar", "Cancel"))]
            }
            let isDamaged = damaged.contains(model.id) || phase == .failed(model.id, .damaged)
            // One that does not load is in use only in name.
            let isFree = phase.model == nil, isInUse = voice.inUse == model && !isDamaged
            var about = "\(speed) \(size). \(text("O áudio não sai deste computador.", "The audio does not leave this computer."))"
            if isInUse, isFree { about += text(" Para remover, clique antes em Não usar.", " To remove it, click Do not use first.") }
            var lines: [SettingsLine] = [.row(model.name, about)]
            if phase == .removing(model.id) { return lines + [.status(.plain, text("Removendo…", "Removing…"))] }
            let failure: WindowsVoiceModels.Failure? = if case .failed(model.id, let failure) = phase { failure } else { isDamaged ? .damaged : nil }
            let why = failure.map { SettingsLine.status(.bad, $0.text(preferredLanguages: languages)) }
            guard voice.isInstalled(model) else {
                lines += why.map { [$0] } ?? []
                return isFree ? lines + [.button("voice.get:\(model.id)", text("Baixar", "Download"))] : lines
            }
            if isInUse { lines.append(.status(.ok, text("Em uso", "In use"))) }
            // Never last in the row: "Cancelar" is there while it downloads, and a click that comes late must not take the voice away.
            if isFree { lines.append(.button("voice.ask:\(model.id)", text("Remover", "Remove"), enabled: !isInUse)) }
            if isInUse {
                lines.append(.button("voice.off", text("Não usar", "Do not use")))
            } else if !isDamaged {
                lines.append(.button("voice.use:\(model.id)", text("Usar", "Use")))
            } else if isFree {
                lines.append(.button("voice.get:\(model.id)", text("Baixar de novo", "Download again")))
            }
            // Below: beside the name, a sentence and two buttons would leave it no room.
            if let why { lines += [.row(""), why] }
            guard hearing.asked == model.id, isFree, !isInUse else { return lines }
            return lines + [
                .row(""),
                .status(.plain, text("Remover o modelo \(model.name) deste computador? Para usar de novo, será preciso baixar \(size).",
                                     "Remove the \(model.name) model from this computer? To use it again, you will have to download \(size).")),
                .button("voice.remove:\(model.id)", text("Remover modelo", "Remove Model")), .button("voice.keep", text("Cancelar", "Cancel")),
            ]
        }
    }

    var microphoneTestLines: [SettingsLine] {
        let granted = permissions.microphone == .granted
        let detail = if !granted {
            text("Libere o microfone nas permissões para testar.", "Allow the microphone in permissions to test.")
        } else if hearing.micTesting {
            text("Fale algo para ver o nível. O áudio não sai deste computador.",
                 "Say something to see the level. Audio does not leave this computer.")
        } else {
            text("Veja se o microfone está captando sua voz.", "See whether the microphone picks up your voice.")
        }
        var lines: [SettingsLine] = [.row(text("Nível do microfone", "Microphone level"), detail)]
        if granted {
            if welcome || !hearing.wakeTest.isTesting {
                lines.append(.level)
            }
            lines.append(.button(
                "voice.micTest",
                hearing.micTesting ? text("Parar teste", "Stop Test") : text("Testar microfone", "Test Microphone")
            ))
        } else {
            lines.append(.status(.plain, text("Microfone sem permissão", "Microphone not allowed")))
        }
        switch hearing.micTestNotice {
        case .busy:
            lines += [.row(""), .status(.plain, text("O Versailles já está ouvindo.", "Versailles is already listening."))]
        case .failed:
            lines += [.row(""), .status(.bad, text("Não foi possível testar o microfone.", "Couldn't test the microphone."))]
        case nil:
            break
        }
        return lines
    }

    private func wakePhraseLines(_ editor: WindowsWakePhrasesEditor) -> [SettingsLine] {
        var lines: [SettingsLine] = [
            .row(WakeSettingsText.phrasesTitle(preferredLanguages: languages),
                 WakeSettingsText.phrasesHint(preferredLanguages: languages)),
            .button("wake.phrase.add", WakeSettingsText.addPhrase(preferredLanguages: languages),
                    enabled: editor.rows.count < WakeSettings.maximumPhrases),
            .button("wake.phrase.restore", WakeSettingsText.restoreSuggested(preferredLanguages: languages)),
        ]
        for (index, row) in editor.rows.enumerated() {
            let number = index + 1
            lines += [
                .row(text("Frase \(number)", "Phrase \(number)")),
                .text("wake.phrase:\(row.id)", value: row.text, width: 260, hint: text("Ex.: Versailles", "e.g., Versailles")),
                .icon("wake.phrase.remove:\(row.id)", text("Remover frase \(number)", "Remove phrase \(number)"), .remove),
            ]
            if let problem = editor.problem(for: row.id) {
                lines += [.row(""), .status(.bad, WakeSettingsText.problem(problem, preferredLanguages: languages))]
            }
        }
        return lines
    }

    /// The model on its way, why it did not come, or whatever else keeps the listening from running: one of them, as on the Mac.
    private var wakeTroubleLines: [SettingsLine] {
        let wake = hearing.wakeTest
        if let progress = wake.downloadProgress {
            return [.row(WakeSettingsText.downloading(progress, preferredLanguages: languages, on: .windows)), .progress(Int(progress * 100))]
        }
        if let problem = wake.downloadProblem {
            return [.row(""), .status(.bad, WakeSettingsText.downloadProblem(problem, preferredLanguages: languages, on: .windows)),
                    .button("wake.retry", WakeSettingsText.tryAgain(preferredLanguages: languages))]
        }
        guard let reason = wake.unavailability else { return [] }
        return [.row(""), .status(.bad, WakeSettingsText.unavailable(reason, preferredLanguages: languages, on: .windows))]
    }

    var voiceMemoryNote: String {
        text("Com a Parakeet v3 em uso, o Versailles ocupa de 700 a 950 MB de memória.",
             "With Parakeet v3 in use, Versailles takes 700 to 950 MB of memory.")
    }

    private func wakeTestLines(_ settings: WakeSettings) -> [SettingsLine] {
        let snapshot = hearing.wakeTest, test = snapshot.test
        let name = settings.phrases.first ?? "Versailles"
        let toggle = WakeSettingsText.toggle(preferredLanguages: languages)
        let hint = settings.isEnabled || snapshot.isTesting || snapshot.canTest
            ? WakeSettingsText.testHint(isTesting: snapshot.isTesting, name: name, preferredLanguages: languages)
            : text("Para testar, ligue “\(toggle)”.", "To test it, turn on “\(toggle)”.")
        var lines: [SettingsLine] = [
            .row(WakeSettingsText.testTitle(preferredLanguages: languages), hint),
            .button("wake.test", WakeSettingsText.testButton(isTesting: snapshot.isTesting, preferredLanguages: languages),
                    enabled: snapshot.isTesting || snapshot.canTest),
        ]
        guard snapshot.isTesting else { return lines }
        lines.append(.row(WakeSettingsText.testMicrophone(preferredLanguages: languages),
                          WakeSettingsText.testMicrophoneState(isHeard: test.isHeard, preferredLanguages: languages)))
        lines.append(.level)
        if test.isTooLow {
            lines.append(.row(""))
            lines.append(.status(.bad, WakeSettingsText.voiceTooLow(preferredLanguages: languages, on: .windows)))
            lines.append(.button("wake.test.sound", WakeSettingsText.openSound(preferredLanguages: languages), .link))
        } else if test.isStillWaiting {
            lines.append(.note(WakeSettingsText.noVoiceYet(preferredLanguages: languages)))
        }
        lines.append(.row(WakeSettingsText.testWords(preferredLanguages: languages),
                          test.words.isEmpty ? WakeSettingsText.testNoWords(preferredLanguages: languages) : test.words))
        lines.append(.row(WakeSettingsText.testName(preferredLanguages: languages),
                          WakeSettingsText.testNameState(test.name, preferredLanguages: languages)))
        if let form = test.formToAccept {
            lines.append(.button("wake.test.accept:\(form)", WakeSettingsText.countAs(name, preferredLanguages: languages)))
        }
        if test.saysNoShortcut {
            lines.append(.note(WakeSettingsText.noShortcutInTheTest(preferredLanguages: languages)))
        }
        return lines
    }

    var speechLines: [SettingsLine] {
        let title = text("Usar seu provedor como reserva", "Use your provider as a reserve")
        guard canHearOnline else {
            return [.row(title, lender == nil
                ? text("Salve antes um provedor, na seção Provedores.", "Save a provider first, in the Providers section.")
                : text("O Versailles não sabe mandar áudio para o seu provedor.", "Versailles does not know how to send audio to your provider."))]
        }
        return [
            .row(title, text("Quando não há modelo neste computador, ou ele falha. O áudio é enviado ao provedor.",
                             "When there is no model on this computer, or it fails. The audio is sent to the provider.")),
            .text("speech.model", value: hearing.refused?.model ?? hearing.online?.model ?? "", width: 150, hint: WindowsProviderForm.speechModel),
            .toggle("speech.enabled", hearing.online?.enabled ?? false),
        ] + (hearing.refused.map { [.row(""), .status(.bad, $0.why)] } ?? [])
    }

    private var speechReplyLines: [SettingsLine] {
        let title = text("Usar seu provedor para falar", "Use your provider to speak")
        guard canSpeakOnline else {
            return [.row(title, lender == nil
                ? text("Salve antes um provedor, na seção Provedores.", "Save a provider first, in the Providers section.")
                : text("O Versailles não sabe mandar áudio para o seu provedor.", "Versailles does not know how to send audio to your provider."))]
        }
        return [
            .row(title, text("Quando o modo silencioso está desligado, envia o texto da resposta ao provedor.",
                             "When silent mode is off, sends the reply text to your provider.")),
            .text("tts.model", value: hearing.refusedReply?.model ?? hearing.onlineReply?.model ?? "", width: 150, hint: WindowsProviderForm.speechReplyModel),
            .text("tts.voice", value: hearing.refusedReply?.voice ?? hearing.onlineReply?.options["voice"] ?? "", width: 110, hint: WindowsProviderForm.speechReplyVoice),
            .toggle("tts.enabled", hearing.onlineReply?.enabled ?? false),
        ] + (hearing.refusedReply.map { [.row(""), .status(.bad, $0.why)] } ?? [])
    }
}
